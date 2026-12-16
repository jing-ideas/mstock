#!/usr/bin/env bash
# e2e 案例：用示範資料啟動看板，首頁與個股頁都畫得出來，關掉之後不留下背景程式，紀錄裡沒有錯誤。
# 介面見 scripts/e2e.sh：bash tests/e2e/dashboard-demo.sh <暫存資料夾>
# 內容取自 docs/mr/feat-dashboard-skeleton/accept.sh 的第三、四段。
# 只用示範資料，不需要 .env；看板只在本機開放。截圖與啟動紀錄都放在暫存資料夾。
set -euo pipefail

tmp=${1:?用法：dashboard-demo.sh <暫存資料夾>}
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

. scripts/demo-dashboard.sh
trap serve_stop EXIT   # 不論中途哪一步失敗，都要把看板關掉

# 檢查失敗時，把實際的內容一起印出來，才知道哪裡不對。
must_be() { [ "$2" = "$3" ] || { echo "意外：${1}應該是「${3}」，實際是「${2}」" >&2; exit 1; }; }

# 預熱：先在前景載入看板用到的套件一次，不設時限。新建的 .venv（例如剛用 wtp 建好的 worktree）
# 第一次載入時，macOS 要先檢查剛寫入的二進位檔，實測花了 27 秒（幾乎不用 CPU，都在等）。
# 這件事要是等到看板啟動後才發生，首頁就會超過截圖的 30 秒等待而被誤判成失敗。
uv run --quiet --project "$DEMO_ROOT" python -c "import stockwatch.dashboard.pages"

demo_dashboard_start "$tmp/server.log"

# 首頁：頁首的資料來源、觀察名單（三檔，不含虛構的大盤 DIDX）、DEMA 的最後收盤
# （與測試 test_home_shows_header_and_watchlist 對得上）、到個股頁的連結
demo_shot "" "$tmp/home.png" \
  --expect-text "今日復盤" \
  --expect-text "示範資料（虛構，不是真實行情）" \
  --expect-text "資料最後日期：2026-11-27（五）" \
  --expect-text "觀察名單" \
  --expect-text "139.69" \
  --expect-text "DEMB 示範乙"

# 個股頁：用網址直接指定 DEMA，看到一年日線圖與成交量
demo_shot "stock?symbol=DEMA" "$tmp/stock-dema.png" \
  --expect-text "DEMA 示範甲" \
  --expect-text "DEMA 日線（近一年）" \
  --expect-text "成交量（股）"

# 關掉看板：只對看板本身（SERVE_PID）送結束的訊號，也就是使用者按 Ctrl+C 或系統要它結束的情況。
# 整棵程序（uv、stockwatch、Streamlit）都要在 10 秒內結束，不能留下孤兒占著連接埠。
# 還沒結束就由 serve_stop 結束整個程序群組（先 TERM，逾時再 KILL，不會只殺到 uv 而留下孤兒）並記為失敗：
# 不設時限的話，看板不理會訊號時這裡會一直等下去。
stopped=no
kill "$SERVE_PID" 2>/dev/null || true
for _ in $(seq 100); do
  if ! serve_group_alive "$SERVE_PID"; then stopped=yes; break; fi
  sleep 0.1
done
serve_stop
must_be "送出結束的訊號後，整個看板（含 Streamlit）是否在 10 秒內結束" "$stopped" yes

gone=no
for _ in $(seq 50); do
  if ! curl -s --noproxy '*' -o /dev/null -m 1 "${DEMO_URL}_stcore/health"; then gone=yes; break; fi
  sleep 0.1
done
must_be "關掉看板之後連接埠是否不再回應" "$gone" yes

problems=$(grep -nE 'Traceback|Error|Exception' "$tmp/server.log" || true)
must_be "看板執行時的紀錄裡的錯誤" "$problems" ""

echo "dashboard-demo：首頁與個股頁畫得出來，看板已關閉，紀錄（$(wc -l < "$tmp/server.log" | tr -d ' ') 行）沒有錯誤"
