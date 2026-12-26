"""List files (path, size, sha256) of a ModelScope model repo, recursively.

Usage: python tools/ms_list.py <org/model> [revision]
Read-only; uses the modelscope public API.
"""
import sys, json, urllib.request

def main():
    model = sys.argv[1]
    rev = sys.argv[2] if len(sys.argv) > 2 else "master"
    url = (f"https://modelscope.cn/api/v1/models/{model}/repo/files"
           f"?Revision={rev}&Recursive=true")
    req = urllib.request.Request(url, headers={"User-Agent": "curl/8"})
    with urllib.request.urlopen(req, timeout=60) as r:
        d = json.loads(r.read().decode("utf-8-sig"))
    files = d["Data"]["Files"]
    total = 0
    for f in files:
        if f["Type"] != "blob":
            continue
        total += f["Size"]
        print(f"{f['Path']}\t{f['Size']}\t{f['Sha256']}")
    print(f"# total_bytes={total}")

if __name__ == "__main__":
    main()
