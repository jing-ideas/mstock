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
#
# 這個積木的兩個保證（預設是擋下：確認不了就當作失敗，不放行）：
# - serve_start 回傳成功，代表網址有回應，而且在那個連接埠聆聽的程式就是剛啟動的服務（或它的子孫）。
#   不是的話一律失敗。只看網址有回應不夠：多個工作區同時跑時，serve_free_port 選好的連接埠可能被
#   別人先占走，這時自己的服務綁不上就結束了，網址卻還在回應（別人的服務），壞掉的程式也會通過。
#   網址一定要寫明連接埠；系統上要有 lsof，找不到就失敗。
# - serve_stop 結束的是整個程序群組：服務啟動時自己成為一個新的程序群組，底下的子孫（包括忽略結束訊號
#   的）都在裡面；先送 TERM，逾時（SERVE_STOP_SECONDS，預設 10 秒）再送 KILL。服務本身先結束、
#   子孫被過繼出去變成孤兒的，也在同一個群組裡，一樣收得掉。
#   所以啟動指令必須是外部程式（例如 env、uv、python3），不能是殼層函式。
#   取捨：服務自成一個程序群組，所以呼叫者若被 SIGKILL（或電腦當機）殺掉，EXIT trap 不會執行，
#   服務會留在背景，要手動收掉（找 lsof -nP -iTCP -sTCP:LISTEN，或 ps 裡的服務指令）。
#   一般的結束（包括 Ctrl+C、TERM、腳本出錯）都會經過 trap，不受影響。

SERVE_PID=""
SERVE_URL=""
SERVE_WAIT_SECONDS=${SERVE_WAIT_SECONDS:-300}   # 第一次啟動可能要下載套件，所以上限放寬

serve_free_port() {
  python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# 讓指令在自己的新程序群組裡執行（群組編號就是它的 PID，exec 之後 PID 不變）。
# 已經是群組的第一個程序（例如互動式殼層開了工作控制）時，setsid 會失敗，改用 setpgid；兩個都不行就失敗。
# Python 啟動時會把 SIGPIPE、SIGXFSZ 設成忽略，exec 之後服務會繼承到，行為跟直接執行不同
# （例如 `yes | head -n1` 的 yes 會因為寫入失敗以 1 結束，而不是被 SIGPIPE 終止、結束碼 141），
# 所以 exec 之前先還原成預設。
SERVE_LAUNCHER='import os, signal, sys
try:
    os.setsid()
except OSError:
    os.setpgid(0, 0)
for name in ("SIGPIPE", "SIGXFSZ"):
    signal.signal(getattr(signal, name), signal.SIG_DFL)
os.execvp(sys.argv[1], sys.argv[1:])'

SERVE_STOP_SECONDS=${SERVE_STOP_SECONDS:-10}

# 這個程序群組裡還有沒有活著的程序（殭屍不算：它只是還沒被 wait 收走）。查不到清單時當作還活著。
serve_group_alive() {  # serve_group_alive <群組編號>
  local table
  table=$(ps -axo pgid=,stat= 2>/dev/null) || return 0
  printf '%s\n' "$table" | awk -v g="$1" '$1 == g && $2 !~ /^Z/ { found = 1 } END { exit !found }'
}

serve_stop() {
  local pid=$SERVE_PID tries
  [ -n "$pid" ] || return 0
  SERVE_PID=""
  kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  tries=$((SERVE_STOP_SECONDS * 10))
  while [ "$tries" -gt 0 ] && serve_group_alive "$pid"; do
    sleep 0.1
    tries=$((tries - 1))
  done
  if serve_group_alive "$pid"; then   # 逾時：還有程序不理會 TERM，強制結束整個群組
    kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
    sleep 0.2
  fi
  wait "$pid" || true   # 收掉服務本身
} 2>/dev/null   # 整個函式的標準錯誤都丟掉：殼層會在中途印出「Terminated」之類的工作狀態通知，那不是錯誤

# 網址裡的連接埠。沒有明寫連接埠時失敗。
serve_url_port() {  # serve_url_port <網址>
  local rest=${1#*://} port
  rest=${rest%%/*}
  port=${rest##*:}
  case $port in ''|*[!0-9]*) return 1 ;; esac
  [ "$rest" != "$port" ] || return 1
  printf '%s\n' "$port"
}

# pid 是 root 本身，或是它的子孫。順著父程序一路往上找；查不到父程序就當作不是。
serve_is_descendant() {  # serve_is_descendant <pid> <root>
  local pid=$1 root=$2 hops=0
  while [ "$hops" -lt 64 ]; do
    case $pid in ''|*[!0-9]*) return 1 ;; esac
    [ "$pid" -gt 1 ] || return 1
    [ "$pid" = "$root" ] && return 0
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
    hops=$((hops + 1))
  done
  return 1
}

# 確認在這個連接埠聆聽的程式全部都是 SERVE_PID 或它的子孫，而且 SERVE_PID 還活著。
# 失敗時把原因印到標準錯誤。確認不了（沒有 lsof、查不到聆聽的程式）也算失敗。
serve_check_listener() {  # serve_check_listener <連接埠>
  local port=$1 listeners pid
  if ! command -v lsof >/dev/null 2>&1; then
    echo "找不到 lsof，無法確認連接埠 ${port} 上聆聽的是剛啟動的服務" >&2; return 1
  fi
  kill -0 "$SERVE_PID" 2>/dev/null || { echo "服務（PID ${SERVE_PID}）已經結束，連接埠 ${port} 上回應的是別人的程式" >&2; return 1; }
  listeners=$(lsof -nP -iTCP:"$port" -sTCP:LISTEN -t 2>/dev/null | sort -u)
  [ -n "$listeners" ] || { echo "查不到在連接埠 ${port} 聆聽的程式，無法確認回應的是剛啟動的服務" >&2; return 1; }
  for pid in $listeners; do
    if ! serve_is_descendant "$pid" "$SERVE_PID"; then
      echo "連接埠 ${port} 上聆聽的程式（PID ${pid}）不是剛啟動的服務（PID ${SERVE_PID}）或它的子孫：連接埠可能被別的程式占用" >&2
      return 1
    fi
  done
}

serve_start() {  # serve_start <就緒檢查的網址> <紀錄檔> <啟動指令…>
  local ready_url=$1 log=$2 tries port
  shift 2
  if ! port=$(serve_url_port "$ready_url"); then
    echo "服務啟動不了：就緒檢查的網址要明寫連接埠才能確認回應的是自己的服務：${ready_url}" >&2
    return 1
  fi
  python3 -c "$SERVE_LAUNCHER" "$@" >"$log" 2>&1 &
  SERVE_PID=$!
  tries=$((SERVE_WAIT_SECONDS * 5))
  while [ "$tries" -gt 0 ]; do
    # 本機服務不該經過代理伺服器。
    if curl -sf -o /dev/null --noproxy '*' "$ready_url"; then
      if serve_check_listener "$port"; then return 0; fi
      break
    fi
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
