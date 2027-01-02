#!/usr/bin/env bash
# 从 Cloudflare 自带的统计里读下载页每天打开几次、点了几次下载。只读，日期按北京时间。
# 更新检查不经过 Cloudflare，这里看不到。说明见 README.md 的「看次数」。
# 用法：site/counts.sh [天数，1–30，默认 14]
# 环境变量：CLOUDFLARE_API_TOKEN（只给 Analytics Read）、CLOUDFLARE_ZONE_ID（waytoagi.si 的区域 ID）。
set -euo pipefail
DAYS="${1:-14}"
[[ "$DAYS" =~ ^([1-9]|[12][0-9]|30)$ ]] || { echo "天数要在 1 到 30 之间" >&2; exit 1; }
: "${CLOUDFLARE_API_TOKEN:?没有设令牌}" "${CLOUDFLARE_ZONE_ID:?没有设区域 ID}"
[[ "$CLOUDFLARE_ZONE_ID" =~ ^[a-f0-9]{32}$ ]] || { echo "区域 ID 是 32 位十六进制" >&2; exit 1; }

# 从北京时间那一天的零点算起。
SINCE="$(date -u -r $(( ( ($(date +%s) + 28800) / 86400 - DAYS + 1 ) * 86400 - 28800 )) +%Y-%m-%dT%H:%M:%SZ)"
UNTIL="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
QUERY="{ viewer { zones(filter: {zoneTag: \"$CLOUDFLARE_ZONE_ID\"}) {
  httpRequestsAdaptiveGroups(limit: 5000, orderBy: [datetimeHour_ASC], filter: {
    datetime_geq: \"$SINCE\", datetime_lt: \"$UNTIL\", requestSource: \"eyeball\",
    clientRequestHTTPHost: \"shaodai.waytoagi.si\", clientRequestHTTPMethodName: \"GET\",
    clientRequestPath_in: [\"/\", \"/download\"], edgeResponseStatus_in: [200, 307]
  }) { count dimensions { datetimeHour clientRequestPath edgeResponseStatus } }
} } }"

# 令牌从文件描述符给 curl，不出现在进程列表里。
jq -n --arg query "$QUERY" '{query: $query}' |
  curl -sS -m 30 https://api.cloudflare.com/client/v4/graphql \
    -H @<(printf 'Authorization: Bearer %s' "$CLOUDFLARE_API_TOKEN") \
    -H 'Content-Type: application/json' --data-binary @- |
  jq -r '
    if (.errors | length) > 0 then error(.errors | map(.message) | join("; ")) else . end
    | (.data.viewer.zones[0] // error("读不到这个区域，核对区域 ID 和令牌")).httpRequestsAdaptiveGroups
    | map({
        day: (.dimensions.datetimeHour | fromdateiso8601 + 28800 | strftime("%Y-%m-%d")),
        page: (if .dimensions.clientRequestPath == "/" and .dimensions.edgeResponseStatus == 200 then .count else 0 end),
        download: (if .dimensions.clientRequestPath == "/download" and .dimensions.edgeResponseStatus == 307 then .count else 0 end)
      })
    | "日期\t打开页面\t点下载",
      (group_by(.day)[] | "\(.[0].day)\t\(map(.page) | add)\t\(map(.download) | add)")'
