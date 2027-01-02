#!/usr/bin/env bash
# 用编的历史把命令行 shaodai 的每个命令真跑一遍，约 10 秒。不读真实的历史、设置和剪贴板。
# 加 --show 把每个命令的输出也打出来。前面编译的是调试版：只有它认样例数据。
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product ShaodaiCLI >/dev/null
CLI="$(swift build --show-bin-path)/ShaodaiCLI"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export SHAODAI_SAMPLE="$WORK/library"
"$CLI" --make-sample
python3 -I - "$CLI" "$WORK" "${1:-}" <<'PY'
import hashlib, json, os, plistlib, subprocess, sys, time
cli, work, show = sys.argv[1], sys.argv[2], sys.argv[3] == "--show"
library = os.path.join(work, "library")
FORBIDDEN = ["sk-ant", "482913", "4111", "公司群", "看不出是密码", "workchat", "Passwords", "客户资料", "机密词"]

# 一碰网络，或者往编的历史和临时目录以外的地方写，系统当场把它杀掉。能跑完就说明没有。
box = "(version 1)(allow default)(deny network-outbound (remote ip) {k})(deny network-bind (local ip) {k})(deny file-write* {k})(allow file-write* (subpath \"/dev\") (subpath \"{w}\"))".format(k="(with send-signal SIGKILL)", w=os.path.realpath(work))
def boxed(*args): return subprocess.run(["/usr/bin/sandbox-exec", "-p", box, *args], capture_output=True, text=True, timeout=20, cwd=work)
assert boxed("/usr/bin/curl", "-s", "-m", "2", "http://127.0.0.1:9").returncode < 0, "沙盒没有拦住联网"
assert boxed("/usr/bin/touch", os.path.join(os.path.dirname(os.path.realpath(work)), "shaodai-drill-outside")).returncode < 0, "沙盒没有拦住写文件"

def digest():
    return {name: hashlib.sha256(open(os.path.join(library, name), "rb").read()).hexdigest() for name in ("clips.sqlite", "clips.sqlite-wal") if os.path.exists(os.path.join(library, name))}

def shorten(value):
    if isinstance(value, str): value = value.replace(work, "<临时目录>")
    if isinstance(value, str) and len(value) > 60: return value[:60] + f"……（共 {len(value)} 个字，这里只显示开头）"
    if isinstance(value, dict): return {k: shorten(v) for k, v in value.items()}
    if isinstance(value, list): return [shorten(v) for v in value]
    return value

def run(*args, code=0, error=None):
    done = boxed(cli, *args)
    body, other = (done.stdout, done.stderr) if code == 0 else (done.stderr, done.stdout)
    assert done.returncode == code, (args, done.returncode, done.stderr)
    assert other == "", (args, "另一头也有输出")
    data = json.loads(body)
    if error: assert data["error"]["code"] == error, (args, data)
    else: assert data["version"] == 1
    for word in FORBIDDEN: assert word not in body, (args, "输出里有不该给的", word)
    if show:
        print("$ shaodai " + " ".join(args).replace(work, "<临时目录>") + (f"    → 退出码 {code}" if code else ""))
        print(json.dumps(shorten(data), ensure_ascii=False, indent=2) + "\n")
    return data

# 历史加密存在盘上：库文件里不该找得到任何一条的原文，也找不到是从哪个应用复制的。
stored = [name for name in os.listdir(library) if name.startswith("clips.")]
assert "clips.sqlite" in stored
for name in stored:
    raw = open(os.path.join(library, name), "rb").read()
    for word in FORBIDDEN + ["评审", "会议纪要", "com.apple"]: assert word.encode() not in raw, (name, "库文件里有明文", word)

before, begun = digest(), time.time()
status = run("status", "--json")
assert (status["sharing"], status["count"], status["withheld"]) == (True, 7, 7)
clips = run("clips", "list", "--json")["clips"]
ids = {}
for clip in clips: ids.setdefault(clip["kind"], []).append(clip["id"])
assert len(clips) == 7 and [c["usedAt"] for c in clips] == sorted((c["usedAt"] for c in clips), reverse=True)
page = run("clips", "list", "--json", "--kind", "text", "--limit", "2")
rest = run("clips", "list", "--json", "--kind", "text", "--limit", "2", "--cursor", page["nextCursor"])
assert [c["id"] for c in page["clips"] + rest["clips"]] == ids["text"] and "nextCursor" not in rest
assert [c["id"] for c in run("clips", "list", "--json", "--query", "评审")["clips"]] == [ids["text"][1]]
assert run("clips", "list", "--json", "--query", "公司")["clips"] == []
long = run("clips", "show", str(ids["text"][0]), "--json")["clip"]
assert long["truncated"] and len(long["text"]) == 200000 and long["characters"] == 234000
assert run("clips", "show", str(ids["file"][0]), "--json")["clip"]["files"] == ["会议纪要-12月.pdf", "首页草图.png"]
whole = run("clips", "image", str(ids["image"][0]), "--out", os.path.join(work, "原图.png"))
small = run("clips", "image", str(ids["image"][1]), "--out", os.path.join(work, "缩影.jpg"))
assert not whole["reduced"] and whole["width"] == 800 and small["reduced"] and small["width"] == 1280
assert open(whole["file"], "rb").read(4) == b"\x89PNG" and open(small["file"], "rb").read(2) == b"\xff\xd8"

run("clips", "image", str(ids["image"][0]), "--out", os.path.join(work, "原图.png"), code=7, error="exists")
hidden = [i for i in range(1, 15) if i not in [c["id"] for c in clips]]
assert len(hidden) == 7
for index, item in enumerate(hidden):
    if index: show = False
    run("clips", "show", str(item), "--json", code=5, error="not-allowed")
    run("clips", "image", str(item), "--out", os.path.join(work, "x.png"), code=5, error="not-allowed")
show = sys.argv[3] == "--show"
run("clips", "show", "9999", "--json", code=4, error="not-found")
run("clips", "list", "--json", "--query", "机密词", "--kind", "机密词", code=2, error="bad-args")

settings = os.path.join(library, "settings.plist")
values = plistlib.load(open(settings, "rb")); values["sharesHistory"] = False
plistlib.dump(values, open(settings, "wb"))
off = run("status", "--json")
assert not off["sharing"] and "count" not in off
run("clips", "list", "--json", code=3, error="off")
run("clips", "show", str(ids["text"][0]), "--json", code=3, error="off")
run("clips", "image", str(ids["image"][0]), "--out", os.path.join(work, "y.png"), code=3, error="off")
assert not os.path.exists(os.path.join(work, "x.png")) and not os.path.exists(os.path.join(work, "y.png"))

# 开关被别的程序改成开着，但没有给命令的那份密钥：一条都读不出来。
values["sharesHistory"] = True
plistlib.dump(values, open(settings, "wb"))
key = os.path.join(library, "sample.key")
os.rename(key, os.path.join(work, "sample.key"))
run("status", "--json", code=8, error="unavailable")
run("clips", "list", "--json", code=8, error="unavailable")
run("clips", "show", str(ids["text"][0]), "--json", code=8, error="unavailable")
run("clips", "image", str(ids["image"][0]), "--out", os.path.join(work, "z.png"), code=8, error="unavailable")
assert not os.path.exists(os.path.join(work, "z.png")) and not os.path.exists(key), "没有密钥时不该自己建一把"
os.rename(os.path.join(work, "sample.key"), key)
assert len(run("clips", "list", "--json")["clips"]) == 7

assert digest() == before, "历史库被改了"
print(f"命令行演练通过：{len(hidden)} 条不该给的都没给出去，库文件里没有明文，没有密钥时读不出来，历史库一个字节没变，没有联网，也没有往别处写，{time.time() - begun:.1f} 秒")
PY
