# 写一个「捎带」扩展

扩展是一个 JSON 文件，里面是一组动作。它不带代码，也不会自己运行：只有用户点了其中的动作，选中的内容才会送到你写的地方。

安装：设置 → 动作库 → 安装扩展…。安装前，「捎带」会把每个动作会把内容送到哪里列给用户看。

## 例子

```json
{
  "format": 1,
  "id": "com.example.lookup",
  "name": "常用查询",
  "version": "1.0.0",
  "author": "你的名字",
  "homepage": "https://example.com",
  "summary": "查词和润色。",
  "actions": [
    { "id": "bing", "title": "必应", "symbol": "magnifyingglass", "kind": "url", "template": "https://cn.bing.com/search?q={text}" },
    { "id": "polish", "title": "润色", "symbol": "wand.and.stars", "kind": "ai", "template": "润色这段文字，保持原意。只输出结果。" }
  ]
}
```

更多例子见 [extensions/](../extensions)。

## 字段

| 字段 | 要求 |
|---|---|
| `format` | 固定为 `1` |
| `id` | 反写域名，只用小写字母、数字、点和横线。同一个 `id` 再装一次就是更新 |
| `name`、`author` | 必填，最多 40 个字 |
| `version` | 必填 |
| `homepage` | 可不填；要用 `https` |
| `summary` | 可不填，一句话说明 |
| `actions` | 1 到 30 个动作 |

每个动作：

| 字段 | 要求 |
|---|---|
| `id` | 扩展内不重复，小写字母、数字和横线，最多 40 个字符。发布后不要改，用户的九宫格靠它记位置 |
| `title` | 最多 20 个字。九宫格一格大约放得下 7 个汉字 |
| `symbol` | [SF Symbols](https://developer.apple.com/sf-symbols/) 里的图标名 |
| `kind` | 见下表 |
| `template` | 最多 4000 个字，含义随 `kind` 变 |

| `kind` | `template` 写什么 | 做什么 |
|---|---|---|
| `url` | 网址，用 `{text}` 表示内容 | 打开网页，或打开应用自己的链接（如 `codex://new?prompt={text}`）。网页必须是 `https` |
| `ai` | 提示词 | 连同内容发给用户自己设置的 AI 服务，结果显示在卡片里 |
| `shortcut` | 快捷指令的名字 | 把内容作为输入交给它 |
| `app` | 应用的 Bundle ID | 复制内容，再打开这个应用，由用户自己粘贴 |

内容放进网址后太长时，「捎带」会改成复制内容并打开页面，请用户自己粘贴。

## 让你的应用能接收内容

给应用注册一个链接，例如 `yourapp://new?text={text}`，再写一个 `url` 动作指向它。没装这个应用的人，会看到这一格变灰。

请把收到的内容当作用户的草稿：先显示出来，由用户决定要不要保存或发送。

## 检查

把文件放进 `extensions/`，运行 `scripts/check.sh`，测试会按安装时的规则检查每一个文件。
