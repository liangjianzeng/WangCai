# -*- coding: utf-8 -*-
"""docs/music-gen-integration-plan.md → .html 重生成器（MD 为单真源）。

形态沿用首版：手工 hero 横幅 + 自动目录（h2/h3 两级，锚点由 markdown toc
slugify 生成）+ markdown 正文（tables/fenced_code/codehilite+pygments）+ 页脚。
CSS 与 hero 从旧 HTML 头尾切片继承（本脚本不维护样式，只重渲染内容）。

用法：tools/musicgen-server/.venv/Scripts/python.exe tools/gen_music_plan_html.py
"""
import re
from pathlib import Path

import markdown

SRC = Path(r"E:/DTXY/WangCai/docs/music-gen-integration-plan.md")
DST = Path(r"E:/DTXY/WangCai/docs/music-gen-integration-plan.html")

md_text = SRC.read_text(encoding="utf-8")
old_html = DST.read_text(encoding="utf-8")

md = markdown.Markdown(
    extensions=["tables", "fenced_code", "toc", "codehilite", "attr_list"],
    extension_configs={
        "toc": {"permalink": False},
        "codehilite": {"guess_lang": False},
    },
)
body = md.convert(md_text)

# 标题整体套 toclink 锚（首版同款形态）
def _linkify(m):
    tag, hid, inner = m.group(1), m.group(2), m.group(3)
    return f'<{tag} id="{hid}"><a class="toclink" href="#{hid}">{inner}</a></{tag}>'

body = re.sub(r"<(h[123]) id=\"([^\"]+)\">(.*?)</\1>", _linkify, body, flags=re.S)


def _toc_html(tokens):
    # 文档带 h1 大标题时 h2 全部挂在 h1 的 children 下——摊平取 h2 层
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


head = old_html[: old_html.index('<nav class="toc">')]
tail = old_html[old_html.rindex('</div>\n<footer class="doc-footer">'):]

new_html = head + _toc_html(md.toc_tokens) + '\n<div class="card">\n' + body + "\n" + tail
DST.write_text(new_html, encoding="utf-8")
print(f"OK: {DST} ({len(new_html)//1024}KB, h2×{sum(1 for t in md.toc_tokens if t['level']==2)})")
