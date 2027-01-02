# 捎带工程档案

## 工程与入口

- 仓库：`github.com/owenshen0907/shaodai`（2026-12-25 从 `shunshou` 改名，旧地址会自动转过来），主线 `main`
- 接手文档：`AGENTS.md`；没有服务端，因此没有 API 契约；下载页的部署和回退见 `site/README.md`

## 组件与数据所有者

| 组件 | 源码 | 状态 | 版本真源 | 检查入口 | 数据与唯一写入方 |
|---|---|---|---|---|---|
| macOS 应用 | `Sources/Shaodai` | 已有 | `VERSION`；构建号是 Git 提交数加 9 | `scripts/check.sh` | 设置写 UserDefaults；动作写 `library.json`，布局写 `layout.json`（换模板前的一份在 `layout.previous.json`），快捷键写 `shortcuts.json`，免打扰名单在 UserDefaults 的 `popupRules`，扩展放 `Extensions/`。旧的 `actions.json` 只读不改 |
| 访达扩展 | `Sources/ShaodaiFinder` | 0.7.0 新增 | 同上 | `--check-finder` | 不写任何数据，只向应用传话 |
| 命令行 | `Sources/ShaodaiCLI` | 已发布（0.8.1 起） | 同上；输出格式的版本在 `ShareCommand.format` | `scripts/cli_drill.sh` | 只读 `clips.sqlite` 和设置，除了 `--out` 指定的新文件什么都不写。格式见 [../cli.md](../cli.md) |
| 本地领域层 | `Sources/ShaodaiCore` | 已有 | 同上 | 同上 | `ClipStore` 是 `clips.sqlite` 的唯一写入方 |
| 下载页 | `site/` | 已上线 `shaodai.waytoagi.si`；`shunshou.waytoagi.si` 转到它 | Git 提交 | `scripts/check_site.py` | 不收集、不写任何数据 |
| 服务端 | 无 | 无 | — | — | — |

外部服务只有用户自己填的 AI 接口，密钥在钥匙串里。扩展是 JSON 声明，格式见 [../extensions.md](../extensions.md)。

## 固定兼容身份

| 身份 | 值或真源 | 变更限制 |
|---|---|---|
| Bundle ID | `com.owen.shaodai`（`App/Info.plist`） | 改了会丢系统授权、设置和开机启动。0.7.0 及以前是 `com.owen.shunshou`，搬家见 [release.md](release.md) 的「改名」 |
| 访达扩展 | Bundle ID `com.owen.shaodai.finder`，消息端口 `com.owen.shaodai.finder.menu`（同时写在 `App/Finder.entitlements` 和 `FinderMenu.swift`） | 改了用户要重新打开扩展；端口名两处要一起改 |
| 命令行 | 应用包里的 `Contents/Helpers/shaodai`，签名标识 `com.owen.shaodai.cli`；读设置里的 `sharesHistory`、`shareBlockedApps`、`excludedApps` | 用户的链接指着这个位置，挪了会断；输出格式只加字段 |
| 签名团队 | 个人 Developer ID，由 `CODESIGN_IDENTITY` 传入 | 换团队要重新授权 |
| 钥匙串服务名 | `com.owen.shaodai.ai`，账户为服务商标识；`com.owen.shaodai.secrets`，账户为用户起的名字；`com.owen.shaodai.history`（历史的密钥）和 `com.owen.shaodai.history.share`（开着「给别的软件看」时给命令行的那一份），账户都是 `key` | 改了读不到旧密钥。历史的两个改了，用户的历史就解不开了 |
| 内置动作和模板编号 | `ActionLibrary.swift`、`Kit.swift` | 布局和快捷键靠它记，改了会失效 |
| 数据目录 | `~/Library/Application Support/Shaodai/` | 改动要迁移；库结构版本记在 `PRAGMA user_version`：1 是 0.9.0 及以前的明文库，2 是加密的。老版本不认 2，会停止读取，不会改它 |
| 历史的加密格式 | `HistoryCrypto.swift`：密文开头一个字节的版本号（现在是 1），每一项绑着「哪一条的哪一栏」 | 改格式要加新版本号并保留旧版本的解法，否则已有的历史解不开 |
| 系统权限 | 辅助功能；录屏（截图用，不给也能用系统的框选）；日历（仅添加）、提醒事项、控制备忘录，见 `App/Info.plist` 和 `App/Shaodai.entitlements` | 签名时必须带授权文件，否则系统不弹授权，直接拒绝 |
| 扩展动作编号 | `ext:<扩展 id>/<动作 id>` | 布局靠它记位置，改了格子会失效 |
| 更新源 | `App/Info.plist` 的 `ShaodaiUpdateFeed`，对应目录里的 `latest.json` 和安装包 | 发布过以后不能随便换：老版本只认自己带的那个地址 |

## 取舍

- 没有 Xcode 工程，用脚本组装 `.app`：工程小，唯一的扩展组件（访达右键菜单）也用同一个脚本组装，纯文本配置更好维护。
- 尚未验证：授权后的真实取词与粘贴、手势拦截、写入日历和备忘录、文稿和便笺服务、真实 AI 请求。清单见 [../design/interaction.md](../design/interaction.md) 的“未验证”。

## 构建与交付验证

- 本地打包：`scripts/package_app.sh`，产物 `dist/捎带.app`；设 `CODESIGN_IDENTITY` 用自己的身份签名。
- 在线升级：应用自己实现，不带第三方组件。做包、演练、发布见 [release.md](release.md)。
- 只构建本机架构；没有 CI。0.5.0、0.5.1、0.7.0 已于 2026-12-23 以「顺手」的名字公开发布，0.8.0 于 2026-12-25 以「捎带」公开，0.8.1 于 2026-12-26 公开，0.9.0 于 2027-01-02 公开，见 [release.md](release.md)。
- 公证：脚本支持 `NOTARIZE=1`，应用和安装包各提交一次。0.5.0、0.5.1、0.7.0、0.8.0、0.8.1、0.9.0 都已实际通过。
