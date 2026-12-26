"""Rebuild resp txt files from raw .log/.err files, replicating ref-run.ps1 resp semantics
exactly: first line matching '^> ', take the following 401 lines, drop perf/banner lines
(r'^\\s*\\d+\\.\\d+\\.\\d+\\.\\d+\\s' or containing 'Prompt:'/'Exiting'), join, write UTF-8
with BOM and CRLF (PS 5.1 Set-Content byte profile) so the recomputed sha is comparable
across runs. Updates evidence.csv resp_sha256, keeping the old value in notes.

Usage: python tools/rebuild_resp.py <run_dir>
"""
import sys, os, re, csv, hashlib

BANNER = re.compile(r'^\s*\d+\.\d+\.\d+\.\d+\s')

def extract(log_path, err_path):
    lines = []
    for p in (log_path, err_path):
        if os.path.exists(p):
            raw = open(p, 'rb').read()
            try:
                txt = raw.decode('utf-8')
            except UnicodeDecodeError:
                txt = raw.decode('utf-8', errors='replace')
            lines += txt.splitlines()
    m = None
    for i, l in enumerate(lines):
        if l.startswith('> '):
            m = i
            break
    if m is None:
        return None
    body = lines[m + 1: m + 1 + 401]
    body = [l for l in body if not BANNER.match(l) and 'Prompt:' not in l and 'Exiting' not in l]
    return "\n".join(body)

def main():
    d = sys.argv[1]
    ev = os.path.join(d, 'evidence.csv')
    rows = []
    with open(ev, encoding='utf-8-sig', newline='') as f:
        rd = csv.DictReader(f)
        fields = rd.fieldnames
        rows = list(rd)
    changed = 0
    for r in rows:
        rf, lf = r.get('resp_file', ''), r.get('log_file', '')
        if not rf or not lf:
            continue
        resp = extract(os.path.join(d, lf), os.path.join(d, lf.replace('.log', '.err')))
        if resp is None:
            continue
        p = os.path.join(d, rf)
        # PS 5.1 Set-Content of a single string: internal newlines stay LF, trailing newline
        # is CRLF, and -Encoding UTF8 prepends a BOM. Replicate byte-for-byte.
        with open(p, 'w', encoding='utf-8-sig', newline='') as f:
            f.write(resp + '\r\n')
        sha = hashlib.sha256(open(p, 'rb').read()).hexdigest()[:16]
        old = r.get('resp_sha256', '')
        if old != sha:
            note = r.get('notes', '')
            r['notes'] = (note + ' | ' if note else '') + f"old_sha={old}; rebuilt_from_log 2026-12-26"
            r['resp_sha256'] = sha
            changed += 1
    with open(ev, 'w', encoding='utf-8-sig', newline='') as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        w.writerows(rows)
    print(f"dir={d} rows={len(rows)} sha_updated={changed}")

if __name__ == '__main__':
    main()
