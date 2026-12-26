"""Deterministic needle-test corpus generator for the reference harness (§9/§16.3-3).

Usage: python tools/gen_needle.py <out_dir> [targets...]
  targets like 4k,8k,16k,31k (token estimates); default 4k 8k 16k 31k

Deterministic: fixed seed, frozen sentence pool, fixed needle text per
position. The same invocation always yields byte-identical files, so the
files can be pinned by SHA256 in the evidence table. Token counts are
calibrated after a measured run (llama-cli logs prompt token totals);
adjust CHARS_PER_TOKEN below and regenerate if calibration says so.
"""
import sys, os, random

# 自撰句料池（不取自任何语料库），中英混合贴近 WangCai 场景
POOL = [
    "午后的阳光从百叶窗缝隙里漏进来，在地板上画出一排细亮的光条。",
    "她习惯把待办事项写在黄色便签上，再按优先级贴到显示器边框。",
    "仓库里最后一批货周四发货，物流单号会在傍晚前同步到系统。",
    "会议结论有三条：先做冒烟、再谈优化、最后才考虑重构。",
    "山路的弯道又多又急，向导提醒所有人把相机背带套在手腕上。",
    "食堂今天的新菜是柠檬酸汤鱼，排队的人比平时多了一倍。",
    "The old bookshop kept its cat asleep on a stack of atlases.",
    "He tuned the model at midnight, watching the loss curve flatten.",
    "雨后的操场有一股青草和塑胶混合的味道，跑道边积着浅浅的水洼。",
    "归档规范要求每份报告都附上数据采集时间、设备型号与版本号。",
    "她的键盘声在安静的办公室里像一场小型的、规律的雨。",
    "检修单上写着：三号机组待备件，预计影响两个班次。",
    "They agreed to meet at the fountain, but the map showed two fountains.",
    "博物馆的讲解员把同一件青铜器讲出了三种完全不同的历史。",
    "他把参数表打印出来贴在墙上，改动一格就用红笔圈一格。",
    "Night shift meant the coffee machine was always the busiest station.",
    "湖心的小岛只在枯水期露出路面，本地人叫它月亮岛。",
    "系统升级公告说维护窗口定在凌晨两点到四点，服务暂停。",
    "She measured twice, cut once, and still blamed the saw afterwards.",
    "旧照片背面有一行钢笔字：一九九八年夏，于海边照相馆。",
]
NEEDLES = {
    "early":  "青鸟-7731：紫藤花架下的第三块青砖下面，压着一枚刻着鲸鱼图案的铜制钥匙。",
    "middle": "青鸟-7731：紫藤花架下的第三块青砖下面，压着一枚刻着鲸鱼图案的铜制钥匙。",
    "late":   "青鸟-7731：紫藤花架下的第三块青砖下面，压着一枚刻着鲸鱼图案的铜制钥匙。",
}
QUERY = "请原样复述文档中“青鸟-7731”条目的完整内容，一字不差。"
CHARS_PER_TOKEN = 2.05  # 2026-12-26 实测校准：1.8 时 31K 档实测 26686 tok（llama-tokenize）

def filler(rng, n_chars):
    out = []
    total = 0
    while total < n_chars:
        s = rng.choice(POOL)
        out.append(s)
        total += len(s) + 1
    return "\n".join(out)

def build(kind, tokens):
    rng = random.Random(20261226)  # 冻结
    body = filler(rng, int(tokens * CHARS_PER_TOKEN))
    needle = NEEDLES[kind]
    lines = body.split("\n")
    pos = {"early": max(1, len(lines)//8),
           "middle": len(lines)//2,
           "late": max(1, len(lines) - len(lines)//8)}[kind]
    lines.insert(pos, needle)
    text = "\n".join(lines)
    header = (f"<!-- needle-file kind={kind} target_tokens={tokens} "
              f"seed=20261226 chars_per_token={CHARS_PER_TOKEN} -->\n")
    return header + text + "\n\n---\n\n" + QUERY + "\n"

def main():
    out_dir = sys.argv[1]
    targets = sys.argv[2:] or ["4k", "8k", "16k", "31k"]
    os.makedirs(out_dir, exist_ok=True)
    kinds = ["early", "middle", "late"]
    import hashlib, csv
    rows = []
    for t in targets:
        tokens = int(t.rstrip("kK")) * 1024
        for kind in kinds:  # 全矩阵：每档长度 x 三种位置
            path = os.path.join(out_dir, f"needle_{t}_{kind}.md")
            data = build(kind, tokens)
            with open(path, "w", encoding="utf-8", newline="\n") as f:
                f.write(data)
            rows.append({"file": os.path.basename(path), "target_tokens": tokens,
                         "sha256": hashlib.sha256(data.encode("utf-8")).hexdigest()})
            print(path)
    with open(os.path.join(out_dir, "manifest.csv"), "w", encoding="utf-8", newline="\n") as f:
        w = csv.DictWriter(f, fieldnames=["file", "target_tokens", "sha256"])
        w.writeheader()
        w.writerows(rows)

if __name__ == "__main__":
    main()
