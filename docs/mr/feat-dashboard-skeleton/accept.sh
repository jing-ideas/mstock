#!/usr/bin/env bash
# 這個 MR 的驗收腳本：用示範資料啟動看板，拍首頁與個股頁，並存下指令的實際輸出。
# 由 .claude/hooks/mr-gate.sh evidence 執行，第一個參數是輸出目錄。
set -euo pipefail

out=${1:?用法：accept.sh <輸出目錄>}
mkdir -p "$out"
root=$(git rev-parse --show-toplevel)
cd "$root"
work=$(mktemp -d "${TMPDIR:-/tmp}/accept.XXXXXX")

. scripts/demo-dashboard.sh
cleanup() { serve_stop; rm -rf "$work"; }
trap cleanup EXIT

# 檢查失敗時，把實際的內容一起印出來，才知道哪裡不對。
must_be()      { [ "$2" = "$3" ] || { echo "意外：${1}應該是「${3}」，實際是「${2}」" >&2; exit 1; }; }
must_contain() { case "$2" in *"$3"*) ;; *) echo "意外：${1}裡沒有「${3}」，實際是「${2}」" >&2; exit 1 ;; esac; }

# ---------------------------------------------------------------- 一、指令
{
  echo "\$ uv run stockwatch --help"
  help=$(uv run --quiet stockwatch --help 2>&1)
  printf '%s\n\n' "$help"
  must_contain "總說明" "$help" "dashboard"

  echo "\$ uv run stockwatch dashboard --help"
  dhelp=$(uv run --quiet stockwatch dashboard --help 2>&1)
  printf '%s\n\n' "$dhelp"
  must_contain "dashboard 的說明" "$dhelp" "--demo"

  echo "\$ uv run stockwatch dashboard      （沒有加 --demo）"
  rc=0; said=$(uv run --quiet stockwatch dashboard 2>&1) || rc=$?
  printf '%s\n結束碼：%s\n' "$said" "$rc"
  must_contain "沒加 --demo 時的訊息" "$said" "目前只有示範資料"
  must_be "沒加 --demo 時的結束碼" "$rc" 2
} > "$out/cli.txt"

# ---------------------------------------------------------------- 二、看板
demo_dashboard_start "$work/server.log"

# 看板只接受本機的主機名稱。看板的資料都走 WebSocket（_stcore/stream），
# 用別的主機名稱發起連線要被拒絕，別的網站才無法透過改寫網域對應讀到看板。
port=${DEMO_URL#http://127.0.0.1:}; port=${port%/}
open_stream() {  # open_stream <Host 標頭>：印出伺服器回應的第一行
  curl -s --noproxy '*' -i -m 3 -o - \
    -H "Host: $1" -H "Origin: http://$1" -H "Connection: Upgrade" -H "Upgrade: websocket" \
    -H "Sec-WebSocket-Version: 13" -H "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" \
    -H "Sec-WebSocket-Protocol: streamlit" "${DEMO_URL}_stcore/stream" 2>/dev/null \
    | head -n 1 | tr -d '\r' || true
}
{
  echo "看板的資料連線（WebSocket）用不同的主機名稱發起時，伺服器的回應："
  echo "（101 是接受連線，403 是拒絕。主機名稱後面都接著看板的連接埠；連接埠每次啟動都不同，所以沒有印出來）"
  echo
  for host in 127.0.0.1 localhost evil.example; do
    said=$(open_stream "${host}:${port}")
    printf '%-14s → %s\n' "$host" "$said"
    case "$host" in
      evil.example) must_contain "別的主機名稱的回應" "$said" "403" ;;
      *)            must_contain "${host} 的回應" "$said" "101" ;;
    esac
  done
} > "$out/local-only.txt"

# 首頁：頁首的資料來源、觀察名單（三檔，不含虛構的大盤 DIDX）、DEMA 的最後收盤
# （與測試 test_home_shows_header_and_watchlist 對得上）
demo_shot "" "$out/home.png" \
  --expect-text "今日復盤" \
  --expect-text "示範資料（虛構，不是真實行情）" \
  --expect-text "資料最後日期：2026-11-27（五）" \
  --expect-text "觀察名單" \
  --expect-text "139.69"

# 個股頁：用網址直接指定 DEMA，看到一年日線圖與成交量
demo_shot "stock?symbol=DEMA" "$out/stock-dema.png" \
  --expect-text "DEMA 示範甲" \
  --expect-text "DEMA 日線（近一年）" \
  --expect-text "成交量（股）"
