# 命令行 shaodai

让这台电脑上别的软件只读地问剪贴板历史：今天复制过哪些文字、链接和图片。只能看，不能改、删、固定，也不会写回剪贴板。不联网，不开端口，不常驻，问完就退出。

**默认关着。** 要由你自己在「设置 → 剪贴板 → 给别的软件看」里打开，命令行里没有打开它的办法。

下面例子里的内容都是编的。

## 安装

命令装在应用包里：`捎带.app/Contents/Helpers/shaodai`。打开开关后，设置里有「拷贝链接命令」，粘到终端里运行一次，就能直接写 `shaodai`：

```bash
mkdir -p ~/.local/bin && ln -s '/Applications/捎带.app/Contents/Helpers/shaodai' ~/.local/bin/shaodai
```

「捎带」升级后链接照样有效。它不会去改你的 PATH；`~/.local/bin` 不在 PATH 里时，要自己加，或者写完整路径。

## 约定

- 成功：退出码 0，stdout 只有一个 JSON 对象，最外层有 `"version": 1`。
- 出错：退出码不是 0，stdout 是空的，stderr 是 `{"error": {"code": "…", "message": "…"}}`。请按 `code` 判断，`message` 只给人看，措辞会改。
- 以后只加字段，不改已有字段的意思；要改就把 `version` 加一。遇到不认识的字段请忽略。
- 没有值的字段不出现，不会给 `null`。
- `--json` 可以不写，输出总是 JSON。

## 怎么去重

`id` 不变：同一条今天问、明天问是同一个，删掉的编号也不会再给别的内容用。

**再复制一次同样的内容，不会多出一条，只更新 `usedAt`，编号不变。** 从历史里再粘贴一次也会更新。所以：

- 按 `id` 去重就行。
- `usedAt` 是最后一次复制或使用的时间，「今天的」指今天复制过或用过的，可能很早就在历史里了。没有记第一次复制的时间。
- 有一条在两次翻页之间又被复制，会跳到最前面，后面几页就看不到它了。要拿全，从头再问一次第一页。

历史会按你在「捎带」里设的天数清理，清理后再问就是 `not-found`。

## 命令

### `shaodai status --json`

没打开时也能跑，但只说没打开。

```json
{
  "appBuild" : "22",
  "appVersion" : "0.8.1",
  "count" : 7,
  "newest" : "2026-12-26T09:40:00.000+09:00",
  "oldest" : "2026-12-17T09:00:00.000+09:00",
  "sharing" : true,
  "version" : 1,
  "withheld" : 7
}
```

| 字段 | 意思 |
|---|---|
| `version` | 命令格式的版本 |
| `appVersion`、`appBuild` | 「捎带」的版本和构建号 |
| `sharing` | 有没有打开 |
| `count` | 能给的一共几条。没打开时没有这项，下面三项也没有 |
| `withheld` | 不给的一共几条 |
| `oldest`、`newest` | 能给的里面，最早和最晚的 `usedAt`。一条都没有时不出现 |

### `shaodai clips list --json`

一条一条列，新的在前。可以加：

| 参数 | 意思 |
|---|---|
| `--since 时间` | 从这一刻起，含这一刻 |
| `--until 时间` | 到这一刻为止，不含这一刻 |
| `--kind` | `text`、`link`、`image` 或 `file` |
| `--app 应用标识` | 如 `com.apple.Safari`，不分大小写。按最后一次从哪里复制的算 |
| `--query 词` | 不分大小写；几个词用空格隔开，要都有才算。只搜文字、链接和文件名，长文字只搜前约 20 万字 |
| `--limit 条数` | 1 到 500，不写是 100 |
| `--cursor 位置` | 原样填上一页给的 `nextCursor`，其他参数保持不变 |

时间写成 `2026-12-26`（这台电脑时区的零点）、`2026-12-26T09:30`，或带时区的 `2026-12-26T09:30:00+09:00`。今天的就是 `--since 今天的日期`。

```bash
shaodai clips list --json --since 2026-12-26 --until 2026-12-26T09:35 --limit 3
```

```json
{
  "clips" : [
    {
      "app" : { "id" : "com.apple.finder", "name" : "访达" },
      "fileCount" : 2,
      "files" : [ "会议纪要-12月.pdf", "首页草图.png" ],
      "id" : 6,
      "kind" : "file",
      "pinned" : false,
      "usedAt" : "2026-12-26T09:31:00.000+09:00"
    },
    {
      "app" : { "id" : "com.apple.Preview", "name" : "预览" },
      "bytes" : 10946,
      "height" : 600,
      "id" : 5,
      "kind" : "image",
      "original" : true,
      "pinned" : false,
      "usedAt" : "2026-12-26T09:20:00.000+09:00",
      "width" : 800
    },
    {
      "app" : { "id" : "com.apple.Safari", "name" : "Safari 浏览器" },
      "bytes" : 36,
      "characters" : 36,
      "id" : 4,
      "kind" : "link",
      "pinned" : false,
      "preview" : "https://www.swift.org/documentation/",
      "usedAt" : "2026-12-26T09:12:00.000+09:00"
    }
  ],
  "nextCursor" : "41dacbc194000000-4",
  "version" : 1,
  "withheld" : 7
}
```

| 字段 | 哪些有 | 意思 |
|---|---|---|
| `id` | 都有 | 编号，不会变 |
| `kind` | 都有 | 种类 |
| `usedAt` | 都有 | 最后一次复制或使用的时间，带时区 |
| `app.id`、`app.name` | 都有 | 最后一次从哪个应用复制的。名字跟着系统语言走；应用已经删掉时，名字就是标识 |
| `pinned` | 都有 | 是不是固定的 |
| `bytes` | 文字、链接、图片 | 历史里现在占多少字节，带格式的文字连格式一起算 |
| `preview` | 文字、链接 | 前 200 个字 |
| `characters` | 文字、链接 | 一共多少字。按 Unicode 码位数，和 Python 的 `len` 一样 |
| `width`、`height` | 图片 | 原图的宽高 |
| `original` | 图片 | 原图还在不在。`false` 是只剩缩小图 |
| `files`、`fileCount` | 文件 | 文件名（最多 20 个）和一共几个。不给路径 |

- **还有没给完的，就有 `nextCursor`**；没有这一项就是给完了。
- `withheld` 是整个历史里不给的条数，**不随筛选和翻页变**。不然换着词、应用和时间去试，就能猜出不给的是什么。
- 图片只给宽高和时间，没有缩略图。要看得一张一张用 `image` 导出。
- 文件只记了名字和位置，没有内容，所以不给字节数，也不说原件还在不在：去看一眼可能让系统弹窗问权限。

### `shaodai clips show <id> --json`

一条的全文。字段和 `list` 的一样，只是把 `preview` 换成 `text`，并多一个 `truncated`；文件会给出全部名字。

```json
{
  "clip" : {
    "app" : { "id" : "com.apple.Notes", "name" : "备忘录" },
    "bytes" : 57,
    "characters" : 19,
    "id" : 3,
    "kind" : "text",
    "pinned" : false,
    "text" : "评审结论：先做本机版，跨设备放到下一期",
    "truncated" : false,
    "usedAt" : "2026-12-26T09:00:00.000+09:00"
  },
  "version" : 1
}
```

超过 20 万字就截断，`truncated` 是 `true`，`characters` 仍是原来的总字数。

### `shaodai clips image <id> --out <文件>`

把一张图存成文件，格式看文件名：`.png` 或 `.jpg`。目标文件已经在了就报错，不覆盖。存成 JPG 时，透明的地方铺白。存出来的文件只有你自己的账号能读。

```bash
shaodai clips image 2 --out 草图.jpg
```

```json
{
  "bytes" : 373783,
  "file" : "/Users/sample/草图.jpg",
  "format" : "jpg",
  "height" : 853,
  "id" : 2,
  "reduced" : true,
  "version" : 1,
  "width" : 1280
}
```

`reduced` 是 `true`，说明原图已经清掉，存的是缩小图。`width`、`height` 是存出来这张的实际大小。

存到「桌面」「文稿」「下载」时，系统可能会问要不要允许**调用它的那个软件**访问。存到自己的文件夹就不会问。

## 错误码

| `code` | 退出码 | 什么时候 |
|---|---|---|
| `bad-args` | 2 | 参数写错，或者对着不是图片的一条用 `image` |
| `off` | 3 | 用户没有打开 |
| `not-found` | 4 | 没有这一条，可能已经删掉或清理了 |
| `not-allowed` | 5 | 有这一条，但不给。不说原因 |
| `busy` | 6 | 历史库正被占用，等了 2 秒还不行。稍后再试 |
| `exists` | 7 | 目标文件已经在了 |
| `unavailable` | 8 | 历史库读不了，通常是「捎带」太旧或太新 |
| `failed` | 9 | 其他没做成的，比如文件夹不能写 |

各举一个例子：

```text
$ shaodai clips list --kind photo
{"error": {"code": "bad-args", "message": "--kind 只能是 text、link、image 或 file"}}

$ shaodai clips list
{"error": {"code": "off", "message": "没有打开。要由用户自己在「捎带」的设置 → 剪贴板里打开「让这台电脑上别的软件读剪贴板历史」"}}

$ shaodai clips show 9999
{"error": {"code": "not-found", "message": "没有这一条，可能已经删掉或过期清理了"}}

$ shaodai clips show 8
{"error": {"code": "not-allowed", "message": "这一条不给别的软件看"}}

$ shaodai clips list
{"error": {"code": "busy", "message": "剪贴板历史正被占用，稍后再试"}}

$ shaodai clips image 5 --out 草图.png
{"error": {"code": "exists", "message": "目标文件已经在了，不会覆盖"}}

$ shaodai clips list
{"error": {"code": "unavailable", "message": "剪贴板历史读不了，先打开一次「捎带」，或把它更新到最新版"}}

$ shaodai clips image 5 --out 没有这个文件夹/草图.png
{"error": {"code": "failed", "message": "目标文件建不了，看看文件夹在不在、能不能写"}}
```

报错里不会有剪贴板内容，也不会重复你写的参数和搜的词。

## 哪些不给

每次读的时候现判断，旧记录也算。中了一条就整条不给，宁可多挡。对方只知道一共有几条没给；拿着 `id` 直接要，回 `not-allowed`。

**看从哪里来的**

- 系统标了保密或临时的：「捎带」本来就不记，历史里没有。
- 密码管理器和钥匙串：写死在程序里，关不掉。
- 你在「不给哪些应用的」里加的；还有在「设置 → 划词」里选了「全部关掉」的，那些本来就不记，这里管的是选之前留下的旧记录。
- 不知道从哪个应用复制的。

同一段内容先后从几个应用复制过，只要有一个在上面，就不给。这一版以前的旧记录，只知道最后一次是从哪里复制的。

**看写了什么**

- 各家的密钥、令牌、私钥、助记词，带密码的连接地址，带登录参数的网址。
- 写着「密码是」「password:」这类的，和直接写在命令里的密码。
- 验证码：带「验证码」「code」字样的，以及单独的 4 到 8 位数字；成串的备用码。
- 银行卡号、身份证号（中国的，和日本的 My Number），按位数和校验位判断。
- 单独一串、看着像随机密码的。

会误挡一些：单独复制的年份、提交号、某些型号。

**挡不住的**

- 图片里的字。图片照样给。
- 认错来源的。来源按复制那一刻最前面的应用算：截图时拍到了后面的聊天窗口，或者复制完半秒内就切到别的应用，都会算在最前面那个头上。
- 看不出特征的密码，比如一个普通单词。
- 手机号、住址、邮箱、聊天内容：不算在上面几类里，会照样给。不想给就把那个应用加进名单。
- 恶意软件。历史存在你的账号下，没有加密；同一个账号里的恶意程序不用这个命令也能直接读，也能改掉开关。
- 给出去以后的事。对方要是交给 AI，内容会跟着发过去。

另外，`--query` 的词写在命令参数里，命令跑着的时候，这台电脑上别的程序能看到。

## 自己试

```bash
scripts/cli_drill.sh --show
```

用编的历史把每个命令真跑一遍，不读真实的历史和设置。正式包不认样例数据，只有调试版认。
