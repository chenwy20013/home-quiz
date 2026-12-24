import argparse
import base64
import io
import json
import os
import random
import subprocess
import sys
from datetime import datetime
from pathlib import Path
from PIL import Image, ImageDraw
import pymysql

BASE_DIR = str(Path(__file__).resolve().parents[1])
Q_IMG_DIR = os.path.join(BASE_DIR, "scratch", "chem_choice_q")
CROP_DIR = os.path.join(BASE_DIR, "scratch", "chem_pilot_crops")
BACKUP_DIR = os.path.join(BASE_DIR, "backups")
PROPS_PATH = os.path.join(BASE_DIR, "xzs-local", "application-local.properties")
MYSQLDUMP = os.path.join(BASE_DIR, "xzs-local", "mysql-8.4.13-winx64", "bin", "mysqldump.exe")
MYSQL_INI = os.path.join(BASE_DIR, "xzs-local", "mysql-root.ini")
DB_HOST = "127.0.0.1"
DB_PORT = 3308
DB_USER = None
DB_PASSWORD = None

# 20 verified questions from 《化学：选择题》+《化学：选择题_深度解析》
QUESTIONS = [
    {
        "code": "创新考法1·第1题",
        "source": "2025·湖南长沙模拟｜书本P001｜深度解析P01",
        "title": "设 <i>N</i><sub>A</sub> 为阿伏加德罗常数的值。下列叙述错误的是（　　）",
        "items": [
            ("A", "《天工开物》中记载“凡石灰，经火焚炼为用”，10.0 g CaCO<sub>3</sub> 完全分解生成的 CaO 中含离子数为 0.1<i>N</i><sub>A</sub>"),
            ("B", "《梦溪笔谈》中记载“熬胆矾铁釜，久之亦化为铜”，5.6 g Fe 完全反应转移电子数为 0.2<i>N</i><sub>A</sub>"),
            ("C", "《本草纲目》中记载“水银乃至阴之毒物，因火煅丹砂而出”，1 mol HgS 完全反应得到水银，生成 SO<sub>2</sub> 的分子数为 <i>N</i><sub>A</sub>"),
            ("D", "《农政全书》中记载“今之搅车，以一人当三人矣”，搅车用于轧棉，若 1 mol 纤维素［化学式为 (C<sub>6</sub>H<sub>10</sub>O<sub>5</sub>)<sub><i>n</i></sub>］完全水解，则产生葡萄糖的分子数为 <i>nN</i><sub>A</sub>"),
        ],
        "correct": "A",
        "analyze": "10.0 g CaCO<sub>3</sub> 的物质的量为 0.1 mol，由原子守恒可知 0.1 mol CaCO<sub>3</sub> 完全分解生成 0.1 mol CaO，其中含 Ca<sup>2+</sup> 和 O<sup>2-</sup> 共 0.2<i>N</i><sub>A</sub> 个离子，A 错误。5.6 g 铁为 0.1 mol，与硫酸铜溶液发生置换反应时铁由 0 价变为 +2 价，转移 0.2<i>N</i><sub>A</sub> 个电子，B 正确。火煅丹砂反应为 HgS + O<sub>2</sub> =(高温)= Hg + SO<sub>2</sub>，1 mol HgS 完全反应生成 SO<sub>2</sub> 分子数为 <i>N</i><sub>A</sub>，C 正确。1 mol (C<sub>6</sub>H<sub>10</sub>O<sub>5</sub>)<sub><i>n</i></sub> 完全水解生成 <i>n</i> mol 葡萄糖，分子数为 <i>nN</i><sub>A</sub>，D 正确。",
    },
    {
        "code": "创新考法1·第2题",
        "source": "2025·江西八校联考｜书本P001｜深度解析P01",
        "crop": ("p005.jpg", (0.115, 0.60, 0.742, 0.688)),
        "title": "某药物研发团队通过伯胺的还原甲基化，以提高分子的脂溶性，从而增强其穿过血脑屏障的能力，涉及反应如图所示。设 <i>N</i><sub>A</sub> 为阿伏加德罗常数的值，下列说法不正确的是（　　）",
        "items": [
            ("A", "质量均为 15 g 的 CH<sub>3</sub><sup>+</sup>、—CH<sub>3</sub>、CH<sub>3</sub><sup>-</sup> 中含有的质子数均为 9<i>N</i><sub>A</sub>"),
            ("B", "100 g 46% 的 HCOOH 溶液中含有的 H 原子总数为 8<i>N</i><sub>A</sub>"),
            ("C", "标准状况下，2.24 L 乙烯分子中存在 0.5<i>N</i><sub>A</sub> 个 sp<sup>2</sup>—s 共价键"),
            ("D", "标准状况下，2.24 L HCHO 中含有 σ 键的数目为 0.3<i>N</i><sub>A</sub>"),
        ],
        "correct": "C",
        "analyze": "1 个 CH<sub>3</sub><sup>+</sup>、—CH<sub>3</sub>、CH<sub>3</sub><sup>-</sup> 含质子数均为 3+6=9，15 g（1 mol）所含质子数均为 9<i>N</i><sub>A</sub>，A 正确。100 g 46% HCOOH 溶液中含 1 mol HCOOH（2 mol H）和 3 mol H<sub>2</sub>O（6 mol H），共含 H 原子 8<i>N</i><sub>A</sub>，B 正确。CH<sub>2</sub>=CH<sub>2</sub> 分子中有 4 个 sp<sup>2</sup>—s 键、1 个 sp<sup>2</sup>—sp<sup>2</sup> 键和 1 个 p—p π 键，0.1 mol 乙烯中含 0.4<i>N</i><sub>A</sub> 个 sp<sup>2</sup>—s 共价键，C 错误。1 个 HCHO 含 3 个 σ 键，0.1 mol HCHO 含 0.3<i>N</i><sub>A</sub> 个 σ 键，D 正确。<br><b>【巧解】</b>乙烯分子中有 4 个 H 原子和 2 个 sp<sup>2</sup> 杂化的 C 原子，故 1 个乙烯分子中只有 4 个 sp<sup>2</sup>—s 共价键。",
    },
    {
        "code": "创新考法1·第3题",
        "source": "教材溯源题｜书本P001-P002｜深度解析P01",
        "crop": ("p005.jpg", (0.15, 0.86, 0.70, 0.945)),
        "title": "工业上以黄铁矿（主要成分为 FeS<sub>2</sub>）为原料制硫酸的工艺流程如图所示。设 <i>N</i><sub>A</sub> 为阿伏加德罗常数的值，下列说法错误的是（　　）",
        "items": [
            ("A", "步骤①，0.4 mol FeS<sub>2</sub> 完全燃烧生成 Fe<sub>2</sub>O<sub>3</sub>，理论上消耗 O<sub>2</sub> 的数目为 1.1<i>N</i><sub>A</sub>"),
            ("B", "若步骤①生成 0.1 mol SO<sub>2</sub>，则步骤②中转移的电子数为 0.2<i>N</i><sub>A</sub>"),
            ("C", "步骤③，吸收 0.1 mol SO<sub>3</sub>，理论上生成 H<sub>2</sub>SO<sub>4</sub> 的数目为 0.1<i>N</i><sub>A</sub>"),
            ("D", "0.1 mol SO<sub>2</sub> 中的孤电子对数目为 0.1<i>N</i><sub>A</sub>"),
        ],
        "correct": "B",
        "analyze": "步骤①反应为 4FeS<sub>2</sub> + 11O<sub>2</sub> =(高温)= 2Fe<sub>2</sub>O<sub>3</sub> + 8SO<sub>2</sub>，0.4 mol FeS<sub>2</sub> 消耗 1.1 mol O<sub>2</sub>，A 正确。步骤②为可逆反应 2SO<sub>2</sub> + O<sub>2</sub> ⇌ 2SO<sub>3</sub>，0.1 mol SO<sub>2</sub> 不能完全转化，转移电子数小于 0.2<i>N</i><sub>A</sub>，B 错误。根据 S 原子守恒，吸收 0.1 mol SO<sub>3</sub> 理论生成 0.1 mol H<sub>2</sub>SO<sub>4</sub>，C 正确。1 个 SO<sub>2</sub> 中心 S 原子孤电子对数为 (6-2×2)/2 = 1，0.1 mol SO<sub>2</sub> 含 0.1<i>N</i><sub>A</sub> 对孤电子对，D 正确。<br><b>【巧解】</b>“可逆反应不到底”，SO<sub>2</sub> 催化氧化无法彻底进行，转移电子数必小于 0.2<i>N</i><sub>A</sub>。",
    },
    {
        "code": "创新考法1·第4题",
        "source": "2025·四川成都检测｜书本P002｜深度解析P01",
        "crop": ("p006.jpg", (0.48, 0.228, 0.725, 0.285)),
        "title": "硫及其化合物的部分转化关系如图，设 <i>N</i><sub>A</sub> 为阿伏加德罗常数的值，下列说法错误的是（　　）",
        "items": [
            ("A", "标准状况下，11.2 L H<sub>2</sub>S 中含有质子的数目为 9<i>N</i><sub>A</sub>"),
            ("B", "100 mL 0.1 mol·L<sup>-1</sup> 的 Na<sub>2</sub>SO<sub>3</sub> 溶液中，Na<sup>+</sup> 数目为 0.02<i>N</i><sub>A</sub>"),
            ("C", "反应①每消耗 6.4 g SO<sub>2</sub>，生成物中硫原子的数目为 0.3<i>N</i><sub>A</sub>"),
            ("D", "反应②每生成 1 mol SO<sub>3</sub><sup>2-</sup>，转移电子的数目为 2<i>N</i><sub>A</sub>"),
        ],
        "correct": "D",
        "analyze": "1 个 H<sub>2</sub>S 含 18 个质子，0.5 mol H<sub>2</sub>S 含质子 9<i>N</i><sub>A</sub>，A 正确。0.01 mol Na<sub>2</sub>SO<sub>3</sub> 中 Na<sup>+</sup> 为 0.02<i>N</i><sub>A</sub>，B 正确。反应①为 2H<sub>2</sub>S + SO<sub>2</sub> = 3S + 2H<sub>2</sub>O，消耗 6.4 g（0.1 mol）SO<sub>2</sub> 生成 0.3 mol S，C 正确。反应②中 S 从 0 价升至 +4 价生成 SO<sub>3</sub><sup>2-</sup>，每生成 1 mol SO<sub>3</sub><sup>2-</sup> 转移 4<i>N</i><sub>A</sub> 个电子，D 错误。",
    },
    {
        "code": "创新考法1·第5题",
        "source": "2025·重庆九龙坡区模拟｜书本P002｜深度解析P01",
        "crop": ("p006.jpg", (0.47, 0.465, 0.74, 0.578)),
        "title": "用锂元素的转化过程来持续合成氨的原理如图所示。已知 <i>N</i><sub>A</sub> 为阿伏加德罗常数的值，下列说法正确的是（　　）",
        "items": [
            ("A", "若转化①消耗 22.4 L N<sub>2</sub>，转移电子数为 6<i>N</i><sub>A</sub>"),
            ("B", "2 L 0.5 mol·L<sup>-1</sup> LiOH 溶液中含有阴、阳离子总数为 2<i>N</i><sub>A</sub>"),
            ("C", "10 g <sup>14</sup>N<sub>2</sub> 和 <sup>16</sup>O<sub>2</sub> 的混合气体中含有的质子数为 5<i>N</i><sub>A</sub>"),
            ("D", "若转化③消耗 48 g LiOH，则生成氧化产物的分子数为 <i>N</i><sub>A</sub>"),
        ],
        "correct": "C",
        "analyze": "A 未指明标准状况，无法计算，A 错误。B 忽略水的电离，阴、阳离子总数大于 2<i>N</i><sub>A</sub>，B 错误。<sup>14</sup>N<sub>2</sub>（28 g/mol，14质子）与 <sup>16</sup>O<sub>2</sub>（32 g/mol，16质子）质子数均为质量数的一半，故 10 g 混合气体含质子 5<i>N</i><sub>A</sub>，C 正确。转化③中 4LiOH ~ O<sub>2</sub>，消耗 48 g（2 mol）LiOH 生成 0.5 mol O<sub>2</sub>，分子数为 0.5<i>N</i><sub>A</sub>，D 错误。",
    },
    {
        "code": "创新考法1·第6题",
        "source": "高考溯源题（链接2024江西卷T7）｜书本P002｜深度解析P01",
        "title": "我国科研人员利用反应 <sup>15</sup>N<sub>2</sub> + C(石墨) + 2LiH =(20 atm, 550 ℃, 5 h)= Li<sub>2</sub>[<sup>15</sup>NC<sup>15</sup>N] + H<sub>2</sub> 实现游离态氮的固定。设阿伏加德罗常数的值为 <i>N</i><sub>A</sub>，下列说法正确的是（　　）",
        "items": [
            ("A", "石墨的导电性只能沿石墨平面的方向，12 g 石墨中含有 C—C 键数目为 1.5<i>N</i><sub>A</sub>"),
            ("B", "<sup>15</sup>N 原子的价层电子排布式为 1s<sup>2</sup>2s<sup>2</sup>2p<sup>3</sup>，15 g <sup>15</sup>N<sub>2</sub> 含有的电子数为 7<i>N</i><sub>A</sub>"),
            ("C", "[<sup>15</sup>N=C=<sup>15</sup>N]<sup>2-</sup> 的空间结构为直线形，1 mol 该离子中含有的 π 键数目为 4<i>N</i><sub>A</sub>"),
            ("D", "LiH 晶体中 Li<sup>+</sup> 和 H<sup>-</sup> 电子层结构相同，反应转移 2 mol 电子时生成 H<sub>2</sub> 的数目为 <i>N</i><sub>A</sub>"),
        ],
        "correct": "A",
        "analyze": "石墨中每个 C 形成 3 个 C—C 键，每个键被 2 个 C 共用，平均每个 C 占 1.5 个 C—C 键，12 g（1 mol）石墨含 1.5<i>N</i><sub>A</sub> 个 C—C 键，A 正确。<sup>15</sup>N 价层电子排布式为 2s<sup>2</sup>2p<sup>3</sup>（不含 1s<sup>2</sup>），B 错误。1 个 [<sup>15</sup>N=C=<sup>15</sup>N]<sup>2-</sup> 含 2 个 π 键，1 mol 该离子含 2<i>N</i><sub>A</sub> 个 π 键，C 错误。反应中 N 从 0→-3（得 6e<sup>-</sup>），C 从 0→+4（失 4e<sup>-</sup>），H 从 -1→0（失 2e<sup>-</sup>），每生成 1 mol H<sub>2</sub> 转移 6 mol 电子，故转移 2 mol 电子生成 1/3 mol H<sub>2</sub>，D 错误。",
    },
    {
        "code": "创新考法2·第1题",
        "source": "2025·重庆市名校联考｜书本P003｜深度解析P02",
        "crop": ("p007.jpg", (0.59, 0.292, 0.77, 0.398)),
        "title": "W、X、Y、Z、M 为原子序数依次递增的短周期主族元素，其最外层电子数可用下图表示。下列有关说法错误的是（　　）",
        "items": [
            ("A", "X 元素能形成多种单质"),
            ("B", "氢化物的沸点：Y &gt; X"),
            ("C", "Z 的单质可与 X 的最高价氧化物发生置换反应"),
            ("D", "M 的最高价氧化物对应的水化物为强酸"),
        ],
        "correct": "B",
        "analyze": "<b>【元素推断】</b>由雷达图知 W、X、Y、Z、M 最外层电子数分别为 1、4、5、2、7，结合原子序数递增推知：W 为 H，X 为 C，Y 为 N，Z 为 Mg，M 为 Cl。<br><b>【选项分析】</b>碳可形成金刚石、石墨、C<sub>60</sub> 等多种单质，A 正确。未限定“简单氢化物”，碳的氢化物（烃）可为固态，沸点可高于氨气，B 错误。Mg 在 CO<sub>2</sub> 中燃烧生成 MgO 和 C（置换反应），C 正确。Cl 的最高价含氧酸 HClO<sub>4</sub> 为强酸，D 正确。",
    },
    {
        "code": "创新考法2·第2题",
        "source": "2025·河北省名校联考｜书本P003｜深度解析P02",
        "crop": ("p007.jpg", (0.14, 0.495, 0.69, 0.642)),
        "title": "某二磷酸腺苷受体拮抗药可用于防治心肌梗死，其结构简式如图 a，其中 X、Y、Z、W 为原子序数依次增大的短周期元素，X 原子的杂化方式为 sp<sup>3</sup>，W 的价-类二维图如图 b 所示。下列说法错误的是（　　）",
        "items": [
            ("A", "元素的电负性：W &gt; Z &gt; Y"),
            ("B", "简单氢化物的稳定性：X &lt; Y"),
            ("C", "原子半径：X &gt; Y"),
            ("D", "b 和 f 可以制备 W 的单质"),
        ],
        "correct": "A",
        "analyze": "<b>【元素推断】</b>X 形成 3 个共价键且为 sp<sup>3</sup> 杂化、原子序数最小，为 N；Y、Z 均形成 2 个共价键且 Y &lt; Z，为 O、S；W 最高价 +7、最低价 -1，为 Cl。<br><b>【选项分析】</b>电负性 O &gt; Cl &gt; S（即 Y &gt; W &gt; Z），A 错误。非金属性 N &lt; O，稳定性 NH<sub>3</sub> &lt; H<sub>2</sub>O，B 正确。同周期原子半径 N &gt; O，C 正确。b 为 HCl，f 为 HClO<sub>3</sub>，浓盐酸与氯酸盐归中反应可制 Cl<sub>2</sub>，D 正确。",
    },
    {
        "code": "创新考法2·第3题",
        "source": "2025·安徽蚌埠检测｜书本P003-P004｜深度解析P02",
        "crop": ("p007.jpg", (0.23, 0.815, 0.61, 0.915)),
        "title": "X、Y、Z 为原子序数依次增大的短周期元素，基态 Y 原子核外电子的运动状态有 5 种，Z 的核外成对电子数与未成对电子数之比为 4∶3。由 X、Y、Z 组成的某分子的结构模型如图甲所示，由 Y、Z 组成的化合物晶胞结构如图乙所示（球的相对大小不代表原子半径的相对大小）。下列说法正确的是（　　）",
        "items": [
            ("A", "图甲所示的分子中不含有配位键"),
            ("B", "同周期电负性在 Y 与 Z 之间的元素有 3 种"),
            ("C", "图乙所示晶胞中 Y 原子与 Z 原子的杂化方式均为 sp<sup>3</sup>"),
            ("D", "若图乙所示晶胞的晶胞参数为 <i>a</i> cm，则 Y 与 Z 的最短核间距为 (√3/2)<i>a</i> cm"),
        ],
        "correct": "C",
        "analyze": "<b>【元素推断】</b>Y 核外 5 个电子为 B；Z 为 1s<sup>2</sup>2s<sup>2</sup>2p<sup>3</sup>（成对 4、未成对 3）为 N；X 形成 1 个共价键且原子序数最小，为 H；图甲为 NH<sub>3</sub>BH<sub>3</sub>。<br><b>【选项分析】</b>NH<sub>3</sub>BH<sub>3</sub> 中 N 提供孤电子对、B 提供空轨道形成配位键，A 错误。同周期电负性介于 B、N 之间仅有 C（1 种），B 错误。图乙 BN 晶胞中 B、N 均形成 4 个共价键且无孤电子对，均为 sp<sup>3</sup> 杂化，C 正确。最近 B—N 核间距为体对角线的 1/4，即 (√3/4)<i>a</i> cm，D 错误。",
    },
    {
        "code": "创新考法2·第4题",
        "source": "高考溯源题（链接2024辽宁卷T11）｜书本P004｜深度解析P02",
        "crop": ("p008.jpg", (0.35, 0.245, 0.89, 0.335)),
        "title": "短周期主族元素 X、Y、Z、M、W 的原子序数依次增大，基态 Z 和 W 原子的最外层电子排布相同，在短周期中基态 Y 原子的未成对电子数最多，化合物 YX<sub>4</sub>M(WZ<sub>4</sub>)<sub>2</sub>·12X<sub>2</sub>Z 常用作食品膨松剂和饮用水的净水剂等。它有如图转化关系，下列说法不正确的是（　　）",
        "items": [
            ("A", "第一电离能：Y &gt; Z &gt; W"),
            ("B", "键角：X<sub>2</sub>W &gt; X<sub>2</sub>Z &gt; YX<sub>3</sub>"),
            ("C", "YX<sub>4</sub>M(WZ<sub>4</sub>)<sub>2</sub> 含离子键、共价键和配位键"),
            ("D", "YX<sub>4</sub><sup>+</sup> 和 WZ<sub>4</sub><sup>2-</sup> 的空间结构都是正四面体形"),
        ],
        "correct": "B",
        "analyze": "<b>【元素推断】</b>该净水剂为 NH<sub>4</sub>Al(SO<sub>4</sub>)<sub>2</sub>·12H<sub>2</sub>O，故 X=H、Y=N、Z=O、M=Al、W=S。<br><b>【选项分析】</b>第一电离能 N &gt; O &gt; S，A 正确。中心原子均 sp<sup>3</sup> 杂化，NH<sub>3</sub> 有 1 对孤电子对、H<sub>2</sub>O 与 H<sub>2</sub>S 有 2 对孤电子对，且电负性 O &gt; S，故键角 NH<sub>3</sub> &gt; H<sub>2</sub>O &gt; H<sub>2</sub>S（即 YX<sub>3</sub> &gt; X<sub>2</sub>Z &gt; X<sub>2</sub>W），B 错误。NH<sub>4</sub>Al(SO<sub>4</sub>)<sub>2</sub> 含离子键、共价键和配位键，C 正确。NH<sub>4</sub><sup>+</sup> 和 SO<sub>4</sub><sup>2-</sup> 均为正四面体形，D 正确。",
    },
    {
        "code": "创新考法2·第5题",
        "source": "教材溯源题｜书本P004｜深度解析P02",
        "crop": ("p008.jpg", (0.69, 0.556, 0.96, 0.678)),
        "title": "某有机物由原子序数依次增大的短周期主族元素 W、X、Y、Z 组成，基态 Y 和 Z 原子均含有 2 个未成对电子，且 Z 的原子序数是 Y 的 2 倍。已知该物质的质谱图如图所示，<i>m</i>/<i>z</i> = 139 时，其中碎片离子组成为 X<sub>7</sub>W<sub>7</sub>YZ<sup>+</sup>。下列说法错误的是（　　）",
        "items": [
            ("A", "原子半径：Z &gt; Y &gt; W"),
            ("B", "X、Y 的简单氢化物分别为非极性分子、极性分子"),
            ("C", "XZ<sub>2</sub> 为直线形分子，且 X 为 sp 杂化"),
            ("D", "将 W<sub>2</sub>Z 气体通入 W<sub>2</sub>Y<sub>2</sub> 溶液中无明显现象"),
        ],
        "correct": "D",
        "analyze": "<b>【元素推断】</b>Y、Z 均含 2 个未成对电子且 Z 序数是 Y 的 2 倍，故 Y=O、Z=S。由 X<sub>7</sub>W<sub>7</sub>OS<sup>+</sup> 质荷比 139 得 X+W 相对原子质量之和为 (139-16-32)/7 = 13，故 W=H、X=C。<br><b>【选项分析】</b>原子半径 S &gt; O &gt; H，A 正确。CH<sub>4</sub> 非极性、H<sub>2</sub>O 极性，B 正确。CS<sub>2</sub> 为直线形、C 为 sp 杂化，C 正确。H<sub>2</sub>S 通入 H<sub>2</sub>O<sub>2</sub> 溶液发生氧化还原反应 H<sub>2</sub>O<sub>2</sub> + H<sub>2</sub>S = 2H<sub>2</sub>O + S↓，有淡黄色沉淀，D 错误。",
    },
    {
        "code": "创新考法4·第3题",
        "source": "试题调研原创｜书本P008｜深度解析P04",
        "title": "铅丹（Pb<sub>3</sub>O<sub>4</sub>）是中国古代炼丹术中常出现的角色，某化学小组对铅丹产生浓厚兴趣并进行实验探究。已知：Pb<sub>3</sub>O<sub>4</sub> 为橘红色粉末，PbO<sub>2</sub> 为棕黑色粉末。<table border='1' cellspacing='0' cellpadding='6' style='border-collapse:collapse;margin:8px 0;font-size:14px;'><tr><th>实验操作</th><th>现象</th></tr><tr><td>①将适量铅丹样品放入小烧杯中，加入 2 mL 6 mol·L<sup>-1</sup> HNO<sub>3</sub> 溶液，搅拌</td><td>固体由橘红色变为棕黑色，无气泡产生</td></tr><tr><td>②将上述混合物过滤，所得滤渣分为两等份，向其中一份加入 2 mL 浓盐酸，加热</td><td>产生有刺激性气味的黄绿色气体</td></tr><tr><td>③向另一份滤渣中加入硝酸酸化的 Mn(NO<sub>3</sub>)<sub>2</sub> 溶液，搅拌</td><td>无气泡产生，得到紫色溶液</td></tr></table>下列说法不正确的是（　　）",
        "items": [
            ("A", "Pb<sub>3</sub>O<sub>4</sub> 中 Pb(Ⅱ) 和 Pb(Ⅳ) 的数目之比为 2∶1"),
            ("B", "操作①反应中体现了 HNO<sub>3</sub> 的酸性和氧化性"),
            ("C", "操作②中发生反应 PbO<sub>2</sub> + 4HCl(浓) =(△)= PbCl<sub>2</sub> + Cl<sub>2</sub>↑ + 2H<sub>2</sub>O"),
            ("D", "操作③中的现象证明在酸性溶液中，氧化性：PbO<sub>2</sub> &gt; MnO<sub>4</sub><sup>-</sup>"),
        ],
        "correct": "B",
        "analyze": "Pb<sub>3</sub>O<sub>4</sub> 可写为 2PbO·PbO<sub>2</sub>，Pb(Ⅱ) 与 Pb(Ⅳ) 数目之比为 2∶1，A 正确。操作①反应为 Pb<sub>3</sub>O<sub>4</sub> + 4H<sup>+</sup> = PbO<sub>2</sub> + 2Pb<sup>2+</sup> + 2H<sub>2</sub>O，无化合价变化，仅体现 HNO<sub>3</sub> 酸性，未体现氧化性，B 错误。操作②浓盐酸被 PbO<sub>2</sub> 氧化生成 Cl<sub>2</sub>，C 正确。操作③中 PbO<sub>2</sub> 将 Mn<sup>2+</sup> 氧化为紫色 MnO<sub>4</sub><sup>-</sup>，说明酸性条件下氧化性 PbO<sub>2</sub> &gt; MnO<sub>4</sub><sup>-</sup>，D 正确。",
    },
    {
        "code": "创新考法4·第4题",
        "source": "教材溯源题（选择性必修1 P114 实验4-4）｜书本P008｜深度解析P04",
        "crop": ("p011.jpg", (0.27, 0.585, 0.96, 0.822)),
        "title": "实验小组研究金属电化学腐蚀，实验如下表所示。下列说法不正确的是（　　）",
        "items": [
            ("A", "实验Ⅰ的现象说明 K<sub>3</sub>[Fe(CN)<sub>6</sub>] 与 Fe 反应生成了 Fe<sup>2+</sup>"),
            ("B", "实验Ⅱ中 Zn 保护了 Fe，使铁的腐蚀速率比实验Ⅰ的小"),
            ("C", "实验Ⅱ中正极的电极反应式：O<sub>2</sub> + 2H<sub>2</sub>O + 4e<sup>-</sup> = 4OH<sup>-</sup>"),
            ("D", "若将 Zn 片换成 Cu 片，推测 Cu 片周边会出现红色，铁钉周边会出现蓝色"),
        ],
        "correct": "A",
        "analyze": "实验Ⅰ中铁钉发生吸氧腐蚀产生 Fe<sup>2+</sup>，K<sub>3</sub>[Fe(CN)<sub>6</sub>] 是用于检验 Fe<sup>2+</sup>（生成蓝色沉淀 KFe[Fe(CN)<sub>6</sub>]），并非与 Fe 反应生成 Fe<sup>2+</sup>，A 错误。实验Ⅱ中 Zn 比 Fe 活泼作负极，牺牲阳极保护 Fe，正极 O<sub>2</sub> 得电子生成 OH<sup>-</sup> 使酚酞变红，B、C 正确。若换为 Cu 片，Fe 作负极周边出现蓝色，Cu 作正极周边出现红色，D 正确。",
    },
    {
        "code": "创新考法5·第1题",
        "source": "2025·湖北宜昌模拟｜书本P009｜深度解析P05",
        "crop": ("p012.jpg", (0.58, 0.29, 0.77, 0.415)),
        "title": "亚硒酸（H<sub>2</sub>SeO<sub>3</sub>）是一种二元弱酸。常温下，向 H<sub>2</sub>SeO<sub>3</sub> 溶液中逐滴加入 KOH 溶液，混合溶液中 lg <i>X</i>［<i>X</i> 为 c(HSeO<sub>3</sub><sup>-</sup>)/c(H<sub>2</sub>SeO<sub>3</sub>) 或 c(SeO<sub>3</sub><sup>2-</sup>)/c(HSeO<sub>3</sub><sup>-</sup>)］与 pH 的变化关系如图所示。下列说法正确的是（　　）",
        "items": [
            ("A", "直线 b 表示 lg [c(HSeO<sub>3</sub><sup>-</sup>)/c(H<sub>2</sub>SeO<sub>3</sub>)] 与 pH 的变化关系"),
            ("B", "<i>K</i><sub>a1</sub>(H<sub>2</sub>SeO<sub>3</sub>) = 10<sup>2.37</sup>"),
            ("C", "常温下，KHSeO<sub>3</sub> 溶液呈碱性"),
            ("D", "pH = 5.23 时，溶液中存在：c(K<sup>+</sup>) + c(H<sup>+</sup>) = c(OH<sup>-</sup>) + 3c(HSeO<sub>3</sub><sup>-</sup>)"),
        ],
        "correct": "D",
        "analyze": "由 lg <i>K</i><sub>a</sub> = lg <i>X</i> - pH，<i>K</i><sub>a1</sub> &gt; <i>K</i><sub>a2</sub>，故直线 a 对应第一步电离（pH=2.37 时 lg <i>X</i>=0，<i>K</i><sub>a1</sub>=10<sup>-2.37</sup>），直线 b 对应第二步电离（<i>K</i><sub>a2</sub>=10<sup>-5.23</sup>），A、B 错误。HSeO<sub>3</sub><sup>-</sup> 水解常数 <i>K</i><sub>h</sub> = <i>K</i><sub>w</sub>/<i>K</i><sub>a1</sub> = 10<sup>-11.63</sup> &lt; <i>K</i><sub>a2</sub>，电离大于水解，KHSeO<sub>3</sub> 溶液呈酸性，C 错误。pH=5.23 时 c(SeO<sub>3</sub><sup>2-</sup>)=c(HSeO<sub>3</sub><sup>-</sup>)，代入电荷守恒得 c(K<sup>+</sup>)+c(H<sup>+</sup>)=c(OH<sup>-</sup>)+c(HSeO<sub>3</sub><sup>-</sup>)+2c(SeO<sub>3</sub><sup>2-</sup>)=c(OH<sup>-</sup>)+3c(HSeO<sub>3</sub><sup>-</sup>)，D 正确。",
    },
    {
        "code": "创新考法5·第2题",
        "source": "试题调研原创｜书本P009｜深度解析P05",
        "crop": ("p012.jpg", (0.53, 0.505, 0.77, 0.605)),
        "title": "由 La、Ba、Co、O 元素组成的新型双钙钛矿型阴极材料成为低温固体氧化物燃料电池领域的一大研究热点。一种双钙钛矿型阴极材料晶体的典型结构单元（正方体）如图所示，真实的晶体中存在 5% 的 O 原子缺陷，从而让 O<sup>2-</sup> 在其中传导。<i>N</i><sub>A</sub> 为阿伏加德罗常数的值，下列说法错误的是（　　）",
        "items": [
            ("A", "该化合物的化学式为 LaBaCo<sub>2</sub>O<sub>5.7</sub>"),
            ("B", "晶体中与 La 最近且等距的 Ba 有 6 个"),
            ("C", "粒子 A、B 之间的距离为 √(3/2) <i>a</i> pm"),
            ("D", "该晶体的密度为 1940.8 / (<i>N</i><sub>A</sub> × <i>a</i><sup>3</sup> × 10<sup>-30</sup>) g·cm<sup>-3</sup>"),
        ],
        "correct": "D",
        "analyze": "题给结构单元不是完整晶胞，1 个晶胞由 8 个该小正方体组成（晶胞边长 2<i>a</i> pm）。1 个晶胞中 La=4、Ba=4、Co=8、O=24×0.95=22.8，化学式为 LaBaCo<sub>2</sub>O<sub>5.7</sub>，A 正确。与 La 最近且等距的 Ba 有 6 个，B 正确。由勾股定理粒子 A、B 间距为 √(<i>a</i><sup>2</sup> + (√2<i>a</i>/2)<sup>2</sup>) = √(3/2)<i>a</i> pm，C 正确。晶胞体积为 (2<i>a</i>)<sup>3</sup>×10<sup>-30</sup> cm<sup>3</sup> = 8<i>a</i><sup>3</sup>×10<sup>-30</sup> cm<sup>3</sup>，故密度为 1940.8 / (8<i>N</i><sub>A</sub><i>a</i><sup>3</sup>×10<sup>-30</sup>) = 242.6 / (<i>N</i><sub>A</sub><i>a</i><sup>3</sup>×10<sup>-30</sup>) g·cm<sup>-3</sup>，D 错误。",
    },
    {
        "code": "创新考法5·第3题",
        "source": "高考溯源题（链接2024河北卷T11）｜书本P009｜深度解析P05",
        "crop": ("p012.jpg", (0.535, 0.625, 0.765, 0.762)),
        "title": "络合平衡是广泛存在于自然界的平衡之一，Ni<sup>2+</sup>、Fe<sup>2+</sup>、Fe<sup>3+</sup>、SCN<sup>-</sup> 之间存在络合平衡：①Ni<sup>2+</sup> + 4SCN<sup>-</sup> ⇌ [Ni(SCN)<sub>4</sub>]<sup>2-</sup> (<i>K</i><sub>1</sub>)；②Fe<sup>2+</sup> + 6SCN<sup>-</sup> ⇌ [Fe(SCN)<sub>6</sub>]<sup>4-</sup> (<i>K</i><sub>2</sub>)；③Fe<sup>3+</sup> + 6SCN<sup>-</sup> ⇌ [Fe(SCN)<sub>6</sub>]<sup>3-</sup> (<i>K</i><sub>3</sub>)，且 <i>K</i><sub>3</sub> &gt; <i>K</i><sub>2</sub>。常温下，向 Ni(NO<sub>3</sub>)<sub>2</sub>、Fe(NO<sub>3</sub>)<sub>2</sub>、Fe(NO<sub>3</sub>)<sub>3</sub> 混合液中滴加 KSCN 溶液，混合液中 lg <i>y</i> 与 lg c(SCN<sup>-</sup>) 关系如图所示（<i>y</i> 为对应配离子与金属离子浓度之比）。下列叙述正确的是（　　）",
        "items": [
            ("A", "直线 a 代表 lg (c{[Ni(SCN)<sub>4</sub>]<sup>2-</sup>}/c(Ni<sup>2+</sup>)) 与 lg c(SCN<sup>-</sup>) 的关系"),
            ("B", "平衡常数 <i>K</i><sub>1</sub> 的数量级为 10<sup>32</sup>"),
            ("C", "[Fe(SCN)<sub>6</sub>]<sup>3-</sup> + Fe<sup>2+</sup> ⇌ [Fe(SCN)<sub>6</sub>]<sup>4-</sup> + Fe<sup>3+</sup> 反应的倾向较小"),
            ("D", "向含同浓度的 Fe<sup>2+</sup> 和 Fe<sup>3+</sup> 的溶液中滴加少量 KSCN 溶液，溶液中 c{[Fe(SCN)<sub>6</sub>]<sup>3-</sup>} &lt; c{[Fe(SCN)<sub>6</sub>]<sup>4-</sup>}"),
        ],
        "correct": "C",
        "analyze": "lg <i>y</i><sub>1</sub> = lg <i>K</i><sub>1</sub> + 4lg c(SCN<sup>-</sup>)（斜率 4），lg <i>y</i><sub>2</sub> = lg <i>K</i><sub>2</sub> + 6lg c(SCN<sup>-</sup>)（斜率 6），lg <i>y</i><sub>3</sub> = lg <i>K</i><sub>3</sub> + 6lg c(SCN<sup>-</sup>)（斜率 6）。直线 a、b 平行且 <i>K</i><sub>3</sub> &gt; <i>K</i><sub>2</sub>，故 a 为 Fe<sup>3+</sup>、b 为 Fe<sup>2+</sup>、c 为 Ni<sup>2+</sup>，A 错误。将 n(-1, 27.3) 代入 c 得 lg <i>K</i><sub>1</sub> = 31.3，<i>K</i><sub>1</sub> 数量级为 10<sup>31</sup>，B 错误。由 m(-3, 24) 得 <i>K</i><sub>3</sub>=10<sup>42</sup>，由 q(-4, 12) 得 <i>K</i><sub>2</sub>=10<sup>36</sup>，目标反应 <i>K</i> = <i>K</i><sub>2</sub>/<i>K</i><sub>3</sub> = 10<sup>-6</sup>，倾向较小，C 正确。因 <i>K</i><sub>3</sub> &gt; <i>K</i><sub>2</sub>，滴加少量 KSCN 优先生成 [Fe(SCN)<sub>6</sub>]<sup>3-</sup>，D 错误。",
    },
    {
        "code": "创新考法6·第2题",
        "source": "2025·山东淄博模拟｜书本P010｜深度解析P06",
        "title": "化学中常用标准电极电势 <i>E</i><sup>⊖</sup>（氧化型/还原型）比较物质氧化能力的大小。<i>E</i><sup>⊖</sup> 值越大，氧化型的氧化能力越强。利用下表数据进行分析，下列说法正确的是（　　）<table border='1' cellspacing='0' cellpadding='6' style='border-collapse:collapse;margin:8px 0;font-size:14px;'><tr><th>氧化型/还原型</th><th><i>E</i><sup>⊖</sup>(Co<sup>3+</sup>/Co<sup>2+</sup>)</th><th><i>E</i><sup>⊖</sup>(Fe<sup>3+</sup>/Fe<sup>2+</sup>)</th><th><i>E</i><sup>⊖</sup>(Cl<sub>2</sub>/Cl<sup>-</sup>)</th></tr><tr><td>酸性介质</td><td>1.92 V</td><td>0.77 V</td><td>1.36 V</td></tr><tr><th>氧化型/还原型</th><th><i>E</i><sup>⊖</sup>[Co(OH)<sub>3</sub>/Co(OH)<sub>2</sub>]</th><th><i>E</i><sup>⊖</sup>[Fe(OH)<sub>3</sub>/Fe(OH)<sub>2</sub>]</th><th><i>E</i><sup>⊖</sup>(ClO<sup>-</sup>/Cl<sup>-</sup>)</th></tr><tr><td>碱性介质</td><td>0.17 V</td><td><i>x</i> V</td><td>0.81 V</td></tr></table>",
        "items": [
            ("A", "推测：<i>x</i> &gt; 0.77"),
            ("B", "Co<sub>3</sub>O<sub>4</sub> 与浓盐酸发生反应：Co<sub>3</sub>O<sub>4</sub> + 6HCl(浓) = 3CoCl<sub>2</sub> + 4H<sub>2</sub>O"),
            ("C", "Fe<sub>3</sub>O<sub>4</sub> 与浓盐酸发生反应：Fe<sub>3</sub>O<sub>4</sub> + 8HCl(浓) = FeCl<sub>2</sub> + 2FeCl<sub>3</sub> + 4H<sub>2</sub>O"),
            ("D", "在等浓度的 Co<sup>2+</sup>、Fe<sup>2+</sup>、Cl<sup>-</sup> 的酸性混合液中，还原性：Co<sup>2+</sup> &gt; Cl<sup>-</sup> &gt; Fe<sup>2+</sup>"),
        ],
        "correct": "C",
        "analyze": "氧化性 Fe<sup>3+</sup> &gt; Fe(OH)<sub>3</sub>，故 <i>x</i> &lt; 0.77，A 错误。酸性介质中 <i>E</i><sup>⊖</sup>(Co<sup>3+</sup>/Co<sup>2+</sup>) &gt; <i>E</i><sup>⊖</sup>(Cl<sub>2</sub>/Cl<sup>-</sup>)，Co<sub>3</sub>O<sub>4</sub> 与浓盐酸反应会生成 Cl<sub>2</sub>（且 B 原子不守恒），B 错误。<i>E</i><sup>⊖</sup>(Cl<sub>2</sub>/Cl<sup>-</sup>) &gt; <i>E</i><sup>⊖</sup>(Fe<sup>3+</sup>/Fe<sup>2+</sup>)，Fe<sup>3+</sup> 不能氧化 Cl<sup>-</sup>，Fe<sub>3</sub>O<sub>4</sub> 与浓盐酸生成 FeCl<sub>2</sub> 和 FeCl<sub>3</sub>，C 正确。氧化性 Co<sup>3+</sup> &gt; Cl<sub>2</sub> &gt; Fe<sup>3+</sup>，故还原性 Fe<sup>2+</sup> &gt; Cl<sup>-</sup> &gt; Co<sup>2+</sup>，D 错误。",
    },
    {
        "code": "创新考法6·第3题",
        "source": "2025·河南许昌模拟改编｜书本P010-P011｜深度解析P06",
        "crop": ("p014.jpg", (0.595, 0.072, 0.775, 0.18)),
        "title": "丙烯是一种用途广泛的有机原料。已知 CH<sub>2</sub>=CHCH<sub>3</sub> 与 H<sub>2</sub>O 发生加成反应的化学方程式如下（<i>a</i>、<i>b</i> 均大于 0）：<br>Ⅰ. CH<sub>2</sub>=CHCH<sub>3</sub>(g) + H<sub>2</sub>O(g) ⇌ HOCH<sub>2</sub>CH<sub>2</sub>CH<sub>3</sub>(g)　Δ<i>H</i><sub>1</sub> = -<i>a</i> kJ·mol<sup>-1</sup><br>Ⅱ. CH<sub>2</sub>=CHCH<sub>3</sub>(g) + H<sub>2</sub>O(g) ⇌ CH<sub>3</sub>CH(OH)CH<sub>3</sub>(g)　Δ<i>H</i><sub>2</sub> = -<i>b</i> kJ·mol<sup>-1</sup><br>“反应Ⅰ”和“反应Ⅱ”均满足范特霍夫方程 ln <i>K</i><sub>p</sub> = -(Δ<i>H</i>/<i>R</i>)×(1/<i>T</i>) + <i>C</i>，其平衡常数与温度的关系如图所示。下列说法错误的是（　　）",
        "items": [
            ("A", "CH<sub>3</sub>CH(OH)CH<sub>3</sub>(g) 转化为 HOCH<sub>2</sub>CH<sub>2</sub>CH<sub>3</sub>(g) 的热化学方程式为 CH<sub>3</sub>CH(OH)CH<sub>3</sub>(g) ⇌ HOCH<sub>2</sub>CH<sub>2</sub>CH<sub>3</sub>(g)　Δ<i>H</i> = +(<i>b</i>-<i>a</i>) kJ·mol<sup>-1</sup>"),
            ("B", "若反应Ⅱ的熵变为 Δ<i>S</i>(Ⅱ)，则反应Ⅲ：CH<sub>2</sub>=CHCH<sub>3</sub>(g) + H<sub>2</sub>O(g) ⇌ CH<sub>3</sub>CH(OH)CH<sub>3</sub>(l) 的熵变 Δ<i>S</i>(Ⅲ) &lt; Δ<i>S</i>(Ⅱ)"),
            ("C", "Δ<i>H</i><sub>1</sub> &lt; Δ<i>H</i><sub>2</sub>"),
            ("D", "若在绝热恒容容器中发生上述反应，则容器内气体压强不变能说明反应达到平衡状态"),
        ],
        "correct": "C",
        "analyze": "由盖斯定律，反应Ⅰ - 反应Ⅱ得 Δ<i>H</i> = Δ<i>H</i><sub>1</sub> - Δ<i>H</i><sub>2</sub> = +(<i>b</i>-<i>a</i>) kJ·mol<sup>-1</sup>，A 正确。生成液态产物熵减更大，Δ<i>S</i>(Ⅲ) &lt; Δ<i>S</i>(Ⅱ)，B 正确。图像斜率为 -Δ<i>H</i>/<i>R</i>，斜率Ⅱ &gt; 斜率Ⅰ，故 -Δ<i>H</i><sub>2</sub> &gt; -Δ<i>H</i><sub>1</sub>，即 Δ<i>H</i><sub>1</sub> &gt; Δ<i>H</i><sub>2</sub>，C 错误。两反应均为气体分子数减小的反应，恒容压强不变说明达平衡，D 正确。",
    },
    {
        "code": "创新考法6·第4题",
        "source": "高考溯源题（链接2022河北卷T13）｜书本P011｜深度解析P06",
        "crop": ("p014.jpg", (0.545, 0.305, 0.77, 0.428)),
        "title": "甲醇制丙烯的反应为 3CH<sub>3</sub>OH(g) ⇌ C<sub>3</sub>H<sub>6</sub>(g) + 3H<sub>2</sub>O(g)　Δ<i>H</i>，已知速率常数 <i>k</i> 与反应温度 <i>T</i>、活化能 <i>E</i><sub>a</sub> 之间满足关系：<i>R</i>lg <i>k</i> = -<i>E</i><sub>a</sub>/(2.303<i>T</i>) + <i>R</i>lg <i>A</i>（<i>R</i> 为摩尔气体常数，<i>A</i> 为指前因子）。下列说法正确的是（　　）",
        "items": [
            ("A", "加催化剂能减小反应的 Δ<i>H</i>"),
            ("B", "升温、加压均能提高该反应的速率常数 <i>k</i>"),
            ("C", "已知 CH<sub>3</sub>OH、C<sub>3</sub>H<sub>6</sub> 的燃烧热可以计算该反应的 Δ<i>H</i>"),
            ("D", "若实验得出 <i>R</i>lg <i>k</i> 和 1/<i>T</i> 的关系如图所示，可计算该反应的活化能 <i>E</i><sub>a</sub> 为 184.24 kJ·mol<sup>-1</sup>"),
        ],
        "correct": "D",
        "analyze": "催化剂不改变 Δ<i>H</i>，A 错误。速率常数 <i>k</i> 只与温度、催化剂（<i>E</i><sub>a</sub>）有关，与压强无关，B 错误。燃烧热对应液态水，而本题为气态水，不能直接计算，C 错误。将 (3, 110) 与 (4, 30) 代入公式相减得 80 = <i>E</i><sub>a</sub>×10<sup>-3</sup> / 2.303，解得 <i>E</i><sub>a</sub> = 80×2.303×10<sup>3</sup> J·mol<sup>-1</sup> = 184.24 kJ·mol<sup>-1</sup>，D 正确。",
    },
    {
        "code": "创新考法6·第5题",
        "source": "2025·浙江金华模拟改编｜书本P011｜深度解析P06",
        "crop": ("p014.jpg", (0.19, 0.492, 0.65, 0.684)),
        "title": "某课题组利用盐度梯度和氧化还原工艺成功设计了如图所示的电池装置，将酸性废水中存在的高毒性 Cr<sub>2</sub>O<sub>7</sub><sup>2-</sup> 转化为 Cr<sup>3+</sup> 后再经后续处理转化为 Cr(OH)<sub>3</sub> 离开溶液。设装置内温度恒定为 298 K。<br>①对于电池正极反应：氧化型 + <i>z</i>e<sup>-</sup> = 还原型。<br>②能斯特方程：<i>E</i>(氧化型/还原型) = <i>E</i><sup>⊖</sup>(氧化型/还原型) - (0.0592 V / <i>z</i>)·lg [c(还原型)/c(氧化型)]；<i>E</i><sup>⊖</sup>(Cr<sub>2</sub>O<sub>7</sub><sup>2-</sup>/Cr<sup>3+</sup>) = 1.33 V。<br>下列说法错误的是（　　）",
        "items": [
            ("A", "该电池利用溶液盐度梯度产生电势，“C2 in”表示低浓度盐溶液"),
            ("B", "左侧电极反应式为 Cr<sub>2</sub>O<sub>7</sub><sup>2-</sup> + 6e<sup>-</sup> + 14H<sup>+</sup> = 2Cr<sup>3+</sup> + 7H<sub>2</sub>O"),
            ("C", "若正极区 c(Cr<sub>2</sub>O<sub>7</sub><sup>2-</sup>) = c(Cr<sup>3+</sup>) = 1.0 mol·L<sup>-1</sup> 恒定，当正极区 pH 由 1.0 降低为 0.5 时，正极电势升高约 0.7 V"),
            ("D", "若要升高正极电势，可增大 Cr<sub>2</sub>O<sub>7</sub><sup>2-</sup>、H<sup>+</sup> 浓度或减小 Cr<sup>3+</sup> 浓度"),
        ],
        "correct": "C",
        "analyze": "左侧电极 Cr<sub>2</sub>O<sub>7</sub><sup>2-</sup> 得电子还原为 Cr<sup>3+</sup> 为正极，电极反应式为 Cr<sub>2</sub>O<sub>7</sub><sup>2-</sup> + 6e<sup>-</sup> + 14H<sup>+</sup> = 2Cr<sup>3+</sup> + 7H<sub>2</sub>O，B 正确。Na<sup>+</sup> 通过 CM 膜移向正极、Cl<sup>-</sup> 通过 AM 膜移向负极，C2 in 为低浓度盐溶液，A 正确。pH 由 1.0 降至 0.5 时，c(H<sup>+</sup>) 变为 10<sup>0.5</sup> 倍，Δ<i>E</i> = (0.0592/6)×lg(10<sup>0.5×14</sup>) = (0.0592/6)×7 ≈ 0.069 V ≈ 0.07 V（而非 0.7 V），C 错误。增大氧化型（Cr<sub>2</sub>O<sub>7</sub><sup>2-</sup>、H<sup>+</sup>）或减小还原型（Cr<sup>3+</sup>）均能升高正极电势，D 正确。",
    },
]

def crop_image_to_b64(q_idx, page_file, box):
    src_path = os.path.join(Q_IMG_DIR, page_file)
    img = Image.open(src_path).convert("RGB")
    w, h = img.size
    x0, y0, x1, y1 = int(box[0]*w), int(box[1]*h), int(box[2]*w), int(box[3]*h)
    cropped = img.crop((x0, y0, x1, y1))
    # Resize if wider than 820px to keep base64 compact and crisp
    if cropped.width > 820:
        nh = int(cropped.height * (820 / cropped.width))
        cropped = cropped.resize((820, nh), Image.Resampling.LANCZOS)
    out_file = os.path.join(CROP_DIR, f"q{q_idx:02d}.jpg")
    # Save and ensure base64 stays comfortably under 42KB
    q = 86
    cur_img = cropped
    while True:
        buf = io.BytesIO()
        cur_img.save(buf, format="JPEG", quality=q, optimize=True)
        b64 = base64.b64encode(buf.getvalue()).decode("ascii")
        if len(b64) <= 42000:
            os.makedirs(CROP_DIR, exist_ok=True)
            with open(out_file, "wb") as f:
                f.write(buf.getvalue())
            return b64, cur_img
        if q > 66:
            q -= 6
        else:
            nw = int(cur_img.width * 0.88)
            nh = int(cur_img.height * 0.88)
            cur_img = cur_img.resize((nw, nh), Image.Resampling.LANCZOS)

def make_contact_sheet(crops):
    if not crops:
        print("No crops; skipping contact sheet.")
        return
    cols = 4
    cell_w, cell_h = 360, 220
    rows = (len(crops) + cols - 1) // cols
    sheet = Image.new("RGB", (cols * cell_w, rows * cell_h), (245, 245, 245))
    draw = ImageDraw.Draw(sheet)
    for idx, (label, im) in enumerate(crops):
        r, c = divmod(idx, cols)
        im_copy = im.copy()
        im_copy.thumbnail((cell_w - 16, cell_h - 32), Image.Resampling.LANCZOS)
        ox = c * cell_w + (cell_w - im_copy.width) // 2
        oy = r * cell_h + 24 + (cell_h - 32 - im_copy.height) // 2
        sheet.paste(im_copy, (ox, oy))
        draw.rectangle([c*cell_w, r*cell_h, (c+1)*cell_w-1, (r+1)*cell_h-1], outline=(180, 180, 180))
        draw.text((c*cell_w + 8, r*cell_h + 4), label, fill=(20, 20, 20))
    sheet_path = os.path.join(CROP_DIR, "contact_sheet.jpg")
    os.makedirs(CROP_DIR, exist_ok=True)
    sheet.save(sheet_path, format="JPEG", quality=85)
    print(f"Contact sheet saved: {sheet_path} ({len(crops)} crops)")

def load_db_cfg():
    cfg = {}
    if os.path.exists(PROPS_PATH):
        with open(PROPS_PATH, encoding="utf-8") as f:
            for line in f:
                if "=" in line and not line.strip().startswith("#"):
                    k, v = line.strip().split("=", 1)
                    cfg[k.strip()] = v.strip()
    return cfg

def get_conn():
    cfg = load_db_cfg()
    user = DB_USER if DB_USER is not None else cfg.get("spring.datasource.username", "root")
    password = DB_PASSWORD if DB_PASSWORD is not None else cfg.get("spring.datasource.password", "")
    return pymysql.connect(
        host=DB_HOST, port=DB_PORT, user=user, password=password,
        database="xzs", charset="utf8mb4", autocommit=False,
        cursorclass=pymysql.cursors.DictCursor,
    )

def backup_db():
    os.makedirs(BACKUP_DIR, exist_ok=True)
    ts = datetime.now().strftime("%Y%m%d_%H%M%S")
    out_sql = os.path.join(BACKUP_DIR, f"xzs_before_chem_pilot_{ts}.sql")
    cmd = [MYSQLDUMP]
    if MYSQL_INI and os.path.exists(MYSQL_INI):
        cmd.append(f"--defaults-extra-file={MYSQL_INI}")
    if DB_USER is not None:
        cmd.append(f"--user={DB_USER}")
    if DB_PASSWORD is not None:
        cmd.append(f"--password={DB_PASSWORD}")
    cmd += [
        f"--host={DB_HOST}", f"--port={DB_PORT}",
        "--default-character-set=utf8mb4", "--databases", "xzs",
        f"--result-file={out_sql}",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0 or not os.path.exists(out_sql) or os.path.getsize(out_sql) < 1000:
        raise RuntimeError(f"mysqldump failed: {res.stderr}")
    print(f"DB backup OK: {out_sql} ({os.path.getsize(out_sql)} bytes)")

def build_question_content(idx, q, b64_map):
    title_html = f"<div>【{q['code']}】{q['title']}</div>"
    if idx in b64_map:
        title_html += f"<div style=\"margin:8px 0;\"><img src=\"data:image/jpeg;base64,{b64_map[idx]}\" style=\"display:block;max-width:100%;height:auto;\" /></div>"
    analyze_html = f"<div>{q['analyze']}</div><div style=\"color:#666;font-size:13px;margin-top:6px;\">出处：{q['source']}</div>"
    obj = {
        "titleContent": title_html,
        "analyze": analyze_html,
        "questionItemObjects": [
            {"prefix": p, "content": f"<p>{c}</p>", "score": None, "itemUuid": None}
            for p, c in q["items"]
        ],
        "correct": q["correct"],
    }
    content_str = json.dumps(obj, ensure_ascii=False)
    byte_len = len(content_str.encode("utf-8"))
    if byte_len >= 65000:
        raise ValueError(f"Question {idx} content too large: {byte_len} bytes")
    return content_str

def import_to_db(b64_map, update_existing=False):
    conn = get_conn()
    paper_name = "化学选择题 · 随机试练卷 01（20题样卷）"
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT id, frame_text_content_id FROM t_exam_paper WHERE name=%s AND deleted=b'0'", (paper_name,))
            existing = cur.fetchone()
            if existing:
                if not update_existing:
                    print(f"Paper already exists (id={existing['id']}), skipping insert.")
                    return existing["id"]
                cur.execute("SELECT content FROM t_text_content WHERE id=%s", (existing["frame_text_content_id"],))
                frame = json.loads(cur.fetchone()["content"])
                paper_qids = [item["id"] for sec in frame for item in sec["questionItems"]]
                placeholders = ",".join(["%s"] * len(paper_qids))
                cur.execute(
                    f"SELECT q.id, q.info_text_content_id, t.content FROM t_question q JOIN t_text_content t ON q.info_text_content_id=t.id WHERE q.id IN ({placeholders})",
                    paper_qids,
                )
                rows = cur.fetchall()
                updated = 0
                for idx, q in enumerate(QUESTIONS, start=1):
                    marker = f"【{q['code']}】"
                    matched = [r for r in rows if marker in r["content"]]
                    if len(matched) != 1:
                        raise RuntimeError(f"Expected 1 match for {marker}, got {len(matched)}")
                    content_str = build_question_content(idx, q, b64_map)
                    cur.execute("UPDATE t_text_content SET content=%s WHERE id=%s", (content_str, matched[0]["info_text_content_id"]))
                    updated += 1
                conn.commit()
                print(f"Updated {updated} questions in existing paper id={existing['id']}: {paper_name}")
                return existing["id"]

            # 1. Ensure subject 化学 (高三 level=12)
            cur.execute("SELECT id FROM t_subject WHERE name='化学' AND level=12 AND deleted=b'0'")
            row = cur.fetchone()
            if row:
                subject_id = row["id"]
            else:
                cur.execute("INSERT INTO t_subject (name, level, level_name, item_order, deleted) VALUES ('化学', 12, '高三', 2, b'0')")
                subject_id = cur.lastrowid
            print(f"Subject '化学' (高三) id={subject_id}")

            now = datetime.now()
            q_ids = []
            for idx, q in enumerate(QUESTIONS, start=1):
                content_str = build_question_content(idx, q, b64_map)

                cur.execute("INSERT INTO t_text_content (content, create_time) VALUES (%s, %s)", (content_str, now))
                tc_id = cur.lastrowid

                cur.execute(
                    """INSERT INTO t_question
                       (question_type, subject_id, score, grade_level, difficult, correct, info_text_content_id, create_user, status, create_time, deleted)
                       VALUES (1, %s, 30, 12, 3, %s, %s, 2, 1, %s, b'0')""",
                    (subject_id, q["correct"], tc_id, now),
                )
                q_ids.append(cur.lastrowid)

            # Random shuffle for 20-question random paper (fixed reproducible seed)
            rng = random.Random(20261215)
            shuffled_ids = list(q_ids)
            rng.shuffle(shuffled_ids)
            frame = [{
                "name": "单项选择题（共20题，每题3分，共60分）",
                "questionItems": [{"id": qid, "itemOrder": i + 1} for i, qid in enumerate(shuffled_ids)],
            }]
            frame_str = json.dumps(frame, ensure_ascii=False)
            cur.execute("INSERT INTO t_text_content (content, create_time) VALUES (%s, %s)", (frame_str, now))
            frame_tc_id = cur.lastrowid

            cur.execute(
                """INSERT INTO t_exam_paper
                   (name, subject_id, paper_type, grade_level, score, question_count, suggest_time, frame_text_content_id, create_user, create_time, deleted)
                   VALUES (%s, %s, 1, 12, 600, 20, 30, %s, 2, %s, b'0')""",
                (paper_name, subject_id, frame_tc_id, now),
            )
            paper_id = cur.lastrowid
        conn.commit()
        print(f"Imported 20 questions (ids={q_ids[0]}..{q_ids[-1]}) and created paper id={paper_id}: {paper_name}")
        return paper_id
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()

def configure_runtime(args):
    global BASE_DIR, Q_IMG_DIR, CROP_DIR, BACKUP_DIR, PROPS_PATH, MYSQLDUMP, MYSQL_INI
    global DB_HOST, DB_PORT, DB_USER, DB_PASSWORD
    if args.base_dir:
        BASE_DIR = os.path.abspath(args.base_dir)
        Q_IMG_DIR = os.path.join(BASE_DIR, "scratch", "chem_choice_q")
        CROP_DIR = os.path.join(BASE_DIR, "scratch", "chem_pilot_crops")
        BACKUP_DIR = os.path.join(BASE_DIR, "backups")
        PROPS_PATH = os.path.join(BASE_DIR, "xzs-local", "application-local.properties")
        MYSQLDUMP = os.path.join(BASE_DIR, "xzs-local", "mysql-8.4.13-winx64", "bin", "mysqldump.exe")
        MYSQL_INI = os.path.join(BASE_DIR, "xzs-local", "mysql-root.ini")
    if args.crop_dir:
        CROP_DIR = os.path.abspath(args.crop_dir)
    if args.backup_dir:
        BACKUP_DIR = os.path.abspath(args.backup_dir)
    if args.ini:
        MYSQL_INI = os.path.abspath(args.ini)
    if args.mysqldump:
        MYSQLDUMP = os.path.abspath(args.mysqldump)
    DB_HOST = args.host
    DB_PORT = args.port
    DB_USER = args.user
    DB_PASSWORD = args.password

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--crop-only", action="store_true", help="Only crop images/contact sheet; skip DB")
    parser.add_argument("--update-existing", action="store_true", help="Update an existing pilot paper in place")
    parser.add_argument("--no-sheet", action="store_true", help="Skip contact sheet generation")
    parser.add_argument("--no-backup", action="store_true", help="Skip mysqldump backup before importing")
    parser.add_argument("--base-dir", default=None, help="Repo root holding scratch/ and xzs-local/ (default: derived from script path)")
    parser.add_argument("--crop-dir", default=None, help="Directory for cropped pilot images")
    parser.add_argument("--host", default="127.0.0.1", help="MySQL host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=3308, help="MySQL port (default: 3308)")
    parser.add_argument("--user", default=None, help="MySQL user (default: from application-local.properties)")
    parser.add_argument("--password", default=None, help="MySQL password (default: from application-local.properties)")
    parser.add_argument("--ini", default=None, help="MySQL client defaults-extra-file for backups")
    parser.add_argument("--mysqldump", default=None, help="Path to mysqldump.exe")
    parser.add_argument("--backup-dir", default=None, help="Directory for pre-import backups")
    args = parser.parse_args()
    configure_runtime(args)
    assert len(QUESTIONS) == 20, f"Expected 20 questions, got {len(QUESTIONS)}"
    b64_map = {}
    crops_for_sheet = []
    for idx, q in enumerate(QUESTIONS, start=1):
        if "crop" in q:
            b64, im = crop_image_to_b64(idx, q["crop"][0], q["crop"][1])
            b64_map[idx] = b64
            if not args.no_sheet:
                crops_for_sheet.append((f"Q{idx:02d} ({q['code']})", im))
            print(f"Cropped Q{idx:02d}: {im.size}, b64_len={len(b64)}")
    if not args.no_sheet:
        make_contact_sheet(crops_for_sheet)
    else:
        print("Skipped contact sheet (--no-sheet)")
    if not args.crop_only:
        if not args.no_backup:
            backup_db()
        import_to_db(b64_map, update_existing=args.update_existing)

if __name__ == "__main__":
    main()
