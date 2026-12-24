import argparse
import base64
import io
import json
import os
import random
import re
import subprocess
import sys
from datetime import datetime
from pathlib import Path
from PIL import Image, ImageDraw
import pymysql

BASE_DIR = str(Path(__file__).resolve().parents[1])
SCRATCH_DIR = os.path.join(BASE_DIR, "scratch")
BACKUP_DIR = os.path.join(BASE_DIR, "backups")
PROPS_PATH = os.path.join(BASE_DIR, "xzs-local", "application-local.properties")
MYSQLDUMP = os.path.join(BASE_DIR, "xzs-local", "mysql-8.4.13-winx64", "bin", "mysqldump.exe")
MYSQL_INI = os.path.join(BASE_DIR, "xzs-local", "mysql-root.ini")
DB_HOST = "127.0.0.1"
DB_PORT = 3308
DB_USER = None
DB_PASSWORD = None


def crop_image_to_b64(img_dir, page_name, box, max_kb=40, max_width=820):
    img_path = os.path.join(img_dir, page_name)
    if not os.path.exists(img_path):
        raise FileNotFoundError(f"Missing page image: {img_path}")
    with Image.open(img_path) as im:
        w, h = im.size
        x1, y1, x2, y2 = box
        crop_box = (
            max(0, int(round(w * x1))),
            max(0, int(round(h * y1))),
            min(w, int(round(w * x2))),
            min(h, int(round(h * y2))),
        )
        if crop_box[2] <= crop_box[0] + 10 or crop_box[3] <= crop_box[1] + 10:
            raise ValueError(f"Invalid crop box {box} on {page_name} -> {crop_box}")
        cropped = im.crop(crop_box).convert("RGB")

    if cropped.width > max_width:
        nh = max(1, int(round(cropped.height * max_width / cropped.width)))
        cropped = cropped.resize((max_width, nh), Image.Resampling.LANCZOS)

    cur_img = cropped
    for _ in range(5):
        for quality in (82, 74, 66, 58, 50, 42):
            buf = io.BytesIO()
            cur_img.save(buf, format="JPEG", quality=quality, optimize=True)
            data = buf.getvalue()
            if len(data) <= max_kb * 1024:
                return base64.b64encode(data).decode("ascii"), cur_img
        nw = max(240, int(cur_img.width * 0.85))
        nh = max(120, int(cur_img.height * 0.85))
        cur_img = cur_img.resize((nw, nh), Image.Resampling.LANCZOS)

    raise ValueError(f"Cannot compress crop {page_name} {box} under {max_kb}KB")


def make_contact_sheet(crops, out_path):
    if not crops:
        print("No crops in batch; skipping contact sheet.")
        return
    cols = 4
    cell_w, cell_h = 380, 240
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
        draw.rectangle([c * cell_w, r * cell_h, (c + 1) * cell_w - 1, (r + 1) * cell_h - 1], outline=(180, 180, 180))
        draw.text((c * cell_w + 8, r * cell_h + 4), label, fill=(20, 20, 20))
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    sheet.save(out_path, format="JPEG", quality=85)
    print(f"Contact sheet saved: {out_path} ({len(crops)} crops)")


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
        host=DB_HOST,
        port=DB_PORT,
        user=user,
        password=password,
        database="xzs",
        charset="utf8mb4",
        autocommit=False,
        cursorclass=pymysql.cursors.DictCursor,
    )


def backup_db(tag="chem_batch"):
    os.makedirs(BACKUP_DIR, exist_ok=True)
    ts = datetime.now().strftime("%Y%m%d_%H%M%S")
    out_sql = os.path.join(BACKUP_DIR, f"xzs_before_{tag}_{ts}.sql")
    cmd = [MYSQLDUMP]
    if MYSQL_INI and os.path.exists(MYSQL_INI):
        cmd.append(f"--defaults-extra-file={MYSQL_INI}")
    if DB_USER is not None:
        cmd.append(f"--user={DB_USER}")
    if DB_PASSWORD is not None:
        cmd.append(f"--password={DB_PASSWORD}")
    cmd += [
        f"--host={DB_HOST}",
        f"--port={DB_PORT}",
        "--default-character-set=utf8mb4",
        "--databases",
        "xzs",
        f"--result-file={out_sql}",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0 or not os.path.exists(out_sql) or os.path.getsize(out_sql) < 1000:
        raise RuntimeError(f"mysqldump failed: {res.stderr}")
    print(f"DB backup OK: {out_sql} ({os.path.getsize(out_sql)} bytes)")
    return out_sql


def validate_and_build(questions, default_img_dir, collect_crops=True):
    built = []
    crops_for_sheet = []
    seen_codes = set()
    for idx, q in enumerate(questions, start=1):
        code = q["code"].strip()
        if not code:
            raise ValueError(f"Question #{idx} missing code")
        if code in seen_codes:
            raise ValueError(f"Duplicate code in batch: {code}")
        seen_codes.add(code)

        q_type = int(q.get("question_type", 1))
        if q_type not in (1, 2, 5):
            raise ValueError(f"{code}: unsupported question_type={q_type}")

        title = q["title"].strip()
        analyze = q["analyze"].strip()
        source = q["source"].strip()
        correct = q["correct"].strip()
        items = q.get("items") or []
        if not title or not analyze or not correct:
            raise ValueError(f"{code}: empty title, analyze or correct")

        if q_type in (1, 2):
            if len(items) < 2:
                raise ValueError(f"{code}: expected options, got {len(items)}")
            prefixes = [p.strip().upper() for p, _ in items]
            correct_parts = [c.strip().upper() for c in correct.split(",") if c.strip()]
            if not correct_parts or any(c not in prefixes for c in correct_parts):
                raise ValueError(f"{code}: correct={correct} not in {prefixes}")
            correct = ",".join(correct_parts)
            score = int(q.get("score", 30 if q_type == 1 else 40))
        else:
            score = int(q.get("score", 100))

        img_dir = os.path.join(SCRATCH_DIR, q.get("image_dir", default_img_dir))
        crop_specs = []
        if q.get("crops"):
            crop_specs = q["crops"]
        elif q.get("crop"):
            crop_specs = [q["crop"]]
        analyze_crop_specs = q.get("analyze_crops") or []

        total_imgs = len(crop_specs) + len(analyze_crop_specs)
        max_kb = 40 if total_imgs <= 1 else max(12, 38 // total_imgs)

        b64_list = []
        for c_idx, (page_name, box) in enumerate(crop_specs, start=1):
            b64, im = crop_image_to_b64(img_dir, page_name, box, max_kb=max_kb)
            b64_list.append(b64)
            if collect_crops:
                tag = f"#{idx:02d} {page_name}" if len(crop_specs) == 1 else f"#{idx:02d}-{c_idx} {page_name}"
                crops_for_sheet.append((tag, im))

        analyze_b64_list = []
        for a_idx, (page_name, box) in enumerate(analyze_crop_specs, start=1):
            b64, im = crop_image_to_b64(img_dir, page_name, box, max_kb=max_kb)
            analyze_b64_list.append(b64)
            if collect_crops:
                crops_for_sheet.append((f"#{idx:02d}A{a_idx} {page_name}", im))

        title_html = f"<div>【{code}】{title}</div>"
        for b64 in b64_list:
            title_html += f'<div style="margin:8px 0;"><img src="data:image/jpeg;base64,{b64}" style="display:block;max-width:100%;height:auto;" /></div>'
        analyze_html = f"<div>{analyze}</div>"
        for b64 in analyze_b64_list:
            analyze_html += f'<div style="margin:8px 0;"><img src="data:image/jpeg;base64,{b64}" style="display:block;max-width:100%;height:auto;" /></div>'
        analyze_html += f'<div style="color:#666;font-size:13px;margin-top:6px;">出处：{source}</div>'

        obj = {
            "titleContent": title_html,
            "analyze": analyze_html,
            "questionItemObjects": [
                {"prefix": p.strip().upper(), "content": f"<p>{c.strip()}</p>", "score": None, "itemUuid": None}
                for p, c in items
            ],
            "correct": correct,
        }
        content_str = json.dumps(obj, ensure_ascii=False)
        byte_len = len(content_str.encode("utf-8"))
        if byte_len >= 65000:
            raise ValueError(f"{code}: content too large ({byte_len} bytes >= 65000)")
        built.append((code, q_type, score, correct, content_str, byte_len))
    return built, crops_for_sheet


def import_batches(built_items, paper_prefix="化学选择题 · 随机试练卷", subject_name="化学", grade_level=12, flush_remainder=False, seed=20261215):
    conn = get_conn()
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT id FROM t_subject WHERE name=%s AND level=%s AND deleted=b'0'", (subject_name, grade_level))
            row = cur.fetchone()
            if not row:
                raise RuntimeError(f"Subject not found: {subject_name} level={grade_level}")
            subject_id = row["id"]

            # Existing codes for dedup
            cur.execute(
                "SELECT q.id, t.content FROM t_question q JOIN t_text_content t ON q.info_text_content_id=t.id WHERE q.subject_id=%s AND q.deleted=b'0'",
                (subject_id,),
            )
            existing_codes = set()
            for r in cur.fetchall():
                m = re.search(r"【([^】]+)】", r["content"])
                if m:
                    existing_codes.add(m.group(1))

            now = datetime.now()
            inserted = []
            skipped = []
            for code, q_type, score, correct, content_str, byte_len in built_items:
                if code in existing_codes:
                    skipped.append(code)
                    continue
                cur.execute("INSERT INTO t_text_content (content, create_time) VALUES (%s, %s)", (content_str, now))
                tc_id = cur.lastrowid
                cur.execute(
                    """INSERT INTO t_question
                       (question_type, subject_id, score, grade_level, difficult, correct, info_text_content_id, create_user, status, create_time, deleted)
                       VALUES (%s, %s, %s, %s, 3, %s, %s, 2, 1, %s, b'0')""",
                    (q_type, subject_id, score, grade_level, correct, tc_id, now),
                )
                inserted.append((cur.lastrowid, code))
                existing_codes.add(code)

            # Find all unassigned questions for this subject
            cur.execute(
                "SELECT id, name, frame_text_content_id FROM t_exam_paper WHERE subject_id=%s AND deleted=b'0' ORDER BY id",
                (subject_id,),
            )
            papers = cur.fetchall()
            assigned_qids = set()
            max_paper_num = 0
            for p in papers:
                m = re.search(r"随机试练卷\s*(\d+)", p["name"])
                if m:
                    max_paper_num = max(max_paper_num, int(m.group(1)))
                cur.execute("SELECT content FROM t_text_content WHERE id=%s", (p["frame_text_content_id"],))
                f_row = cur.fetchone()
                if f_row:
                    for sec in json.loads(f_row["content"]):
                        for item in sec.get("questionItems", []):
                            assigned_qids.add(item["id"])

            cur.execute(
                "SELECT id, question_type, score FROM t_question WHERE subject_id=%s AND grade_level=%s AND deleted=b'0' ORDER BY id",
                (subject_id, grade_level),
            )
            unassigned = [r for r in cur.fetchall() if r["id"] not in assigned_qids]

            created_papers = []
            rng = random.Random(seed + max_paper_num)
            while len(unassigned) >= 20 or (flush_remainder and len(unassigned) > 0):
                chunk_size = 20 if len(unassigned) >= 20 else len(unassigned)
                chunk = unassigned[:chunk_size]
                unassigned = unassigned[chunk_size:]
                rng.shuffle(chunk)
                max_paper_num += 1
                paper_name = f"{paper_prefix} {max_paper_num:02d}（{chunk_size}题）"

                # Group by question_type (1=单选, 2=多选, 5=简答) for clean paper sections
                type_labels = {1: "单项选择题", 2: "多项选择题", 5: "综合简答题"}
                frame = []
                order_no = 1
                total_score = 0
                for qt in (1, 2, 5):
                    group = [r for r in chunk if r["question_type"] == qt]
                    if not group:
                        continue
                    sec_score = sum(r["score"] for r in group)
                    total_score += sec_score
                    items_sec = []
                    for r in group:
                        items_sec.append({"id": r["id"], "itemOrder": order_no})
                        order_no += 1
                    frame.append({
                        "name": f"{type_labels[qt]}（共{len(group)}题，共{sec_score // 10}分）",
                        "questionItems": items_sec,
                    })

                cur.execute("INSERT INTO t_text_content (content, create_time) VALUES (%s, %s)", (json.dumps(frame, ensure_ascii=False), now))
                frame_tc_id = cur.lastrowid
                cur.execute(
                    """INSERT INTO t_exam_paper
                       (name, subject_id, paper_type, grade_level, score, question_count, suggest_time, frame_text_content_id, create_user, create_time, deleted)
                       VALUES (%s, %s, 1, %s, %s, %s, %s, %s, 2, %s, b'0')""",
                    (paper_name, subject_id, grade_level, total_score, chunk_size, max(20, chunk_size + 15), frame_tc_id, now),
                )
                created_papers.append((cur.lastrowid, paper_name, chunk_size))

        conn.commit()
        print(f"Inserted: {len(inserted)} questions, Skipped (already exists): {len(skipped)}")
        if created_papers:
            for pid, pname, cnt in created_papers:
                print(f"Created paper id={pid}: {pname} ({cnt} questions)")
        print(f"Unassigned pool remaining: {len(unassigned)} questions")
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def configure_runtime(args):
    global BASE_DIR, SCRATCH_DIR, BACKUP_DIR, PROPS_PATH, MYSQLDUMP, MYSQL_INI
    global DB_HOST, DB_PORT, DB_USER, DB_PASSWORD
    if args.base_dir:
        BASE_DIR = os.path.abspath(args.base_dir)
        SCRATCH_DIR = os.path.join(BASE_DIR, "scratch")
        BACKUP_DIR = os.path.join(BASE_DIR, "backups")
        PROPS_PATH = os.path.join(BASE_DIR, "xzs-local", "application-local.properties")
        MYSQLDUMP = os.path.join(BASE_DIR, "xzs-local", "mysql-8.4.13-winx64", "bin", "mysqldump.exe")
        MYSQL_INI = os.path.join(BASE_DIR, "xzs-local", "mysql-root.ini")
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
    parser.add_argument("batch_files", nargs="+", help="JSON files with question lists")
    parser.add_argument("--crop-only", action="store_true", help="Only validate, crop images, and build contact sheet")
    parser.add_argument("--flush-remainder", action="store_true", help="Also create a final paper for <20 remaining questions")
    parser.add_argument("--img-dir", default="chem_choice_q", help="Default subfolder under scratch/ for page images")
    parser.add_argument("--subject", default="化学", help="Subject name in t_subject (e.g. 化学, 生物)")
    parser.add_argument("--paper-prefix", default="化学选择题 · 随机试练卷", help="Exam paper name prefix")
    parser.add_argument("--backup-tag", default="chem_batch", help="Backup filename tag")
    parser.add_argument("--sheet-out", default=None, help="Path to contact sheet JPEG")
    parser.add_argument("--no-sheet", action="store_true", help="Skip contact sheet generation")
    parser.add_argument("--no-backup", action="store_true", help="Skip mysqldump backup before importing")
    parser.add_argument("--base-dir", default=None, help="Repo root holding scratch/ and xzs-local/ (default: derived from script path)")
    parser.add_argument("--host", default="127.0.0.1", help="MySQL host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=3308, help="MySQL port (default: 3308)")
    parser.add_argument("--user", default=None, help="MySQL user (default: from application-local.properties)")
    parser.add_argument("--password", default=None, help="MySQL password (default: from application-local.properties)")
    parser.add_argument("--ini", default=None, help="MySQL client defaults-extra-file for backups")
    parser.add_argument("--mysqldump", default=None, help="Path to mysqldump.exe")
    parser.add_argument("--backup-dir", default=None, help="Directory for pre-import backups")
    args = parser.parse_args()
    configure_runtime(args)

    all_questions = []
    for bf in args.batch_files:
        with open(bf, encoding="utf-8") as f:
            data = json.load(f)
            all_questions.extend(data)

    built, crops = validate_and_build(all_questions, args.img_dir, collect_crops=not args.no_sheet)
    max_bytes = max((b[5] for b in built), default=0)
    print(f"Validated {len(built)} questions (max JSON size: {max_bytes} bytes, crops: {len(crops)})")

    if not args.no_sheet:
        sheet_out = args.sheet_out
        if not sheet_out:
            stem = os.path.splitext(os.path.basename(args.batch_files[0]))[0]
            sheet_out = os.path.join(os.path.dirname(os.path.abspath(args.batch_files[0])), f"{stem}_contact_sheet.jpg")
        make_contact_sheet(crops, sheet_out)
    else:
        print("Skipped contact sheet (--no-sheet)")

    if not args.crop_only:
        if not args.no_backup:
            backup_db(tag=args.backup_tag)
        import_batches(
            built,
            paper_prefix=args.paper_prefix,
            subject_name=args.subject,
            flush_remainder=args.flush_remainder,
        )


if __name__ == "__main__":
    main()
