#!/bin/bash
# caishaodong.blog 一键发布（构建 → 校验产物 → 部署 → 线上验证）
#
# 认证三选一（设置好环境变量再跑）：
#   A) Global API Key（cfk_ 前缀，legacy 全权限）—— 必须同时给出账号邮箱：
#        export CLOUDFLARE_API_KEY='cfk_xxxxx'
#        export CLOUDFLARE_EMAIL='你的 Cloudflare 账号邮箱'
#   B) User/Account API Token（cfut_ / cfat_ 前缀，推荐，作用域可控）：
#        export CLOUDFLARE_API_TOKEN='cfut_xxxxx'
#        export CLOUDFLARE_ACCOUNT_ID='xxxxxxxx'
#   C) 已登录过 OAuth：直接跑本脚本（wrangler 用 ~/.wrangler/state 里的会话）
#
# 用法: bash ~/code/caishaodong.blog/deploy.sh [slug] [目录] [期望标题关键词]
set -uo pipefail
cd "$(dirname "$0")" || exit 1

SLUG="${1:-vim-daily-cheatsheet}"
DIR="${2:-dev-tools}"
# 第三个参数：期望在线上页面里出现的标题关键词（留空则跳过该校验）
KEYWORD="${3:-}"
PROJECT="caishaodong"

# 代理兜底（可选）：若 Shadowrocket 的 TUN 节点挂了，域名会被解析成 198.18.x.x fake-ip
# 导致所有 HTTPS 握手失败。此时可启用本地直连代理（脚本见 skill: network-proxy-bypass 4.4）。
# 注意：本地直连代理默认不常驻，需要时手动起并指向它。
if ! curl -sS -m 8 -o /dev/null https://api.cloudflare.com 2>/dev/null; then
    if [ -f "$HOME/.hermes/cache/scratch/direct_proxy.py" ] && \
       curl -sS -x http://127.0.0.1:18899 -m 8 -o /dev/null https://api.cloudflare.com 2>/dev/null; then
        export HTTPS_PROXY=http://127.0.0.1:18899
        export HTTP_PROXY=http://127.0.0.1:18899
        echo "    ℹ️ 直连不通，已切换到本地直连代理 127.0.0.1:18899"
    else
        echo "    ⚠️ 直连不通且本地直连代理未运行。排查见 skill: network-proxy-bypass"
    fi
fi

# 凭据三选一：API Token / Global API Key(+邮箱) / wrangler OAuth 会话（npx wrangler login）
HAS_ENV_TOKEN=0
[ -n "${CLOUDFLARE_API_TOKEN:-}" ] && HAS_ENV_TOKEN=1
[ -n "${CLOUDFLARE_API_KEY:-}" ] && HAS_ENV_TOKEN=1
HAS_OAUTH=0
if [ -f "$HOME/.wrangler/config/default.toml" ] && grep -q oauth_token "$HOME/.wrangler/config/default.toml" 2>/dev/null; then
    HAS_OAUTH=1
fi
if [ "$HAS_ENV_TOKEN" = "0" ] && [ "$HAS_OAUTH" = "0" ]; then
    echo "❌ 没有可用凭据。请三选一："
    echo "   A) npx wrangler login                        # OAuth（推荐）"
    echo "   B) export CLOUDFLARE_API_TOKEN='cfut_xxx'     # User/Account API Token"
    echo "   C) export CLOUDFLARE_API_KEY='cfk_xxx' CLOUDFLARE_EMAIL='账号邮箱'  # Global API Key"
    exit 1
fi
if [ -n "${CLOUDFLARE_API_KEY:-}" ] && [ -z "${CLOUDFLARE_EMAIL:-}" ]; then
    echo "❌ Global API Key(cfk_) 必须配账号邮箱：export CLOUDFLARE_EMAIL=..."
    exit 1
fi

echo "════ 1) 清理 Astro 5 内容缓存（node_modules/.astro，不是 .astro）════"
rm -rf node_modules/.astro dist .astro

echo "════ 2) 构建 ════"
npm run build > /tmp/blog_build.log 2>&1
PAGES=$(grep -oE '[0-9]+ page\(s\) built' /tmp/blog_build.log | tail -1)
echo "    $PAGES"
[ -z "$PAGES" ] && { echo "❌ 构建失败"; tail -20 /tmp/blog_build.log; exit 1; }

echo "════ 3) 校验产物（不信日志，信产物）════"
if [ -f "dist/$DIR/$SLUG/index.html" ]; then
    echo "    ✅ dist/$DIR/$SLUG/index.html ($(du -h "dist/$DIR/$SLUG/index.html" | cut -f1))"
    echo "    canonical: $(grep -o 'rel=\"canonical\" href=\"[^\"]*\"' "dist/$DIR/$SLUG/index.html" | head -1)"
else
    echo "    ❌ 产物缺失 —— 可能是 content 缓存未清干净，重跑一次本脚本"
    exit 1
fi

echo "════ 4) 部署 ════"
npx wrangler pages deploy dist --project-name="$PROJECT" --commit-dirty=true 2>&1 | tail -12

echo "════ 5) 线上验证（首次冷启动 20-30s 正常）════"
URL="https://$PROJECT.pages.dev/$DIR/$SLUG/"
for i in 1 2 3; do
    CODE=$(curl -sS -o /tmp/live.html -m 60 -w '%{http_code}' "$URL")
    SIZE=$(wc -c < /tmp/live.html | tr -d ' ')
    echo "    [$i] HTTP $CODE · ${SIZE}B · $URL"
    [ "$CODE" = "200" ] && [ "$SIZE" -gt 30000 ] && break
    sleep 10
done
if [ -n "${KEYWORD}" ]; then
    if grep -q "${KEYWORD}" /tmp/live.html; then
        echo "    ✅ 线上页面确认包含新文章标题（关键词：${KEYWORD}）"
    else
        echo "    ⚠️  线上页面没搜到标题（关键词：${KEYWORD}），检查是否部署的是旧产物"
    fi
else
    echo "    ℹ️  未提供标题关键词，跳过标题校验"
fi
