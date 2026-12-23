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
    if not (root / path).is_file():
        problems.append(f"找不到 {path}")

for anchor in re.findall(r'href="#([^"]+)"', html):
    if f'id="{anchor}"' not in html:
        problems.append(f"页内链接 #{anchor} 没有落点")

versions = set(re.findall(r"\b\d+\.\d+\.\d+\b", re.sub(r"<svg.*?</svg>", "", html, flags=re.S)))
if len(versions) != 1:
    problems.append(f"页面上出现了几个版本：{sorted(versions)}")

pending = html.count("data-pending")
links = re.findall(r'<a class="download" href="([^"]+)"', html)
if pending and links or pending + len(links) != 2:
    problems.append("首屏和安装两处下载按钮状态不一致")
for link in links:
    if not re.fullmatch(r"https://[^\"]+/Shunshou-(\d+\.\d+\.\d+)-\d+\.dmg", link) or not versions & set(re.findall(r"\d+\.\d+\.\d+", link)):
        problems.append(f"下载链接要指向这个版本固定的安装包：{link}")
if links and (len(set(links)) != 1 or not re.search(r"\b[0-9a-f]{64}\b", html)):
    problems.append("开放下载时，两处链接要相同，并写出安装包的 SHA-256")

print("\n".join(problems) or "下载页检查通过")
sys.exit(bool(problems))
