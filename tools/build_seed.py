#!/usr/bin/env python
"""Build a clean xzs seed database (schema + subjects + questions + papers + 2 users)
on private temporary MySQL 8.4 instances, dump it, then round-trip verify the dump.

All temporary files live in an ASCII-only work directory (default:
C:\\Users\\Public\\hq-seed-build\\seed-work). The work directory is marked and can be
safely wiped on the next run; instances are shut down with mysqladmin shutdown.
"""
import argparse
import base64
import hashlib
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import time
import zipfile
from datetime import datetime
from pathlib import Path

RESERVED_PORTS = {3308, 8000}
ALLOWED_NONEMPTY_TABLES = {
    "t_subject", "t_question", "t_exam_paper", "t_text_content", "t_user",
}
EXPECTED_TABLES = {
    "t_exam_paper", "t_exam_paper_answer", "t_exam_paper_question_customer_answer",
    "t_message", "t_message_user", "t_question", "t_subject", "t_task_exam",
    "t_task_exam_customer_answer", "t_text_content", "t_user", "t_user_event_log",
    "t_user_token",
}
DEFAULT_WORK_DIR = r"C:\Users\Public\hq-seed-build\seed-work"
MARKER_NAME = ".hq-seed-build-workdir"

pymysql = None
DictCursor = None


# ---------------------------------------------------------------------------
# Small DER / RSA helpers (pure Python; matches SunJCE Cipher.getInstance("RSA")
# which is RSA/ECB/PKCS1Padding over UTF-8 plaintext, Base64 output).
# ---------------------------------------------------------------------------
def _der_read_len(data, i):
    b = data[i]
    i += 1
    if b < 0x80:
        return b, i
    n = b & 0x7F
    return int.from_bytes(data[i:i + n], "big"), i + n


def _der_read_tlv(data, i=0):
    tag = data[i]
    i += 1
    length, i = _der_read_len(data, i)
    value = data[i:i + length]
    return tag, value, i + length


def _der_children(data):
    out = []
    i = 0
    while i < len(data):
        tag, value, i = _der_read_tlv(data, i)
        out.append((tag, value))
    return out


def parse_rsa_public_key(pub_b64):
    der = base64.b64decode(pub_b64)
    tag, seq, _ = _der_read_tlv(der)
    assert tag == 0x30
    top = _der_children(seq)
    bit_string = [v for t, v in top if t == 0x03][0]
    assert bit_string[0] == 0
    inner_tag, inner_seq, _ = _der_read_tlv(bit_string[1:])
    assert inner_tag == 0x30
    ints = [int.from_bytes(v, "big") for t, v in _der_children(inner_seq) if t == 0x02]
    return ints[0], ints[1]  # modulus, exponent


def parse_rsa_private_key(priv_b64):
    der = base64.b64decode(priv_b64)
    tag, seq, _ = _der_read_tlv(der)
    assert tag == 0x30
    top = _der_children(seq)
    octets = [v for t, v in top if t == 0x04][0]
    inner_tag, inner_seq, _ = _der_read_tlv(octets)
    assert inner_tag == 0x30
    ints = [int.from_bytes(v, "big") for t, v in _der_children(inner_seq) if t == 0x02]
    return ints[1], ints[3]  # modulus, private exponent


def rsa_encrypt_pkcs1_v15(plaintext, n, e):
    msg = plaintext.encode("utf-8")
    k = (n.bit_length() + 7) // 8
    ps_len = k - len(msg) - 3
    if ps_len < 8:
        raise ValueError("plaintext too long for RSA key")
    ps = bytearray()
    while len(ps) < ps_len:
        chunk = secrets.token_bytes(max(32, ps_len - len(ps)))
        ps.extend(b for b in chunk if b != 0)
    em = b"\x00\x02" + bytes(ps[:ps_len]) + b"\x00" + msg
    c = pow(int.from_bytes(em, "big"), e, n)
    return base64.b64encode(c.to_bytes(k, "big")).decode("ascii")


def rsa_decrypt_pkcs1_v15(cipher_b64, n, d):
    k = (n.bit_length() + 7) // 8
    c = int.from_bytes(base64.b64decode(cipher_b64), "big")
    em = pow(c, d, n).to_bytes(k, "big")
    if em[0] != 0 or em[1] != 2:
        raise ValueError("RSA PKCS#1 v1.5 padding check failed")
    sep = em.index(0, 2)
    return em[sep + 1:].decode("utf-8")


def load_jar_keys(jar_path):
    with zipfile.ZipFile(jar_path) as z:
        text = z.read("BOOT-INF/classes/application.yml").decode("utf-8")
    pub = re.search(r"^\s*publicKey:\s*(\S+)\s*$", text, re.MULTILINE)
    priv = re.search(r"^\s*privateKey:\s*(\S+)\s*$", text, re.MULTILINE)
    if not pub or not priv:
        raise RuntimeError("Cannot find pwdKey publicKey/privateKey in jar application.yml")
    return pub.group(1), priv.group(1)


# ---------------------------------------------------------------------------
# Process / file helpers
# ---------------------------------------------------------------------------
def find_free_port():
    for _ in range(100):
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        if port not in RESERVED_PORTS:
            return port
    raise RuntimeError("Cannot allocate a free local port")


def format_cmd(cmd):
    return subprocess.list2cmdline([str(x) for x in cmd])


def tail_text(path, max_lines=40):
    try:
        data = Path(path).read_bytes().decode("utf-8", errors="replace")
    except OSError:
        return ""
    lines = data.splitlines()
    return "\n".join(lines[-max_lines:])


def retry_rmtree(path, attempts=10):
    path = Path(path)
    if not path.exists():
        return
    last_err = None
    for _ in range(attempts):
        try:
            shutil.rmtree(path)
            return
        except OSError as exc:
            last_err = exc
            time.sleep(0.5)
    raise last_err


def prepare_workdir(work_dir):
    work_dir = Path(work_dir).resolve()
    try:
        str(work_dir).encode("ascii")
    except UnicodeEncodeError:
        raise SystemExit(f"Work dir must be ASCII-only for MySQL: {work_dir}")
    marker = work_dir / MARKER_NAME
    if work_dir.exists():
        if marker.exists():
            retry_rmtree(work_dir)
        else:
            existing = list(work_dir.iterdir())
            if existing:
                raise SystemExit(f"Refusing to clear non-empty dir without marker: {work_dir}")
    work_dir.mkdir(parents=True, exist_ok=True)
    marker.write_text("hq-seed-build temporary work dir; safe to delete\n", encoding="ascii")
    return work_dir


def load_importer_deps(args):
    global pymysql, DictCursor
    for dep in reversed(args.py_deps):
        if dep not in sys.path:
            sys.path.insert(0, dep)
    import pymysql as pymysql_mod
    pymysql = pymysql_mod
    DictCursor = pymysql_mod.cursors.DictCursor


def db_connect(port, database=None):
    kwargs = dict(
        host="127.0.0.1", port=port, user="root", password="",
        charset="utf8mb4", autocommit=True, cursorclass=DictCursor,
    )
    if database:
        kwargs["database"] = database
    return pymysql.connect(**kwargs)


class TempMySQL:
    def __init__(self, name, mysql_root, work_dir, port):
        self.name = name
        self.mysql_root = Path(mysql_root)
        self.bin_dir = self.mysql_root / "bin"
        self.mysqld = self.bin_dir / "mysqld.exe"
        self.mysql = self.bin_dir / "mysql.exe"
        self.mysqladmin = self.bin_dir / "mysqladmin.exe"
        self.mysqldump = self.bin_dir / "mysqldump.exe"
        for exe in (self.mysqld, self.mysql, self.mysqladmin, self.mysqldump):
            if not exe.exists():
                raise RuntimeError(f"Missing MySQL executable: {exe}")
        self.inst_dir = Path(work_dir) / name
        self.datadir = self.inst_dir / "data"
        self.log_path = self.inst_dir / f"{name}.log"
        self.port = port
        self.proc = None
        self.log_fh = None

    def initialize(self):
        self.inst_dir.mkdir(parents=True, exist_ok=True)
        self.datadir.mkdir(parents=True, exist_ok=False)
        cmd = [
            str(self.mysqld), "--initialize-insecure",
            f"--basedir={self.mysql_root}",
            f"--datadir={self.datadir}",
            "--console",
        ]
        res = subprocess.run(cmd, capture_output=True, timeout=180)
        out = (res.stdout + res.stderr).decode("utf-8", errors="replace")
        self.init_output = out
        if res.returncode != 0 or not (self.datadir / "mysql").is_dir():
            raise RuntimeError(f"[{self.name}] mysqld --initialize-insecure failed (rc={res.returncode}):\n{out[-3000:]}")
        return cmd

    def start(self):
        cmd = [
            str(self.mysqld),
            f"--basedir={self.mysql_root}",
            f"--datadir={self.datadir}",
            "--bind-address=127.0.0.1",
            f"--port={self.port}",
            "--mysqlx=0",
            "--default-time-zone=+08:00",
            "--character-set-server=utf8mb4",
            "--collation-server=utf8mb4_0900_ai_ci",
            "--disable-log-bin",
            "--console",
        ]
        self.log_fh = open(self.log_path, "ab")
        self.proc = subprocess.Popen(
            cmd, stdin=subprocess.DEVNULL, stdout=self.log_fh, stderr=subprocess.STDOUT,
            cwd=str(self.inst_dir),
        )
        ping_cmd = [
            str(self.mysqladmin), "--protocol=TCP", "-h", "127.0.0.1",
            "-P", str(self.port), "-u", "root", "ping",
        ]
        deadline = time.time() + 90
        while time.time() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError(
                    f"[{self.name}] mysqld exited early (rc={self.proc.returncode}):\n{tail_text(self.log_path)}"
                )
            res = subprocess.run(ping_cmd, capture_output=True, timeout=10)
            if res.returncode == 0:
                return cmd
            time.sleep(0.5)
        raise RuntimeError(f"[{self.name}] mysqld did not become ready on port {self.port}:\n{tail_text(self.log_path)}")

    def run_mysql_file(self, sql_file):
        cmd = [
            str(self.mysql), "--protocol=TCP", "-h", "127.0.0.1", "-P", str(self.port),
            "-u", "root", "--default-character-set=utf8mb4",
        ]
        with open(sql_file, "rb") as fh:
            res = subprocess.run(cmd, stdin=fh, capture_output=True, timeout=300)
        if res.returncode != 0:
            err = (res.stdout + res.stderr).decode("utf-8", errors="replace")
            raise RuntimeError(f"[{self.name}] mysql import failed for {sql_file}:\n{err[-3000:]}")
        return cmd

    def dump(self, out_file, database="xzs"):
        cmd = [
            str(self.mysqldump), "--protocol=TCP", "-h", "127.0.0.1", "-P", str(self.port),
            "-u", "root", "--default-character-set=utf8mb4", "--single-transaction",
            "--routines", "--triggers", "--databases", database,
            f"--result-file={out_file}",
        ]
        res = subprocess.run(cmd, capture_output=True, timeout=300)
        if res.returncode != 0 or not Path(out_file).exists():
            err = (res.stdout + res.stderr).decode("utf-8", errors="replace")
            raise RuntimeError(f"[{self.name}] mysqldump failed (rc={res.returncode}):\n{err[-3000:]}")
        return cmd

    def stop(self):
        if self.proc is None:
            return
        if self.proc.poll() is None:
            cmd = [
                str(self.mysqladmin), "--protocol=TCP", "-h", "127.0.0.1",
                "-P", str(self.port), "-u", "root", "shutdown",
            ]
            try:
                subprocess.run(cmd, capture_output=True, timeout=30)
            except Exception:
                pass
            try:
                self.proc.wait(timeout=60)
            except subprocess.TimeoutExpired:
                self.proc.terminate()
                try:
                    self.proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    self.proc.kill()
                    self.proc.wait(timeout=10)
        if self.log_fh is not None:
            try:
                self.log_fh.close()
            except OSError:
                pass
            self.log_fh = None
        self.proc = None


# ---------------------------------------------------------------------------
# Seed building
# ---------------------------------------------------------------------------
def read_json_count(files):
    total = 0
    codes = []
    for f in files:
        data = json.loads(Path(f).read_text(encoding="utf-8"))
        total += len(data)
        codes.extend(str(q.get("code", "")).strip() for q in data)
    dupes = sorted({c for c in codes if codes.count(c) > 1})
    return total, dupes


def run_importer(label, script, positional_files, option_args, args, work_dir, env):
    log_path = work_dir / "logs" / f"{label}.log"
    cmd = [args.python, str(script)] + [str(x) for x in positional_files] + [str(x) for x in option_args]
    started = time.time()
    with open(log_path, "wb") as lf:
        try:
            res = subprocess.run(
                cmd, stdout=lf, stderr=subprocess.STDOUT, env=env,
                cwd=str(script.parent.parent), timeout=args.importer_timeout,
            )
        except subprocess.TimeoutExpired:
            raise RuntimeError(f"Importer {label} timed out after {args.importer_timeout}s:\n{tail_text(log_path, 20)}")
    elapsed = time.time() - started
    text = log_path.read_bytes().decode("utf-8", errors="replace")
    if res.returncode != 0:
        raise RuntimeError(f"Importer {label} failed (rc={res.returncode}):\n{text[-4000:]}")
    print(f"[importer:{label}] OK in {elapsed:.1f}s")
    for line in text.splitlines()[-8:]:
        print("  " + line)
    return {"label": label, "command": format_cmd(cmd), "elapsed": elapsed, "tail": text.splitlines()[-12:]}


def generate_admin_password():
    alphabet_upper = "ABCDEFGHJKLMNPQRSTUVWXYZ"
    alphabet_lower = "abcdefghijkmnopqrstuvwxyz"
    digits = "23456789"
    all_chars = alphabet_upper + alphabet_lower + digits
    while True:
        chars = [
            secrets.choice(alphabet_upper),
            secrets.choice(alphabet_lower),
            secrets.choice(digits),
        ] + [secrets.choice(all_chars) for _ in range(9)]
        secrets.SystemRandom().shuffle(chars)
        pw = "".join(chars)
        if (any(c.isupper() for c in pw) and any(c.islower() for c in pw)
                and any(c.isdigit() for c in pw)):
            return pw


def generate_student_password():
    return str(100000 + secrets.randbelow(900000))


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_seed_dump(verify_port, seed_path, credentials, creds_path, jar_private_key, seed_sql_batches):
    """Assertions against a fresh MySQL instance loaded from the generated dump."""
    checks = []

    def check(name, ok, detail):
        checks.append({"name": name, "ok": bool(ok), "detail": str(detail)})
        if not ok:
            raise AssertionError(f"CHECK FAILED: {name}: {detail}")

    conn = db_connect(verify_port, database="xzs")
    try:
        cur = conn.cursor()

        cur.execute(
            "SELECT TABLE_NAME AS t FROM information_schema.tables "
            "WHERE table_schema='xzs' AND table_type='BASE TABLE' ORDER BY TABLE_NAME"
        )
        tables = sorted([r["t"] for r in cur.fetchall()])
        check("schema_tables", set(tables) == EXPECTED_TABLES,
              f"{len(tables)} tables: {', '.join(tables)}")

        table_counts = {}
        for t in tables:
            cur.execute(f"SELECT COUNT(*) AS c FROM `{t}`")
            table_counts[t] = int(cur.fetchone()["c"])
        ok = True
        detail = []
        for t, c in table_counts.items():
            if t in ALLOWED_NONEMPTY_TABLES:
                if c <= 0:
                    ok = False
                detail.append(f"{t}={c}")
            else:
                if c != 0:
                    ok = False
                detail.append(f"{t}={c}")
        check("table_counts_and_empty_runtime_tables", ok, ", ".join(detail))
        check("no_answer_or_personal_log_tables", all(table_counts[t] == 0 for t in tables if t not in ALLOWED_NONEMPTY_TABLES),
              f"non-seed tables all zero: {sorted(ALLOWED_NONEMPTY_TABLES)} are the only non-empty tables")

        cur.execute(
            "SELECT id, name, level, level_name, item_order, CAST(deleted AS UNSIGNED) AS deleted_int "
            "FROM t_subject ORDER BY item_order, id"
        )
        subjects = cur.fetchall()
        subj_tuples = [(r["name"], r["level"], r["level_name"], r["item_order"], r["deleted_int"]) for r in subjects]
        check("t_subject_rows", subj_tuples == [
            ("生物", 12, "高三", 1, 0), ("化学", 12, "高三", 2, 0),
        ], subj_tuples)

        cur.execute("SELECT COUNT(*) AS c FROM t_question")
        q_total_all = int(cur.fetchone()["c"])
        cur.execute("SELECT COUNT(*) AS c FROM t_question WHERE deleted=b'0'")
        q_total = int(cur.fetchone()["c"])
        cur.execute(
            "SELECT s.name AS subject, COUNT(*) AS c FROM t_question q "
            "JOIN t_subject s ON q.subject_id=s.id WHERE q.deleted=b'0' GROUP BY s.name"
        )
        q_by_subject = {r["subject"]: int(r["c"]) for r in cur.fetchall()}
        check("t_question_total", q_total == q_total_all == 2396,
              f"total={q_total_all}, deleted=0 -> active={q_total}")
        check("t_question_by_subject", q_by_subject == {"生物": 1000, "化学": 1396}, q_by_subject)
        cur.execute("SELECT COUNT(*) AS c FROM t_question WHERE grade_level<>12 OR grade_level IS NULL")
        bad_grade = int(cur.fetchone()["c"])
        check("all_questions_grade_12", bad_grade == 0, f"grade_level<>12 count={bad_grade}")

        cur.execute(
            "SELECT p.id, p.name, p.subject_id, p.grade_level, p.score, p.question_count, "
            "p.frame_text_content_id, s.name AS subject_name, s.level AS subject_level, "
            "t.content AS frame_content, CAST(p.deleted AS UNSIGNED) AS deleted_int "
            "FROM t_exam_paper p JOIN t_subject s ON p.subject_id=s.id "
            "JOIN t_text_content t ON p.frame_text_content_id=t.id ORDER BY p.id"
        )
        papers = cur.fetchall()
        check("t_exam_paper_total", len(papers) == 121 and all(p["deleted_int"] == 0 for p in papers),
              f"papers={len(papers)}, deleted=0")
        by_subject_papers = {}
        by_prefix = {}
        for p in papers:
            by_subject_papers[p["subject_name"]] = by_subject_papers.get(p["subject_name"], 0) + 1
            for prefix in ("生物 · 随机试练卷", "化学选择题 · 随机试练卷", "化学双练 · 随机试练卷"):
                if p["name"].startswith(prefix):
                    by_prefix[prefix] = by_prefix.get(prefix, 0) + 1
        check("t_exam_paper_by_subject", by_subject_papers == {"生物": 50, "化学": 71}, by_subject_papers)
        check("t_exam_paper_by_prefix", by_prefix == {
            "生物 · 随机试练卷": 50,
            "化学选择题 · 随机试练卷": 18,
            "化学双练 · 随机试练卷": 53,
        }, by_prefix)
        check("all_papers_grade_12", all(p["grade_level"] == 12 and p["subject_level"] == 12 for p in papers),
              "all 121 papers grade_level=12 and subject level=12")

        cur.execute(
            "SELECT q.id, q.subject_id, q.grade_level, q.score FROM t_question q "
            "WHERE q.deleted=b'0' ORDER BY q.id"
        )
        q_rows = cur.fetchall()
        q_map = {int(r["id"]): r for r in q_rows}
        coverage = {}
        total_items = 0
        bad_frames = []
        for p in papers:
            frame = json.loads(p["frame_content"])
            ids = []
            for sec in frame:
                for item in sec.get("questionItems", []):
                    ids.append(int(item["id"]))
            total_items += len(ids)
            if len(ids) != int(p["question_count"]):
                bad_frames.append((p["id"], "count_mismatch", len(ids), p["question_count"]))
            score_sum = 0
            for qid in ids:
                q = q_map.get(qid)
                if q is None:
                    bad_frames.append((p["id"], "missing_q", qid))
                    continue
                if int(q["subject_id"]) != int(p["subject_id"]) or int(q["grade_level"]) != 12:
                    bad_frames.append((p["id"], "subject_or_grade", qid))
                score_sum += int(q["score"] or 0)
                coverage[qid] = coverage.get(qid, 0) + 1
            if score_sum != int(p["score"] or 0):
                bad_frames.append((p["id"], "score_mismatch", score_sum, p["score"]))
        check("paper_frames_valid", not bad_frames and total_items == 2396,
              f"items={total_items}, frame issues={bad_frames[:5]}")
        missing = sorted(set(q_map) - set(coverage))
        duplicated = sorted([qid for qid, c in coverage.items() if c != 1])
        check("every_question_covered_once_in_grade12_paper", not missing and not duplicated,
              f"covered={len(coverage)}/{len(q_map)}, missing={len(missing)}, duplicated={len(duplicated)}")

        cur.execute(
            "SELECT id, user_name, password, role, user_level, CAST(deleted AS UNSIGNED) AS deleted_int "
            "FROM t_user ORDER BY id"
        )
        users = cur.fetchall()
        check("t_user_only_two_default_rows",
              len(users) == 2 and [u["user_name"] for u in users] == ["student", "admin"]
              and all(u["deleted_int"] == 0 for u in users),
              [(u["id"], u["user_name"], u["role"], u["user_level"]) for u in users])
        user_map = {u["user_name"]: u for u in users}
        admin = user_map.get("admin", {})
        student = user_map.get("student", {})
        check("roles_and_user_level",
              int(admin.get("role", 0)) == 3 and int(student.get("user_level", 0)) == 12,
              f"admin role={admin.get('role')} user_level={admin.get('user_level')}; "
              f"student role={student.get('role')} user_level={student.get('user_level')}")
        dec_admin = rsa_decrypt_pkcs1_v15(admin["password"], jar_private_key[0], jar_private_key[1])
        dec_student = rsa_decrypt_pkcs1_v15(student["password"], jar_private_key[0], jar_private_key[1])
        check("password_rsa_roundtrip_matches_credentials",
              dec_admin == credentials["admin"]["password"] and dec_student == credentials["student"]["password"],
              "jar privateKey decrypts both stored passwords to the credentials file values")
        check("credentials_file_has_both_plaintext_passwords",
              credentials["admin"]["username"] == "admin" and credentials["student"]["username"] == "student",
              f"credentials file: {creds_path}")

        check("t_text_content_total",
              table_counts.get("t_text_content") == 2517,
              f"text_content={table_counts.get('t_text_content')} (2396 questions + 121 paper frames)")
    finally:
        conn.close()

    # Grep checks over the dump file text itself.
    raw = Path(seed_path).read_bytes()
    text = raw.decode("utf-8", errors="replace")
    admin_pw = credentials["admin"]["password"]
    student_pw = credentials["student"]["password"]
    forbidden_patterns = [
        ("D:\\05", re.compile(r"D:\\05", re.IGNORECASE)),
        ("D:/05", re.compile(r"D:/05", re.IGNORECASE)),
        ("XiaoXin", re.compile(r"XiaoXin", re.IGNORECASE)),
        ("home-quiz", re.compile(r"home-quiz", re.IGNORECASE)),
        ("bio_trial", re.compile(r"bio_trial", re.IGNORECASE)),
        ("chem_trial", re.compile(r"chem_trial", re.IGNORECASE)),
        ("*_trial username", re.compile(r"[A-Za-z0-9_]+_trial\b", re.IGNORECASE)),
        ("raw admin password", re.compile(re.escape(admin_pw))),
        ("raw student password", re.compile(re.escape(student_pw))),
        ("old upstream default ciphertext prefix", re.compile(re.escape("D1AGFL+Gx37t0NPG4d6biYP5Z31cNbwhK5w1lUeiHB2zagqbk8ef"))),
        ("DEFINER", re.compile(r"DEFINER", re.IGNORECASE)),
    ]
    grep_results = []
    for label, pat in forbidden_patterns:
        count = len(pat.findall(text))
        grep_results.append({"label": label, "count": count})
        check(f"dump_grep_absent[{label}]", count == 0, f"matches={count}")
    enc_admin = user_map["admin"]["password"]
    enc_student = user_map["student"]["password"]
    check("dump_contains_both_rsa_ciphertexts",
          enc_admin in text and enc_student in text,
          "both stored RSA base64 ciphertexts found in dump")

    return {
        "table_counts": table_counts,
        "subjects": [list(x) for x in subj_tuples],
        "questions_by_subject": q_by_subject,
        "papers_total": len(papers),
        "papers_by_subject": by_subject_papers,
        "papers_by_prefix": by_prefix,
        "paper_items_total": total_items,
        "covered_questions": len(coverage),
        "users": [(u["id"], u["user_name"], u["role"], u["user_level"]) for u in users],
        "checks": checks,
        "grep_results": grep_results,
        "size_bytes": len(raw),
        "sha256": hashlib.sha256(raw).hexdigest(),
    }


def write_report(report_path, ctx, metrics, verify):
    def fmt_elapsed(sec):
        return f"{sec:.1f}s"

    lines = []
    lines.append("# xzs-seed 构建与往返验证报告")
    lines.append("")
    lines.append(f"- 生成时间：{metrics['generated_at']}")
    lines.append(f"- 构建脚本：`{ctx['script_path']}`")
    lines.append(f"- 素材根目录（RepoRoot）：`{ctx['repo_root']}`")
    lines.append(f"- 代码根目录：`{ctx['code_root']}`")
    lines.append(f"- MySQL：`{ctx['mysql_version']}`（`{ctx['mysql_root']}`）")
    lines.append(f"- Python：`{ctx['python_version']}`（解释器 `{ctx['python']}`）")
    lines.append(f"- 临时工作目录（已清理）：`{ctx['work_dir']}`")
    lines.append("")
    lines.append("## 产物")
    lines.append("")
    lines.append(f"- 种子 SQL：`{ctx['seed_path']}`")
    lines.append(f"  - 大小：{verify['size_bytes']} 字节（{verify['size_bytes'] / (1024 * 1024):.2f} MiB）")
    lines.append(f"  - SHA256：`{verify['sha256']}`")
    lines.append(f"- 凭据文件（不提交 git，含明文初始口令）：`{ctx['creds_path']}`")
    lines.append("  - 字段：`generated_at`、`seed_sha256`、`seed_size_bytes`、`admin{username,password}`、`student{username,password}`")
    lines.append(f"- 构建命令：`{ctx['build_command']}`")
    lines.append("")
    lines.append("## 构建流程与耗时")
    lines.append("")
    lines.append("| 阶段 | 耗时 |")
    lines.append("|---|---:|")
    for k in ("prepare_workdir", "build_instance_init", "build_instance_start", "schema_import",
              "insert_subjects", "users_update", "dump", "build_instance_stop",
              "verify_instance_init", "verify_instance_start", "verify_seed_import",
              "verify_assertions", "cleanup", "total"):
        if k in metrics["timings"]:
            lines.append(f"| {k} | {fmt_elapsed(metrics['timings'][k])} |")
    for idx, imp in enumerate(metrics["imports"], start=1):
        label = ["生物 1000", "化学选择 321", "化学双练 1055", "化学 pilot 20"][idx - 1]
        lines.append(f"| importer:{label} | {fmt_elapsed(imp['elapsed'])} |")
    lines.append("")
    lines.append("### 主要命令")
    lines.append("")
    lines.append("```text")
    lines.append(f"mysqld --initialize-insecure --basedir={ctx['mysql_root']} --datadir=<work>/build/data --console")
    lines.append(f"mysqld --basedir={ctx['mysql_root']} --datadir=<work>/build/data --bind-address=127.0.0.1 --port={ctx['build_port']} --mysqlx=0 --default-time-zone=+08:00 --character-set-server=utf8mb4 --collation-server=utf8mb4_0900_ai_ci --disable-log-bin --console")
    lines.append(f"mysql --protocol=TCP -h 127.0.0.1 -P {ctx['build_port']} -u root --default-character-set=utf8mb4 < {ctx['schema_path']}")
    lines.append(metrics["subjects_sql"])
    lines.append("")
    for imp in metrics["imports"]:
        lines.append(imp["command"])
        lines.append(f"# -> {imp['elapsed']:.1f}s")
    lines.append("")
    lines.append(metrics["dump_command"])
    lines.append("")
    lines.append(metrics["verify_import_command"])
    lines.append("```")
    lines.append("")
    lines.append("## 初始数据统计（往返导入后）")
    lines.append("")
    lines.append("### 表行数")
    lines.append("")
    lines.append("| 表 | 行数 |")
    lines.append("|---|---:|")
    for t in sorted(verify["table_counts"]):
        lines.append(f"| `{t}` | {verify['table_counts'][t]} |")
    lines.append("")
    lines.append("### 学科与题目")
    lines.append("")
    lines.append(f"- `t_subject`：{verify['subjects']}（name, level, level_name, item_order, deleted）")
    lines.append(f"- `t_question` 合计：{sum(verify['questions_by_subject'].values())}；按学科：{verify['questions_by_subject']}")
    lines.append(f"- 所有题目 `grade_level=12`（高三）")
    lines.append("")
    lines.append("### 试卷分组")
    lines.append("")
    lines.append(f"- 试卷总数：{verify['papers_total']}")
    lines.append(f"- 按学科：{verify['papers_by_subject']}")
    lines.append("")
    lines.append("| 卷名前缀 | 份数 |")
    lines.append("|---|---:|")
    for k, v in verify["papers_by_prefix"].items():
        lines.append(f"| {k} | {v} |")
    lines.append("")
    lines.append(f"- 试卷题目条目合计：{verify['paper_items_total']}；被唯一覆盖题数：{verify['covered_questions']}/2396")
    lines.append("")
    lines.append("### 用户（不显示明文口令）")
    lines.append("")
    lines.append("| id | 用户名 | role | user_level | 密码存储 |")
    lines.append("|---:|---|---:|---:|---|")
    role_map = {u[1]: u for u in verify["users"]}
    for name in ("student", "admin"):
        u = role_map[name]
        lines.append(f"| {u[0]} | `{u[1]}` | {u[2]} | {u[3]} | RSA PKCS#1 v1.5 Base64（jar 私钥可解回凭据文件明文） |")
    lines.append("")
    lines.append(f"- 用户总数仅 2 行（schema 自带 `student`/`admin`），`admin` role=3，`student` user_level=12；明文见 `{ctx['creds_path']}`（未写入本报告）。")
    lines.append("")
    lines.append("## 往返验证断言")
    lines.append("")
    lines.append("| 检查项 | 结果 | 详情 |")
    lines.append("|---|---|---|")
    for chk in verify["checks"]:
        detail = str(chk["detail"]).replace("|", "\\|").replace("\n", " ")
        lines.append(f"| {chk['name']} | {'PASS' if chk['ok'] else 'FAIL'} | {detail} |")
    lines.append("")
    lines.append("失败/未通过项：无。")
    lines.append("")
    lines.append("## dump 文本 grep 校验")
    lines.append("")
    lines.append("| 禁止/检查项 | 匹配次数 |")
    lines.append("|---|---:|")
    for gr in verify["grep_results"]:
        lines.append(f"| {gr['label']} | {gr['count']} |")
    lines.append("")
    lines.append("所有禁止项匹配次数均为 0；两个新 RSA 密文均出现在 dump 中，且不含旧默认密文。")
    lines.append("")
    lines.append("## 清理")
    lines.append("")
    lines.append(f"- 两个临时 MySQL 实例均已通过 `mysqladmin shutdown` 优雅停止；临时数据目录与工作目录 `{ctx['work_dir']}` 已删除。")
    lines.append("- 未启停主工作区服务（端口 3308/8000）；未改动主工作区运行数据、备份或素材。")
    lines.append("")
    lines.append("## 说明与偏差")
    lines.append("")
    lines.append("- 生物批次使用 `--paper-prefix \"生物 · 随机试练卷\"`（50 卷×20 题）；化学选择 321 题分 16 卷×20 题 + 1 卷×1 题；化学双练 1055 题分 52 卷×20 题 + 1 卷×15 题；pilot 20 题单独成卷（接续编号为化学随机试练卷 71）。上述分组合计 121 卷，全部 `grade_level=12`。")
    lines.append("- pilot 20 题由 `import_chem_pilot.py` 的 `QUESTIONS` 无损转为 `scratch/chem_pilot_batches/chem_pilot_01.json`，`question_type=1`、`score=30`，`crop`（16 题）保留；使用 `scratch/chem_choice_q` 裁图。")
    lines.append("- `chem_choice_batches` 未含 `question_type`，沿用导入脚本默认单选 1，与旧库一致。")
    lines.append("- 本题库种子为全新空白题库：无历史 `李林生物真题 · 10题试练` 卷，无 `bio_trial` 账号、答题记录、事件日志等个人数据。")
    lines.append("")
    report_path.write_text("\n".join(lines), encoding="utf-8")
    return "\n".join(lines)


def main():
    t_start = time.perf_counter()
    parser = argparse.ArgumentParser(description="Build and round-trip verify xzs seed database")
    parser.add_argument("--repo-root", default=None, help="Root holding xzs-mysql/, xzs-local/, scratch/ images/batches (default: script repo root)")
    parser.add_argument("--out-dir", default=None, help="Output directory (default: <repo-root>/build-artifacts/seed)")
    parser.add_argument("--work-dir", default=DEFAULT_WORK_DIR, help=f"ASCII temp work dir (default: {DEFAULT_WORK_DIR})")
    parser.add_argument("--python", default=sys.executable, help="Python interpreter for importer subprocesses")
    parser.add_argument("--py-deps", action="append", default=[], help="Extra directory with pymysql/Pillow (repeatable; PYTHONPATH for importers)")
    parser.add_argument("--mysql-root", default=None, help="MySQL 8.4.13 extracted root (default: <repo-root>/xzs-local/mysql-8.4.13-winx64)")
    parser.add_argument("--importer-timeout", type=int, default=1200, help="Per-importer timeout seconds")
    args = parser.parse_args()
    args.py_deps = [os.path.abspath(p) for p in args.py_deps if p]

    code_root = Path(__file__).resolve().parents[1]
    repo_root = Path(args.repo_root).resolve() if args.repo_root else code_root
    out_dir = Path(args.out_dir).resolve() if args.out_dir else repo_root / "build-artifacts" / "seed"
    mysql_root = Path(args.mysql_root).resolve() if args.mysql_root else repo_root / "xzs-local" / "mysql-8.4.13-winx64"
    work_dir = Path(args.work_dir).resolve()

    schema_path = repo_root / "xzs-mysql" / "sql" / "xzs-mysql.sql"
    jar_path = repo_root / "xzs-mysql" / "release" / "java" / "xzs-3.9.0.jar"
    if not schema_path.exists():
        raise SystemExit(f"Schema not found: {schema_path}")
    if not jar_path.exists():
        raise SystemExit(f"Jar not found: {jar_path}")
    if not (mysql_root / "bin" / "mysqld.exe").exists():
        raise SystemExit(f"MySQL 8.4.13 not found under: {mysql_root}")

    load_importer_deps(args)

    script_path = code_root / "scratch" / "import_chem_batch.py"
    pilot_script_path = code_root / "scratch" / "import_chem_pilot.py"
    pilot_json = code_root / "scratch" / "chem_pilot_batches" / "chem_pilot_01.json"
    if not pilot_json.exists():
        pilot_json = repo_root / "scratch" / "chem_pilot_batches" / "chem_pilot_01.json"
    for p in (script_path, pilot_script_path, pilot_json):
        if not p.exists():
            raise SystemExit(f"Missing required file: {p}")

    bio_files = sorted((repo_root / "scratch" / "bio_1000_batches").glob("bio_*.json"))
    choice_files = sorted((repo_root / "scratch" / "chem_choice_batches").glob("batch_*.json"))
    double_files = sorted((repo_root / "scratch" / "chem_double_batches").glob("*.json"))
    expected_counts = [
        ("bio", bio_files, 35, 1000),
        ("chem_choice", choice_files, 20, 321),
        ("chem_double", double_files, 50, 1055),
        ("chem_pilot", [pilot_json], 1, 20),
    ]
    for label, files, exp_files, exp_q in expected_counts:
        if len(files) != exp_files:
            raise SystemExit(f"{label}: expected {exp_files} files, found {len(files)}")
        count, dupes = read_json_count(files)
        if count != exp_q or dupes:
            raise SystemExit(f"{label}: expected {exp_q} unique questions, found {count}, dupes={dupes[:5]}")
    print("Preflight: batch files & counts OK (1000 + 321 + 1055 + 20 = 2396)")

    # Read/validate RSA keys from the release jar and self-test encrypt/decrypt.
    public_key_b64, private_key_b64 = load_jar_keys(jar_path)
    pub_n, pub_e = parse_rsa_public_key(public_key_b64)
    priv_n, priv_d = parse_rsa_private_key(private_key_b64)
    if pub_n != priv_n:
        raise RuntimeError("Jar public/private key modulus mismatch")
    self_test = rsa_encrypt_pkcs1_v15("hq-selftest-密码", pub_n, pub_e)
    if rsa_decrypt_pkcs1_v15(self_test, priv_n, priv_d) != "hq-selftest-密码":
        raise RuntimeError("RSA self-test failed")

    out_dir.mkdir(parents=True, exist_ok=True)
    t_prepare = time.perf_counter()
    work_dir = prepare_workdir(work_dir)
    (work_dir / "logs").mkdir(parents=True, exist_ok=True)
    timings = {"prepare_workdir": time.perf_counter() - t_prepare}
    print(f"Work dir ready: {work_dir}")

    build_port = find_free_port()
    verify_port = find_free_port()
    while verify_port == build_port:
        verify_port = find_free_port()
    print(f"Temporary MySQL ports: build={build_port}, verify={verify_port}")

    build_inst = TempMySQL("build", mysql_root, work_dir, build_port)
    verify_inst = None
    seed_tmp = out_dir / "xzs-seed.sql.tmp"
    seed_path = out_dir / "xzs-seed.sql"
    creds_path = out_dir / "seed-credentials.json"
    report_path = out_dir / "seed-report.md"
    metrics = {"timings": timings, "imports": []}
    verify_result = None
    cleanup_elapsed = 0.0
    success = False
    ctx = {
        "script_path": str(Path(__file__).resolve()),
        "repo_root": str(repo_root),
        "code_root": str(code_root),
        "mysql_root": str(mysql_root),
        "mysql_version": "",
        "python": args.python,
        "python_version": sys.version.split()[0],
        "work_dir": str(work_dir),
        "seed_path": str(seed_path),
        "creds_path": str(creds_path),
        "schema_path": str(schema_path),
        "build_port": build_port,
        "build_command": format_cmd([args.python, str(Path(__file__).resolve())] + sys.argv[1:]),
    }

    try:
        ver = subprocess.run([str(build_inst.mysqld), "--version"], capture_output=True, timeout=20)
        ctx["mysql_version"] = (ver.stdout + ver.stderr).decode("utf-8", errors="replace").strip()

        t0 = time.perf_counter()
        build_inst.initialize()
        timings["build_instance_init"] = time.perf_counter() - t0

        t0 = time.perf_counter()
        build_inst.start()
        timings["build_instance_start"] = time.perf_counter() - t0

        t0 = time.perf_counter()
        schema_cmd = build_inst.run_mysql_file(schema_path)
        timings["schema_import"] = time.perf_counter() - t0
        print(f"Schema imported in {timings['schema_import']:.1f}s")

        t0 = time.perf_counter()
        metrics["subjects_sql"] = (
            "INSERT INTO t_subject (name, level, level_name, item_order, deleted) VALUES "
            "('生物', 12, '高三', 1, b'0'), ('化学', 12, '高三', 2, b'0');"
        )
        conn = db_connect(build_port, database="xzs")
        try:
            with conn.cursor() as cur:
                cur.execute("SELECT COUNT(*) AS c FROM t_subject")
                if int(cur.fetchone()["c"]) != 0:
                    raise RuntimeError("Expected fresh schema with empty t_subject")
                cur.execute(
                    "INSERT INTO t_subject (name, level, level_name, item_order, deleted) VALUES "
                    "('生物', 12, '高三', 1, b'0'), ('化学', 12, '高三', 2, b'0')"
                )
                cur.execute("SELECT id, name, level, level_name, item_order FROM t_subject ORDER BY item_order")
                subjects_inserted = cur.fetchall()
        finally:
            conn.close()
        timings["insert_subjects"] = time.perf_counter() - t0
        print(f"Subjects inserted: {subjects_inserted}")

        env = os.environ.copy()
        if args.py_deps:
            old_pp = env.get("PYTHONPATH")
            env["PYTHONPATH"] = os.pathsep.join(args.py_deps + ([old_pp] if old_pp else []))
        env.setdefault("PYTHONIOENCODING", "utf-8")
        common_opts = [
            "--base-dir", str(repo_root),
            "--host", "127.0.0.1", "--port", str(build_port),
            "--user", "root", "--password", "",
            "--no-backup", "--no-sheet", "--flush-remainder",
        ]
        import_jobs = [
            ("bio_1000", bio_files, ["--img-dir", "bio_1000_q", "--subject", "生物", "--paper-prefix", "生物 · 随机试练卷"]),
            ("chem_choice_321", choice_files, ["--img-dir", "chem_choice_q", "--subject", "化学", "--paper-prefix", "化学选择题 · 随机试练卷"]),
            ("chem_double_1055", double_files, ["--img-dir", "chem_double_pages", "--subject", "化学", "--paper-prefix", "化学双练 · 随机试练卷"]),
            ("chem_pilot_20", [pilot_json], ["--img-dir", "chem_choice_q", "--subject", "化学", "--paper-prefix", "化学选择题 · 随机试练卷"]),
        ]
        for label, files, opts in import_jobs:
            imp = run_importer(label, script_path, files, opts + common_opts, args, work_dir, env)
            metrics["imports"].append(imp)

        t0 = time.perf_counter()
        admin_pw = generate_admin_password()
        student_pw = generate_student_password()
        admin_enc = rsa_encrypt_pkcs1_v15(admin_pw, pub_n, pub_e)
        student_enc = rsa_encrypt_pkcs1_v15(student_pw, pub_n, pub_e)
        if rsa_decrypt_pkcs1_v15(admin_enc, priv_n, priv_d) != admin_pw:
            raise RuntimeError("admin password RSA verification failed")
        if rsa_decrypt_pkcs1_v15(student_enc, priv_n, priv_d) != student_pw:
            raise RuntimeError("student password RSA verification failed")
        now_str = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        conn = db_connect(build_port, database="xzs")
        try:
            with conn.cursor() as cur:
                cur.execute("SELECT id, user_name FROM t_user ORDER BY id")
                rows = cur.fetchall()
                if [(int(r["id"]), r["user_name"]) for r in rows] != [(1, "student"), (2, "admin")]:
                    raise RuntimeError(f"Unexpected t_user rows from schema: {rows}")
                cur.execute(
                    "UPDATE t_user SET password=%s, user_level=12, modify_time=%s "
                    "WHERE id=1 AND user_name='student'",
                    (student_enc, now_str),
                )
                if cur.rowcount != 1:
                    raise RuntimeError("Failed to update student")
                cur.execute(
                    "UPDATE t_user SET password=%s, role=3, modify_time=%s "
                    "WHERE id=2 AND user_name='admin'",
                    (admin_enc, now_str),
                )
                if cur.rowcount != 1:
                    raise RuntimeError("Failed to update admin")
                cur.execute(
                    "SELECT id, user_name, password, role, user_level FROM t_user ORDER BY id"
                )
                upd = cur.fetchall()
                if len(upd) != 2:
                    raise RuntimeError(f"Unexpected user count after update: {len(upd)}")
                if rsa_decrypt_pkcs1_v15(upd[0]["password"], priv_n, priv_d) != student_pw:
                    raise RuntimeError("student DB password decrypt mismatch")
                if rsa_decrypt_pkcs1_v15(upd[1]["password"], priv_n, priv_d) != admin_pw:
                    raise RuntimeError("admin DB password decrypt mismatch")
        finally:
            conn.close()
        timings["users_update"] = time.perf_counter() - t0
        print("Users updated: student user_level=12, admin role=3 (RSA PKCS#1 v1.5)")

        t0 = time.perf_counter()
        dump_cmd = build_inst.dump(seed_tmp)
        if seed_tmp.stat().st_size < 1_000_000:
            raise RuntimeError(f"Dump unexpectedly small: {seed_tmp.stat().st_size}")
        os.replace(seed_tmp, seed_path)
        timings["dump"] = time.perf_counter() - t0
        metrics["dump_command"] = format_cmd(dump_cmd)
        print(f"Dump written: {seed_path} ({seed_path.stat().st_size} bytes) in {timings['dump']:.1f}s")

        seed_sha = sha256_file(seed_path)
        seed_size = seed_path.stat().st_size
        generated_at = datetime.now().astimezone().isoformat(timespec="seconds")
        credentials = {
            "generated_at": generated_at,
            "seed_sha256": seed_sha,
            "seed_size_bytes": seed_size,
            "admin": {"username": "admin", "password": admin_pw},
            "student": {"username": "student", "password": student_pw},
        }
        creds_path.write_text(json.dumps(credentials, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

        t0 = time.perf_counter()
        build_inst.stop()
        timings["build_instance_stop"] = time.perf_counter() - t0
        print("Build instance stopped")

        verify_inst = TempMySQL("verify", mysql_root, work_dir, verify_port)
        t0 = time.perf_counter()
        verify_inst.initialize()
        timings["verify_instance_init"] = time.perf_counter() - t0
        t0 = time.perf_counter()
        verify_inst.start()
        timings["verify_instance_start"] = time.perf_counter() - t0

        t0 = time.perf_counter()
        verify_import_cmd = verify_inst.run_mysql_file(seed_path)
        timings["verify_seed_import"] = time.perf_counter() - t0
        metrics["verify_import_command"] = (
            f"mysql --protocol=TCP -h 127.0.0.1 -P {verify_port} -u root --default-character-set=utf8mb4 < {seed_path}"
        )
        print(f"Round-trip seed import OK in {timings['verify_seed_import']:.1f}s")

        t0 = time.perf_counter()
        verify_result = verify_seed_dump(verify_port, seed_path, credentials, creds_path, (priv_n, priv_d), seed_sql_batches=[])
        timings["verify_assertions"] = time.perf_counter() - t0
        if verify_result["sha256"] != seed_sha or verify_result["size_bytes"] != seed_size:
            raise RuntimeError("Seed file changed during verification")
        print(f"Verification assertions PASSED ({len(verify_result['checks'])} checks)")
        success = True
    finally:
        t_clean = time.perf_counter()
        for inst in (build_inst, verify_inst):
            if inst is not None:
                try:
                    inst.stop()
                except Exception as exc:
                    print(f"WARN stop {inst.name}: {exc}", file=sys.stderr)
                try:
                    retry_rmtree(inst.inst_dir)
                except Exception as exc:
                    print(f"WARN remove {inst.inst_dir}: {exc}", file=sys.stderr)
        if seed_tmp.exists():
            try:
                seed_tmp.unlink()
            except OSError:
                pass
        try:
            if work_dir.exists():
                retry_rmtree(work_dir)
        except Exception as exc:
            print(f"WARN remove work dir {work_dir}: {exc}", file=sys.stderr)
        cleanup_elapsed = time.perf_counter() - t_clean
        print(f"Cleanup complete in {cleanup_elapsed:.1f}s (temp instances stopped, work dir removed)")

    timings["cleanup"] = cleanup_elapsed
    timings["total"] = time.perf_counter() - t_start

    if success and verify_result is not None:
        generated_at = datetime.now().astimezone().isoformat(timespec="seconds")
        metrics["generated_at"] = generated_at
        write_report(report_path, ctx, metrics, verify_result)
        print("")
        print("=== BUILD + ROUND-TRIP VERIFY SUCCESS ===")
        print(f"seed:        {seed_path}")
        print(f"size:        {verify_result['size_bytes']} bytes ({verify_result['size_bytes'] / (1024 * 1024):.2f} MiB)")
        print(f"sha256:      {verify_result['sha256']}")
        print(f"credentials: {creds_path}")
        print(f"report:      {report_path}")
        print(f"total time:  {timings['total']:.1f}s")
    else:
        print("Build failed; see errors above.", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
