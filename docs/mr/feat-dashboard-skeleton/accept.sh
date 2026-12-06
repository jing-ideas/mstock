#!/usr/bin/env bash
# 這個 MR 的驗收腳本：用示範資料啟動看板，拍首頁與個股頁，存下指令的實際輸出，
# 並實測看板只在自己的電腦上開放、不連到外面、關掉後不留下背景程式。
# 由 .claude/hooks/mr-gate.sh evidence 執行，第一個參數是輸出目錄。
set -euo pipefail

out=${1:?用法：accept.sh <輸出目錄>}
mkdir -p "$out"
root=$(git rev-parse --show-toplevel)
cd "$root"
work=$(mktemp -d "${TMPDIR:-/tmp}/accept.XXXXXX")

. scripts/demo-dashboard.sh
recorder_pid=""
cleanup() {
  serve_stop
  if [ -n "$recorder_pid" ]; then
    kill "$recorder_pid" 2>/dev/null || true
    wait "$recorder_pid" 2>/dev/null || true   # 等它結束，也避免殼層印出「Terminated」
  fi
  rm -rf "$work"
}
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

# ---------------------------------------------------------------- 二、只在自己的電腦上
# 「記錄用的代理伺服器」：只聽本機，記下每個請求的第一行，一律回答失敗，什麼都不轉送。
# 啟動看板時把 HTTP_PROXY、HTTPS_PROXY 指向它，看板若想連到外面，請求就會落在這裡，
# 一個位元組也不會離開這台電腦。
cat > "$work/recorder.py" <<'PY'
import socketserver
import sys

class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        line = self.rfile.readline().decode("latin-1").strip()
        with open(sys.argv[2], "a", encoding="utf-8") as log:
            log.write(line + "\n")
        self.wfile.write(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")

socketserver.ThreadingTCPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
PY
recorder_port=$(serve_free_port)
recorded="$work/recorded.txt"
python3 "$work/recorder.py" "$recorder_port" "$recorded" &
recorder_pid=$!
recorder_ready=no
for _ in $(seq 50); do
  if curl -s --noproxy '*' -o /dev/null "http://127.0.0.1:${recorder_port}/"; then recorder_ready=yes; break; fi
  sleep 0.1
done
must_be "記錄用的代理伺服器是否啟動" "$recorder_ready" yes
must_contain "記錄用的代理伺服器記下的第一個請求" "$(cat "$recorded")" "GET / HTTP/1.1"
: > "$recorded"
via_recorder=(env -u NO_PROXY -u no_proxy
  "HTTP_PROXY=http://127.0.0.1:${recorder_port}" "HTTPS_PROXY=http://127.0.0.1:${recorder_port}"
  "http_proxy=http://127.0.0.1:${recorder_port}" "https_proxy=http://127.0.0.1:${recorder_port}")

# 對看板發起資料連線（WebSocket，看板的資料都走這條），印出伺服器回應的第一行。
open_stream() {  # open_stream <網址> <Host 標頭> <Origin 標頭>
  curl -s --noproxy '*' -i -m 5 -o - \
    -H "Host: $2" -H "Origin: $3" -H "Connection: Upgrade" -H "Upgrade: websocket" \
    -H "Sec-WebSocket-Version: 13" -H "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" \
    -H "Sec-WebSocket-Protocol: streamlit" "${1}_stcore/stream" 2>/dev/null \
    | head -n 1 | tr -d '\r' || true
}
recorded_lines() { if [ -s "$recorded" ]; then sed 's/^/    /' "$recorded"; else echo "    （沒有任何請求）"; fi; }

# 修正前：不經過 stockwatch.dashboard.serve，直接用 streamlit 啟動，其餘參數完全相同。
before_port=$(serve_free_port)
before_cmd=()
while IFS= read -r part; do before_cmd+=("$part"); done < <(
  uv run --quiet python -c 'import sys
from stockwatch.cli import streamlit_command
cmd = streamlit_command(int(sys.argv[1]), open_browser=False)
cmd[2] = "streamlit"
print("\n".join(cmd))' "$before_port")
serve_start "http://127.0.0.1:${before_port}/_stcore/health" "$work/before.log" \
  "${via_recorder[@]}" STOCKWATCH_SOURCE=demo "${before_cmd[@]}"
before_said=$(open_stream "http://127.0.0.1:${before_port}/" "127.0.0.1:${before_port}" "http://evil.example")
before_recorded=$(recorded_lines)
serve_stop
: > "$recorded"
must_contain "修正前，別的網站嘗試連線時的回應" "$before_said" "403"
must_contain "修正前記錄到的請求" "$before_recorded" "checkip.amazonaws.com"

# 修正後：使用者實際用的指令 stockwatch dashboard --demo。截圖也用這個看板。
port=$(serve_free_port)
DEMO_URL="http://127.0.0.1:${port}/"
serve_start "${DEMO_URL}_stcore/health" "$work/server.log" \
  "${via_recorder[@]}" uv run --quiet stockwatch dashboard --demo --port "$port" --no-browser
after_said=$(open_stream "$DEMO_URL" "127.0.0.1:${port}" "http://evil.example")
after_recorded=$(recorded_lines)
must_contain "修正後，別的網站嘗試連線時的回應" "$after_said" "403"
must_be "修正後記錄到的請求" "$after_recorded" "    （沒有任何請求）"

{
  echo "## 一、看板只接受本機的主機名稱"
  echo "用不同的主機名稱對看板發起資料連線（WebSocket，看板的資料都走這條）時，伺服器的回應。"
  echo "101 是接受連線，403 是拒絕。主機名稱後面都接著看板的連接埠；連接埠每次啟動都不同，所以沒有印出來。"
  echo
  for host in 127.0.0.1 localhost evil.example; do
    said=$(open_stream "$DEMO_URL" "${host}:${port}" "http://${host}:${port}")
    printf '  %-14s → %s\n' "$host" "$said"
    case "$host" in
      evil.example) must_contain "別的主機名稱的回應" "$said" "403" ;;
      *)            must_contain "${host} 的回應" "$said" "101" ;;
    esac
  done
  echo
  echo "## 二、別的網站嘗試連看板時，看板不會連到外面"
  echo "情境：主機名稱是本機的 127.0.0.1，但連線來自別的網站（Origin: http://evil.example）。"
  echo "啟動看板時，把對外連線的代理伺服器指向本機一個只記錄、不轉送的程式，看看板有沒有想連到外面。"
  echo
  echo "  修正前（不經過 stockwatch.dashboard.serve，直接用 streamlit 啟動，其餘參數相同）"
  echo "    看板的回應：${before_said}"
  echo "    記錄到想連到外面的請求："
  printf '%s\n' "$before_recorded" | sed 's/^/  /'
  echo
  echo "  修正後（stockwatch dashboard --demo）"
  echo "    看板的回應：${after_said}"
  echo "    記錄到想連到外面的請求："
  printf '%s\n' "$after_recorded" | sed 's/^/  /'
} > "$out/local-only.txt"

# ---------------------------------------------------------------- 三、看板的畫面
# 首頁：頁首的資料來源、觀察名單（三檔，不含虛構的大盤 DIDX）、DEMA 的最後收盤
# （與測試 test_home_shows_header_and_watchlist 對得上）、到個股頁的連結
demo_shot "" "$out/home.png" \
  --expect-text "今日復盤" \
  --expect-text "示範資料（虛構，不是真實行情）" \
  --expect-text "資料最後日期：2026-11-27（五）" \
  --expect-text "觀察名單" \
  --expect-text "139.69" \
  --expect-text "DEMB 示範乙"

# 個股頁：用網址直接指定 DEMA，看到一年日線圖與成交量
demo_shot "stock?symbol=DEMA" "$out/stock-dema.png" \
  --expect-text "DEMA 示範甲" \
  --expect-text "DEMA 日線（近一年）" \
  --expect-text "成交量（股）"

# ---------------------------------------------------------------- 四、關掉看板
# 像驗收腳本平常那樣結束看板（送出結束的訊號），Streamlit 要跟著結束，不能留在背景占著連接埠。
# 最多等 10 秒。還沒結束就強制結束並記為失敗：不設時限的話，看板不理會訊號時這裡會一直等下去。
stopped=no
kill "$SERVE_PID" 2>/dev/null || true
for _ in $(seq 100); do
  if ! kill -0 "$SERVE_PID" 2>/dev/null; then stopped=yes; break; fi
  sleep 0.1
done
[ "$stopped" = yes ] || kill -9 "$SERVE_PID" 2>/dev/null || true
wait "$SERVE_PID" 2>/dev/null || true
SERVE_PID=""
must_be "送出結束的訊號後，看板是否在 10 秒內結束" "$stopped" yes
gone=no
for _ in $(seq 50); do
  if ! curl -s --noproxy '*' -o /dev/null -m 1 "${DEMO_URL}_stcore/health"; then gone=yes; break; fi
  sleep 0.1
done
must_be "關掉看板之後連接埠是否不再回應" "$gone" yes
problems=$(grep -nE 'Traceback|Error|Exception' "$work/server.log" || true)
must_be "看板執行時的紀錄裡的錯誤" "$problems" ""
{
  echo
  echo "## 三、關掉看板之後不留下背景的 Streamlit"
  echo "  送出結束的訊號之後，看板在 10 秒內結束：是"
  echo "  看板的連接埠不再回應：是"
  echo
  echo "## 四、看板執行時的紀錄"
  echo "  從啟動到關掉，紀錄裡沒有 Traceback、Error、Exception（共 $(wc -l < "$work/server.log" | tr -d ' ') 行）"
} >> "$out/local-only.txt"
