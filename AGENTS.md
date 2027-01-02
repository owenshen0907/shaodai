# 捎带（shaodai）接手说明

纯 SwiftPM 工程，没有 Xcode 工程文件和第三方依赖。边界、身份和交付方式见 [docs/development/project-profile.md](docs/development/project-profile.md)。

## 目录

- `Sources/ShaodaiCore/`：不依赖界面的逻辑——动作库与岗位模板、九宫格布局、手势判断、快捷键表、文字处理、扩展解析、弹窗定位、剪贴板解析与存储、更新说明的解析与判断、快捷键建议、今日小结、免打扰名单、AI 请求。改这里要带单元测试。
- 历史加密：`ShaodaiCore/HistoryCrypto.swift` 管密钥、加解密和钥匙串，`HistorySealing.swift` 把旧版的明文库换成加密的，`ClipStore` 落盘前加密、读出来解密。应用这边的密钥从哪来、给不给命令行一份，在 `HistoryAccess.swift`。设计和取舍见 [docs/design/interaction.md](docs/design/interaction.md) 的「历史加密」。
- `Sources/Shaodai/`：应用本身，默认在主线程；辅助功能调用都放在 `AXReader`（actor）里。
- 设置：每页一个 `…Page`，由 `SettingsView.swift` 的侧栏切换；页面用 `SettingsKit.swift` 的 `Page`、`Block`、`Row` 拼，不要另写样式。
- 截图：`Capture*.swift`。选区、标注和工具条位置的判断在 `ShaodaiCore/Capture.swift`，`CaptureView` 只管收事件和画。屏幕上看到的和存下来的都走 `CaptureRenderer`。
- 系统动作：清单在 `ShaodaiCore/SystemAction.swift`，做法在 `SystemControl.swift`。
- 访达右键菜单：摆什么由 `ShaodaiCore/FinderMenu.swift` 决定，`FinderMenuHost` 执行；`Sources/ShaodaiFinder/` 是沙盒里的扩展，只传话，不要往里加逻辑。空白文档的底子由 `scripts/make_templates.py` 生成。
- 命令行 `shaodai`：给别的软件只读地问历史，格式见 [docs/cli.md](docs/cli.md)。`ShaodaiCore/ShareCommand.swift` 管参数和输出，`ShareReader` 读库，`ShareGuard` 和 `SensitiveText` 判断哪些不给；`Sources/ShaodaiCLI/` 只是入口，不要放逻辑，也不要引用应用的代码。
- `App/Art/`：空状态的小插画，每张拆成墨色和球两个蒙版，颜色由 `Look.swift` 的 `Artwork` 上。
- `site/`：下载页，纯静态，说明和间距规则见 [site/README.md](site/README.md)。
- `Tests/`：剪贴板测试用独立命名的剪贴板，不碰系统剪贴板；AI 测试用假网络层；历史库放临时目录，密钥用临时的（`ClipStore(directory:)` 或 `.fixed`、`.file`），不碰真实的历史和钥匙串条目。

## 动作怎么走

所有动作只有一个出口 `ActionRunner`，工具条、九宫格、历史面板都调它。布局由 `GridLayout` 查找，手势由 `GestureEngine`（纯状态机）判断，`InputTap` 只负责收发系统事件。快捷键由 `HotKeyCenter` 注册；清理别家的键、抢被独占的键、录制都在 `InputTap`。设计和取舍见 [docs/design/interaction.md](docs/design/interaction.md)。

## 取词顺序

1. 焦点控件的选中文字 → 2. 网页的 Text Marker → 3. 按菜单里的「拷贝」 → 4. 仅 Chromium / Electron 且找不到菜单时模拟 ⌘C。

第 3、4 步会借用剪贴板，必须经过 `ClipboardBorrower`，它负责全部类型的备份、归还和不进历史。密码框、`noCopyFallback` 里的应用不走第 3、4 步。

## 容易踩的坑

- 全局监听会收到我们自己模拟的按键，要用 `Keyboard.isOurs` 排除。
- 松开鼠标时要确认指针下是当前应用的窗口，否则截图框选会被当成划词。
- 借用剪贴板期间用户自己按了 ⌘C，就不能再归还旧内容。
- 能不能操作某个应用用 `Access.allows`。macOS 27.3 起 `AXIsProcessTrusted()` 只说明至少允许了一个应用。
- 全局快捷键只用独占方式注册。失败后不能退回普通方式：看似成功，按了没反应。
- 九宫格按住左 ⌥ 收字母，会和用户设的 ⌥＋字母撞上。自己注册的快捷键必须传给 `InputTap` 的 `owned`，由它让路。
- 屏幕角上的锁屏、睡眠要停久一点再执行（`EdgeDetector.slow`），解锁和唤醒后要调 `settle()`，否则会反复锁屏。
- 连点两下（`Trigger.tap`）会拦下点击，没放动作的位置必须是空的，不能落回九宫格那一层。
- 访达扩展的消息端口谁都能发：只接受菜单里真摆出来的编号（`FinderMenu.allows`），不要加能执行命令或打开任意网址的项。
- 日历只有“仅添加”权限，写进去就删不掉。撤销只能做在写入之前。
- 系统识别日期时会丢掉「明年」、把「下下周三」认成下周三。不问就写进日历之前，要先过 `EventDraft.isClear`。
- 自己模拟功能键、方向键要用 `KeyCombo.flags`，少了 Fn 标记系统不认。
- 面板的颜色、按钮、筛选、空状态统一用 `Look.swift`，不要各写一份；拟物的板、纸、键、槽、开关用 `Desk.swift`：内容在纸上，操作在板上，一块板只有一个橙色的键，不常用的收进「更多…」。
- 打开普通窗口用 `Front.show`。只调 `NSApp.activate()` 时系统可能不理，窗口会开在别的应用后面。
- 工程里的 `GridLayout` 和 SwiftUI 的同名，界面文件里要写 `ShaodaiCore.GridLayout`。
- 岗位模板只引用动作编号。改动作编号会让用户的布局、快捷键失效。
- `InputTap` 的回调跑在独立线程，会拖慢整个系统的输入，里面不能做耗时的事。
- 缩小图片用 `ImageCodec.downscaled`。系统的缩略图接口和画布缩放都会在进程里缓存最近 32 张，不会释放。
- 截图遮罩的视图拿着整屏的大图，闭包里不要直接抓它，否则放不掉。
- 系统翻译的会话不能跨线程传，只能在 `translationTask` 给的那段里用完（`SystemTranslation.swift`）。Translation 框架要 macOS 15，必须保持弱链接，否则 macOS 14 打不开。
- 本机翻译不了时不能自动改发给 AI，要用户点一下。
- 工具条摆什么由 `AppSettings.bar` 和 `BarPlan` 决定，不看九宫格的次序；`PopupHabits` 只能记应用和次数，不能记内容和网址。
- 遮罩盖着时手势和自己的快捷键都停用（`CaptureController.isActive`）；退出的路要一直留着：Esc、右键、换屏幕都能收起。
- 界面收起要把 `contentView` 放掉，不能只隐藏，否则几十兆内存一直占着。
- 必须用固定身份签名。临时签名每次重编都会丢掉系统授权。
- 在线升级只信开发者签名，不信更新说明。先验安装包签名再打开它，换之前再验一次；不要为了省事跳过。
- 安装包不能挂在系统临时目录里，系统会拒绝正常打开的应用去读。凡是和系统授权有关的自检，都要用 `open` 启动；从终端直接运行会借用终端的权限，测不出来。
- 0.8.0 从「顺手」改名而来。`OldApp` 必须在 `AppSettings` 创建之前跑；`Relocation` 对旧数据只读，历史库要用 SQLite 的备份接口复制，直接拷文件会丢掉还在 `-wal` 里的内容。代码里留着的 `shunshou` 都是给它用的，别改掉。
- `--update-drill` 和 `--update-drill-done` 只有更新地址在本机的演练副本才认。正式包要是也认，别的程序就能借它的授权写文件。要用 `UpdatePackage.isDrillCopy` 判断，它让系统核对运行中的程序；`Bundle.main` 和磁盘上的包都可以伪造。
- 在 `Task` 里退出要用 `Updater.quit()`，不要直接调 `NSApp.terminate`：退出前要等日历写完时会卡死，开着小窗时系统会拒绝退出。演练会装成这两种情况来升级。
- 下载安装包不要用 `URLSession.download`：断网或退出时会把没下完的文件留在系统临时目录。
- 改 Bundle ID 或签名团队后，老版本认不出新版本，在线升级会断，只能让用户手动装一次。
- 命令行只读：不建表、不改库，分小批读，不长时间占着，否则应用清理时要等 2 秒。打开前先看开关，关着时连历史库都不碰。
- 命令行的开关和名单只能由用户在设置里改，不要加参数或环境变量去绕过。样例数据（`SHAODAI_SAMPLE`）只有调试版认，设置和历史要一起换，不能只换一样。
- 不给的内容只能回一个全库总数 `withheld`，不能随筛选变，也不能说原因，否则能试出来。改输出格式只能加字段。
- 应用包里的命令放在 `Helpers`，不能放进 `MacOS`：磁盘不分大小写，`shaodai` 会盖掉 `Shaodai`。
- 任何日志、报错都不能带选中内容、剪贴板内容和密钥。
- 历史库里的标题、正文、数据、缩略图、来源应用都是密文，写进去前必须过 `HistoryKey.seal`，并且要带上「哪一条的哪一栏」（`Sealed`）。新加一栏内容不能直接存明文；要在 SQL 里比较、筛选、排序的，只能是编号、种类、时间、大小这些本来就不加密的。
- 不能在 SQL 里对正文用 `LIKE`、`=`、`substr` 取字：拿到的是密文。搜索、按内容删除、去重分别走 `Match`、解开再比、`HistoryKey.mark`。
- 密钥找不到时绝不能自动新建一把：旧历史会永远解不开。只有全新的库、或者正在把明文库换成加密的时才建。钥匙串报错（锁着、被拒绝、条目坏了）不算「没有」。
- 明文库换成加密的，只能是「在旁边建好、核对、一步换过去」。不要改成原地一条条改写：中途断了会留下半明半密的库。换之前旧库只读。
- 开发、测试、演练都不能碰真实的钥匙串条目（`com.owen.shaodai.history`、`com.owen.shaodai.history.share`）。`ClipStore(directory:)` 用的是放在数据旁边的样例密钥，只给测试和样例数据用，它拒绝打开真实的数据目录。
- 给命令行的那份密钥只在用户自己打开开关时存、关掉时删。不要在别处替用户存，也不要让命令行去读应用自己那一把。
- 系统自带的 SQLite 只读打开时建不了 `-wal`、`-shm`：应用打开库以后要保证这两个文件在，否则命令行读不了。
- 不带开关直接运行编出来的 `Shaodai`，或者打开 `dist/` 里的包，用的是这台电脑上真实的历史和钥匙串。库结构升了版本以后这是单程的：新版一打开就把历史换成新的，装着的旧版从此读不了。看界面、量内存、验命令行都有用示例数据的开关，用那些。

## 检查

- `scripts/check.sh`：编译和全部测试。
- 看界面：`"$(swift build --show-bin-path)/Shaodai" --render-previews <目录>`，用示例数据出图，不读真实历史。后面再跟一个词，只出名字以它开头的，如 `settings-`、`capture`。只有调试版能用：除了演练那两个，会往参数给的路径写文件的开关，都要用 `#if DEBUG` 挡在正式包外面。
- 量内存：同一个程序加 `--measure-memory`，用示例数据，不碰真实历史和系统剪贴板。
- 验在线升级：打包后跑 `scripts/update_drill.sh`，在本机起更新源真的升级一次，约 20 秒。改 `Updater.swift`、`UpdateFeed.swift` 或打包脚本后必跑。
- 验快捷键：同一个程序加 `--check-shortcuts`，真的发按键，要有授权。改 `HotKeyCenter`、`InputTap`、`ShortcutProbe` 后必跑。
- 验截图：同一个程序加 `--check-capture`，真的取一次屏幕、盖一次遮罩，两秒内收起，画面不留。要有录屏授权，从终端运行借的是终端的。改 `Capture*.swift` 后必跑。
- 验窗口在最前：同一个程序加 `--check-front`，开一个空窗口看排第几，不到一秒收起。跑的时候要有别的应用在前面。
- 验右键菜单：`dist/捎带.app/Contents/MacOS/Shaodai --check-finder`，在扩展自己的沙盒里问一次菜单。改 `FinderMenu*.swift`、`Sources/ShaodaiFinder/` 或两份 `App/Finder*` 后必跑。
- 验命令行：`scripts/cli_drill.sh`，用编的历史把每个命令真跑一遍，约 10 秒；加 `--show` 看输出。改 `Share*.swift`、`SensitiveText.swift`、`ClipStore.swift`、`History*.swift` 或 `Sources/ShaodaiCLI/` 后必跑。
- 量搜索和旧库加密的耗时：`SHAODAI_TIMING=1 swift test -c release -Xswiftc -enable-testing --filter HistoryTimingTests`，数据是编的，约十分钟。改了搜索或加解密后跑一次，数字记进设计说明。
- 验翻译：同一个程序加 `--check-translation`，列出语言包装了没有，装了的真的弹卡片翻一句自带的例句。改 `SystemTranslation.swift`、`ResultCard.swift` 后必跑；不替用户下载语言包。
- 看授权：`open -n -W dist/捎带.app --stdout <文件> --args --diagnose`。
- 取词、粘贴、悬停效果只能在授权后的真机上验，单元测试覆盖不到。
