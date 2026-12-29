#!/usr/bin/env python3
"""检查下载页：间距都在刻度上、引用的文件都在、下载按钮和它描述的版本对得上。"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent / "site/public"
html = (root / "index.html").read_text(encoding="utf-8")
css = re.sub(r"/\*.*?\*/", "", (root / "site.css").read_text(encoding="utf-8"), flags=re.S)
problems = []

for name, value in re.findall(r"(?<![\w-])((?:margin|padding|scroll-margin)[\w-]*|(?:row-|column-)?gap)\s*:\s*([^;}]+)", css):
    loose = re.findall(r"(?<![\w.-])-?\d*\.?\d+(?:px|em|rem|vw|vh|%)", value)
    if loose:
        problems.append(f"{name}: {value.strip()} 没有用间距刻度")

for path in re.findall(r'(?:src|href)="(?!https?:|#|\./")([^"]+)"', html):
    if path != "/download" and not (root / path).is_file():
        problems.append(f"找不到 {path}")

for anchor in re.findall(r'href="#([^"]+)"', html):
    if f'id="{anchor}"' not in html:
        problems.append(f"页内链接 #{anchor} 没有落点")

# 版本数据随公开清单更新，模板不得固化包地址、摘要或版本。
plain = re.sub(r"<svg.*?</svg>", "", html, flags=re.S)
if re.search(r"\b\d+\.\d+\.\d+\b|[a-f0-9]{64}|\.dmg", plain):
    problems.append("模板仍包含固定发布数据")
if html.count('href="/download"') != 2 or not all('data-' + key in html for key in ('version', 'size', 'sha256', 'system')):
    problems.append("需要两个最新版下载入口以及动态版本、大小、系统和校验值")

print("\n".join(problems) or "下载页检查通过")
sys.exit(bool(problems))
