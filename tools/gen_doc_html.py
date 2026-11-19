# -*- coding: utf-8 -*-
"""docs/ 方案 md → html 通用重生成器（MD 为单真源）。

两种模式：
  合成模式（新文档，dst 不存在或 --force）：head/CSS 从 --donor 页（默认
    music-gen-integration-plan.html）切片继承，hero/页脚按 --title/--sub/--badges 合成。
  切片模式（存量文档重生成）：dst 已存在时，hero/页脚原样保留，只重渲染目录+正文
    （同 gen_music_plan_html.py 首版行为）。

用法（musicgen venv python，需 markdown+pygments）：
  python gen_doc_html.py --src docs/creation-workshop-plan.md \
      --dst docs/creation-workshop-plan.html \
      --title "汪柴创作工坊整合方案 🎨" --sub "三模态一壳三页签…" \
      --badges "v1.0 · 2026-11-16 草案|评审：产品+客户端+服务端|姊妹：creation-workshop"
"""
import argparse
import re
from pathlib import Path

import markdown

ROOT = Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
DEFAULT_DONOR = DOCS / "music-gen-integration-plan.html"


def render_body(md_text):
    md = markdown.Markdown(
        extensions=["tables", "fenced_code", "toc", "codehilite", "attr_list"],
        extension_configs={"toc": {"permalink": False}, "codehilite": {"guess_lang": False}},
    )
    body = md.convert(md_text)

    def linkify(m):
        tag, hid, inner = m.group(1), m.group(2), m.group(3)
        return f'<{tag} id="{hid}"><a class="toclink" href="#{hid}">{inner}</a></{tag}>'

    body = re.sub(r'<(h[123]) id="([^"]+)">(.*?)</\1>', linkify, body, flags=re.S)
    return body, md.toc_tokens


def toc_html(tokens):
    top = [t for t in tokens if t["level"] == 2]
    if not top and tokens and tokens[0]["level"] == 1:
        top = tokens[0]["children"]
    parts = ['<nav class="toc"><div class="toc-title">目录</div><ul class="toc-top">']
    for t in top:
        parts.append(f'<li><a href="#{t["id"]}">{t["name"]}</a>')
        kids = [c for c in t["children"] if c["level"] == 3]
        if kids:
            parts.append("<ul>")
            for c in kids:
                parts.append(f'<li><a href="#{c["id"]}">{c["name"]}</a></li>')
            parts.append("</ul>")
        parts.append("</li>")
    parts.append("</ul></nav>")
    return "".join(parts)


def hero_html(title, sub, badges):
    badges_html = "".join(
        f'<span class="badge{" hl" if i == 0 else ""}">{b}</span>' for i, b in enumerate(badges)
    )
    return (
        '<header class="hero"><div class="wrap">\n'
        f"  <h1>{title}</h1>\n"
        f'  <div class="sub">{sub}</div>\n'
        f'  <div class="badges">{badges_html}</div>\n'
        "</div></header>\n"
    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", required=True, type=Path)
    ap.add_argument("--dst", required=True, type=Path)
    ap.add_argument("--title", default="")
    ap.add_argument("--sub", default="")
    ap.add_argument("--badges", default="")
    ap.add_argument("--donor", type=Path, default=DEFAULT_DONOR)
    ap.add_argument("--force", action="store_true", help="dst 已存在也走合成模式")
    a = ap.parse_args()

    md_text = a.src.read_text(encoding="utf-8")
    body, tokens = render_body(md_text)
    toc = toc_html(tokens)

    if a.dst.exists() and not a.force:
        old = a.dst.read_text(encoding="utf-8")
        head = old[: old.index('<nav class="toc">')]
        tail = old[old.rindex('</div>\n<footer class="doc-footer">'):]
    else:
        donor = a.donor.read_text(encoding="utf-8")
        css_head = donor[: donor.index("<body>") + len("<body>")]  # 含 <style>+pygments 主题+<body>，样式单源
        stem = a.dst.stem
        badges = [b for b in a.badges.split("|") if b] or ["v1.0 草案"]
        head = (
            css_head
            + "\n"
            + hero_html(a.title or a.dst.stem, a.sub, badges)
            + '<div class="wrap">\n'
        )
        tail = (
            "</div>\n"
            f'<footer class="doc-footer">汪柴 · docs/{stem} · '
            "由同仓 markdown 源生成（内容以 .md 为单真源）</footer>\n"
            "</div>\n</body>\n</html>"
        )
        # donor 页脚文案里的旧文件名不继承（tail 已重建）；hero 下 wrap 已开
    new_html = head + toc + '\n<div class="card">\n' + body + "\n" + tail
    a.dst.write_text(new_html, encoding="utf-8")
    n_h2 = sum(1 for t in tokens if t["level"] == 2) or (
        len(tokens[0]["children"]) if tokens and tokens[0]["level"] == 1 else 0
    )
    print(f"OK: {a.dst} ({len(new_html)//1024}KB, h2×{n_h2})")


if __name__ == "__main__":
    main()
