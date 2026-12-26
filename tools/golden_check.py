"""Golden checker: mechanical judgment over ref-run response files (S9/S16.3-3).

Usage: python tools/golden_check.py <golden_dir_with_manifest.csv> <resp_dir> [rep]

Checks from manifest.csv `check` column: exact -> expected substring must appear;
json -> last ```json block parses and has required keys; code -> signature substring
and py_compile on extracted block; human -> left for the human_ok column (reported).
Exit 0 only if all mechanical checks pass; rows always printed.
"""
import sys, os, csv, json, re, subprocess, tempfile

def find_resp(resp_dir, gid, rep):
    cands = [f for f in os.listdir(resp_dir) if f.startswith(f"r{rep}_") and gid in f and f.endswith(".txt")]
    return os.path.join(resp_dir, sorted(cands)[0]) if cands else None

def extract_code(text):
    m = re.findall(r"```(?:python)?\s*\n(.*?)```", text, re.S)
    return m[-1] if m else None

def main():
    gdir, rdir = sys.argv[1], sys.argv[2]
    rep = sys.argv[3] if len(sys.argv) > 3 else "1"
    fails = 0
    with open(os.path.join(gdir, "manifest.csv"), encoding="utf-8-sig") as f:
        lines = [l.rstrip("\r\n") for l in f if l.strip()]
    lines[0] = lines[0].split("#")[0].rstrip(", ")
    rows = []
    for line in lines[1:]:
        parts = line.split(",")
        rows.append({"id": parts[0], "check": parts[1], "ctx_min": parts[2],
                     "file": parts[3], "expectation": ",".join(parts[4:])})
    for r in rows:
        gid, check = r["id"], r["check"]
        path = find_resp(rdir, gid, rep)
        if not path:
            print(f"[FAIL] {gid}: no response file"); fails += 1; continue
        text = open(path, encoding="utf-8-sig").read()
        if check == "human":
            print(f"[HUMAN] {gid}: awaiting human_ok"); continue
        if check == "exact":
            want = (r.get("expectation") or "").strip()
            ok = want in text
            print(f"[{'ok' if ok else 'FAIL'}] {gid}: exact '{want[:30]}' in resp")
            fails += 0 if ok else 1
        elif check == "json":
            m = re.findall(r"```json\s*\n(.*?)```", text, re.S)
            exp = r.get("expectation") or ""
            keys = [k.strip() for k in exp.split("keys:")[-1].split(",") if k.strip()]
            try:
                obj = json.loads(m[-1]) if m else None
                ok = isinstance(obj, dict) and all(k in obj for k in keys)
            except Exception:
                ok = False
            print(f"[{'ok' if ok else 'FAIL'}] {gid}: json keys {keys} parsed={bool(m)}")
            fails += 0 if ok else 1
        elif check == "code":
            sig = (r.get("expectation") or "def ").strip()
            code = extract_code(text)
            ok = code is not None and sig in code
            if ok:
                with tempfile.NamedTemporaryFile("w", suffix=".py", delete=False, encoding="utf-8") as tf:
                    tf.write(code); tmp = tf.name
                cp = subprocess.run([sys.executable, "-m", "py_compile", tmp], capture_output=True)
                os.unlink(tmp)
                ok = cp.returncode == 0
            print(f"[{'ok' if ok else 'FAIL'}] {gid}: code sig '{sig.strip()[:30]}' py_compile")
            fails += 0 if ok else 1
        else:
            print(f"[FAIL] {gid}: unknown check '{check}'"); fails += 1
    print("golden_check:", "PASS" if fails == 0 else f"FAIL({fails}) (human cols excluded)")
    sys.exit(0 if fails == 0 else 1)

if __name__ == "__main__":
    main()
