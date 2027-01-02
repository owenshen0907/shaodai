# 捎带下载页

页面文件包括`public/index.html`、`site.css`、`site.js`。没有构建步骤。`worker.js` 动态填入版本和下载资料，并把 http 和改名前的 `shunshou.waytoagi.si` 转到现在的 https 地址。

- 本地看：`cd site && npx wrangler dev --local-protocol https`
- 检查：`scripts/check_site.py`（间距刻度、引用的文件、版本和下载按钮），已接进 `scripts/check.sh`。
- 图片是应用用示例数据出的预览图（`--render-previews`），不要换成真实截图。
- 链接分享图 `images/share.png`（`og:image`）由 `scripts/make_share_image.swift` 用预览图拼出来，出法见脚本开头。

## 放在哪

`https://shaodai.waytoagi.si/`，2026-12-25 上线；改名前的 `https://shunshou.waytoagi.si/` 会转过来，两个域名用同一个 Worker。域名在 Cloudflare，页面是独立的 Worker `shunshou-site`，配置在 `wrangler.jsonc`。安装包仍放阿里云 OSS，应用内升级也读那里，不受这个域名影响。

只有维护者能部署。先提交，再在 `site/` 里：

1. `npx wrangler deploy --dry-run` 试跑，再 `npx wrangler deploy --message "下载页 <提交>"`。
2. 刚部署完的约一分钟里，有的请求会返回 500（首次部署时遇到过，之后连续请求正常）。等稳定了再核对。第一次用一个新域名时，部署前不要在本机查它：查过一次“不存在”，本机会记半小时左右，看着像没部署成功。用 `dig @1.1.1.1` 看真实结果。
3. 不带登录核对：http 和旧网址会转到新的 https 地址、线上文件和提交的一致、下载到的安装包和页面上的 SHA-256 一致。

退回上一版：`npx wrangler deployments list` 找到版本，`npx wrangler rollback <版本>`；或者切到旧提交重新部署。整站下线要在 Cloudflare 后台移除这个 Worker 的域名。

## 公开版本与下载

应用仍由原发布流程签名、公证、核对并上传。公开包回读成功、更新 latest.json 后，官网无需二次提交或部署。Worker 每次读取固定来源的清单，两个下载按钮共用 /download。点击时重读清单并核对包长度，返回不可缓存的 307。不能确认最新版时提示重试，旧包继续保留。旧域名保留路径及参数跳转到捎带，更新说明来自公开清单。

用 Wrangler 本地 HTTPS 预览动态页面。运行 python3 -I scripts/check_site.py 和 node site/check-release.mjs，部署后运行 node site/check-release.mjs --live 验收。仅官网代码变化时需要重新部署 Worker。发布授权、签名、公证与不可变包规则保持不变。

## 间距和布局

| 规则 | 取自 |
| --- | --- |
| 间距只用 4 8 12 16 24 32 48 64 96 | Fluent 2 的 4px 体系、IBM Carbon 的刻度 |
| 控件内 4–12，段落间 16–24，内容块之间 32–64，板块之间 64 或 96 | Atlassian 的小、中、大三档；96 取自 Carbon |
| 内容最宽 1296（含边距），12 栏，图占 8 栏、字占 4 栏，下面三栏对齐同一组线 | Atlassian 的固定宽栅格、Ant Design 的栅格思路 |
| 600、840、1200 换布局：一栏、左右排、三栏 | Material 3 的断点 |
| 最重要的内容靠上靠左，下载按钮挨着说明 | Apple HIG、Material 3 |
| 用距离分组，只有能点开的列表画线 | Fluent 2、Material 3 |
| 能点的至少 44 高 | Fluent 2 的网页标准 |
