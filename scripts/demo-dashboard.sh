# 驗收腳本用的積木：用示範資料啟動看板，並替各頁截圖。用 source 載入，不是直接執行。
# 需相容 macOS 內建的 bash 3.2。
#
#   . scripts/demo-dashboard.sh
#   trap serve_stop EXIT
#   demo_dashboard_start "$tmp/server.log"                 # 就緒後網址在 DEMO_URL
#   demo_shot "" "$out/home.png" --expect-text "觀察名單"   # 第一個參數是網址的路徑，空字串是首頁
#   demo_shot "stock?symbol=DEMA" "$out/stock.png" --expect-text "DEMA 日線（近一年）"
#
# 規則：
# - 只能用示範資料。啟動的是 stockwatch dashboard --demo，這個積木不接受資料庫或資料源的參數。
# - 截圖一律加 --streamlit，並擋下 NaN、nan、None 這類算不出來的值（--fail-on-text 區分大小寫）。
# - 啟動的是使用者實際會用的指令，不是直接執行 app.py，所以指令本身壞了也會被發現。

DEMO_ROOT=$(git rev-parse --show-toplevel) || return 1
. "${DEMO_ROOT}/.claude/skills/mr/serve.sh"
DEMO_URL=""

demo_dashboard_start() {  # demo_dashboard_start <紀錄檔>
  local log=$1 port
  port=$(serve_free_port) || return 1
  DEMO_URL="http://127.0.0.1:${port}/"
  serve_start "${DEMO_URL}_stcore/health" "$log" \
    uv run --quiet --project "$DEMO_ROOT" stockwatch dashboard --demo --port "$port" --no-browser
}

demo_shot() {  # demo_shot <網址路徑> <輸出.png> --expect-text <文字> [shot.py 的其他選項…]
  local path=$1 out=$2
  shift 2
  [ -n "$DEMO_URL" ] || { echo "請先呼叫 demo_dashboard_start" >&2; return 1; }
  uv run --quiet "${DEMO_ROOT}/.claude/skills/mr/shot.py" "${DEMO_URL}${path}" "$out" --streamlit \
    --fail-on-text NaN --fail-on-text nan --fail-on-text None "$@"
}
