# 驗收腳本用的積木：在背景啟動一個本機服務，等它就緒，用完把它關掉。
# 這個檔案要用 source 載入，不是直接執行。需相容 macOS 內建的 bash 3.2。
#
#   . .claude/skills/mr/serve.sh
#   trap serve_stop EXIT
#
#   # 一般服務：給「就緒檢查的網址」「紀錄檔」與啟動指令
#   port=$(serve_free_port)
#   serve_start "http://127.0.0.1:$port/" "$tmp/server.log" python3 -m http.server "$port" --bind 127.0.0.1
#
#   服務一律只綁本機（127.0.0.1），不要開放給區域網路上的其他機器。
#
#   # Streamlit：給應用程式的路徑、紀錄檔，其餘參數原樣交給 uv run。就緒後網址在 SERVE_URL
#   serve_streamlit app.py "$tmp/server.log" --with streamlit
#
# 一次只管一個服務。要換另一個服務，先呼叫 serve_stop。

SERVE_PID=""
SERVE_URL=""
SERVE_WAIT_SECONDS=${SERVE_WAIT_SECONDS:-300}   # 第一次啟動可能要下載套件，所以上限放寬

serve_free_port() {
  python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

serve_stop() {
  if [ -n "$SERVE_PID" ]; then
    kill "$SERVE_PID" 2>/dev/null || true
    wait "$SERVE_PID" 2>/dev/null || true   # 等它真的結束，也避免殼層印出「Terminated」
  fi
  SERVE_PID=""
}

serve_start() {  # serve_start <就緒檢查的網址> <紀錄檔> <啟動指令…>
  local ready_url=$1 log=$2 tries
  shift 2
  "$@" >"$log" 2>&1 &
  SERVE_PID=$!
  tries=$((SERVE_WAIT_SECONDS * 5))
  while [ "$tries" -gt 0 ]; do
    # 本機服務不該經過代理伺服器。
    if curl -sf -o /dev/null --noproxy '*' "$ready_url"; then return 0; fi
    kill -0 "$SERVE_PID" 2>/dev/null || break
    sleep 0.2
    tries=$((tries - 1))
  done
  echo "服務啟動不了：$*" >&2
  tail -n 20 "$log" | sed 's/^/  /' >&2
  serve_stop
  return 1
}

serve_streamlit() {  # serve_streamlit <app.py> <紀錄檔> [uv run 的參數…]
  local app=$1 log=$2 port
  shift 2
  port=$(serve_free_port) || return 1
  SERVE_URL="http://127.0.0.1:${port}/"
  serve_start "${SERVE_URL}_stcore/health" "$log" \
    uv run --quiet "$@" streamlit run "$app" \
    --server.headless true --server.port "$port" --server.address 127.0.0.1 \
    --server.fileWatcherType none --browser.gatherUsageStats false
}
