#!/usr/bin/env bash
# 服務積木 serve.sh 的自我測試：服務有沒有真的是自己啟動的、用完有沒有整個收掉。
# 修改 serve.sh 之後必須執行。不需要瀏覽器、不連網（只用本機的 python3 -m http.server），幾秒鐘跑完。
# 要有 lsof；沒有就是失敗，不是略過。
set -u

here="$(cd "$(dirname "$0")" && pwd)"
command -v lsof >/dev/null 2>&1 || { echo "不符  需要 lsof 才能執行這個測試"; echo "serve.sh 自我測試：0 項通過，1 項不符"; exit 1; }
# shellcheck source=serve.sh
. "$here/serve.sh"
SERVE_WAIT_SECONDS=20   # 壞掉的服務最多等這麼久，不會卡住測試
SERVE_STOP_SECONDS=1    # 不理會 TERM 的程序，等 1 秒就強制結束

tmp=$(mktemp -d "${TMPDIR:-/tmp}/serve-test.XXXXXX")
bystander_pid=""; other_pid=""
cleanup() {
  serve_stop
  [ -z "$other_pid" ] || { kill "$other_pid"; wait "$other_pid"; } 2>/dev/null
  [ -z "$bystander_pid" ] || { kill "$bystander_pid"; wait "$bystander_pid"; } 2>/dev/null
  # serve.sh 壞掉時（例如反向檢查故意弄壞它），服務收不乾淨：最後依這次測試專用的暫存資料夾名稱，
  # 把留下來的程序強制結束。路徑是 mktemp 剛建的，不會誤傷別的程式。
  pkill -KILL -f -- "$tmp" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

pass=0; failed=0
ok()  { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); printf '  不符  %s\n' "$1"; }

mkdir -p "$tmp/site"; echo "<p>ok</p>" > "$tmp/site/page.html"
err="$tmp/err.txt"; log="$tmp/server.log"

# 輔助的假服務。都是外部的 bash 腳本：serve_start 的啟動指令必須是外部程式。
# 一、chain.sh <層數> <連接埠> <資料夾>：聆聽的程式在第 <層數> 層子孫。
cat > "$tmp/chain.sh" <<'EOF'
#!/usr/bin/env bash
if [ "$1" -gt 0 ]; then bash "$0" "$(($1 - 1))" "$2" "$3" & wait
else exec python3 -m http.server "$2" --bind 127.0.0.1 --directory "$3"; fi
EOF
# 二、fakeservice.sh <連接埠> <資料夾> <忽略 TERM 的子程序的 PID 檔> <收到 TERM 就寫標記的子程序的標記檔>
cat > "$tmp/fakeservice.sh" <<'EOF'
#!/usr/bin/env bash
bash -c 'trap "" TERM; echo $$ > "$1"; while :; do sleep 1; done' _ "$3" &
bash -c 'trap "echo 收到 > \"$1\"; exit 0" TERM; while :; do sleep 100 & wait $!; done' _ "$4" &
exec python3 -m http.server "$1" --bind 127.0.0.1 --directory "$2"
EOF
# 三、daemon.sh <連接埠> <資料夾>：啟動的程式自己立刻結束，真正提供服務的是留在背景的孫程序。
cat > "$tmp/daemon.sh" <<'EOF'
#!/usr/bin/env bash
python3 -m http.server "$1" --bind 127.0.0.1 --directory "$2" >/dev/null 2>&1 &
exit 0
EOF

up()   { curl -s -o /dev/null --noproxy '*' -m 2 "http://127.0.0.1:$1/page.html"; }   # 這個連接埠有回應
alive() { kill -0 "$1" 2>/dev/null; }
wait_for_file() {  # wait_for_file <檔案>：最多等 5 秒
  local i; for i in $(seq 50); do [ -s "$1" ] && return 0; sleep 0.1; done; return 1
}
leftover() { ps -axo command= | grep -F -- "$1" | grep -v grep | head -n 1; }

# expect_start_fails <說明> <訊息應包含的文字> <就緒檢查的網址> <啟動指令…>：必須失敗，而且收拾乾淨
expect_start_fails() {
  local name=$1 needle=$2 url=$3 why=""
  shift 3
  if serve_start "$url" "$log" "$@" 2>"$err"; then why="應該失敗卻成功了"
  elif ! grep -qF -- "$needle" "$err"; then why="訊息裡沒有「${needle}」：$(head -c 300 "$err" | tr '\n' ' ')"
  elif [ -n "$SERVE_PID" ]; then why="失敗後 SERVE_PID 還是 ${SERVE_PID}"; fi
  if [ -z "$why" ]; then ok; else bad "${name}：${why}"; serve_stop; fi
}

# ---------------------------------------------------------------- 一、服務是自己啟動的
port=$(serve_free_port)
if serve_start "http://127.0.0.1:${port}/page.html" "$log" python3 -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/site" 2>"$err" \
   && [ -n "$SERVE_PID" ] && up "$port"; then ok; else bad "正常的服務啟動不了：$(cat "$err")"; fi
serve_stop
if up "$port"; then bad "serve_stop 之後連接埠還在回應"; else ok; fi
[ -z "$SERVE_PID" ] && ok || bad "serve_stop 之後 SERVE_PID 沒有清掉"

port=$(serve_free_port)
if serve_start "http://127.0.0.1:${port}/page.html" "$log" bash "$tmp/chain.sh" 3 "$port" "$tmp/site" 2>"$err"; then ok
else bad "聆聽的程式是第三層子孫時要算是自己的服務：$(cat "$err")"; fi
serve_stop

# 連接埠被別人占住，而且別人的服務有回應：自己的服務綁不上。
port=$(serve_free_port)
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/site" >/dev/null 2>&1 & other_pid=$!
for _ in $(seq 50); do up "$port" && break; sleep 0.1; done
up "$port" || bad "測試用的別人的服務沒有起來"

expect_start_fails "連接埠被占用，自己的服務綁不上就結束" "服務啟動不了" \
  "http://127.0.0.1:${port}/page.html" python3 -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/site"
expect_start_fails "連接埠被占用，自己的程式活著但沒在聆聽" "不是剛啟動的服務" \
  "http://127.0.0.1:${port}/page.html" sleep 299
[ -z "$(leftover "sleep 299")" ] && ok || bad "失敗之後，自己啟動的 sleep 還在：$(leftover "sleep 299")"
alive "$other_pid" && up "$port" && ok || bad "失敗的處理不該動到別人的服務"

# 啟動的程式自己結束了，回應的是留在背景的孫程序：確認不了是自己的服務，要失敗，而且孫程序也要收掉。
kill "$other_pid" 2>/dev/null; wait "$other_pid" 2>/dev/null; other_pid=""
port=$(serve_free_port)
expect_start_fails "啟動的程式已經結束，只剩孫程序在回應" "已經結束" \
  "http://127.0.0.1:${port}/page.html" bash "$tmp/daemon.sh" "$port" "$tmp/site"
sleep 0.3
if up "$port"; then bad "失敗之後，留在背景的孫程序還在回應"; else ok; fi

# ---------------------------------------------------------------- 二、確認不了就失敗，不放行
port=$(serve_free_port)
expect_start_fails "網址沒有寫連接埠" "明寫連接埠" "http://127.0.0.1/page.html" python3 -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/site"
[ -z "$(leftover "http.server $port")" ] && ok || bad "網址有問題時，不該把服務啟動起來"

# 沒有 lsof：PATH 裡只放需要的工具，不放 lsof。
mkdir -p "$tmp/nolsof"
for tool in python3 curl ps tr sleep sed tail sort awk bash grep head cat; do
  src=$(command -v "$tool") && ln -sf "$src" "$tmp/nolsof/$tool"
done
saved_path=$PATH
PATH="$tmp/nolsof"
port=$(serve_free_port)
expect_start_fails "找不到 lsof" "找不到 lsof" "http://127.0.0.1:${port}/page.html" python3 -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/site"
PATH=$saved_path
[ -z "$(leftover "http.server $port")" ] && ok || bad "找不到 lsof 失敗之後，服務還在"

# lsof 查不到任何聆聽的程式：不能當成沒事。假的 lsof 什麼都不印、結束碼 0。
mkdir -p "$tmp/fakelsof"; printf '#!/bin/sh\nexit 0\n' > "$tmp/fakelsof/lsof"; chmod +x "$tmp/fakelsof/lsof"
port=$(serve_free_port)
PATH="$tmp/fakelsof:$saved_path"
expect_start_fails "lsof 查不到聆聽的程式" "查不到" "http://127.0.0.1:${port}/page.html" python3 -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/site"
PATH=$saved_path

# ---------------------------------------------------------------- 三、結束整個程序群組
sleep 300 & bystander_pid=$!   # 與服務無關的程序：serve_stop 不能動到它

port=$(serve_free_port)
cpid="$tmp/child.pid"; marker="$tmp/term.marker"
if ! serve_start "http://127.0.0.1:${port}/page.html" "$log" bash "$tmp/fakeservice.sh" "$port" "$tmp/site" "$cpid" "$marker" 2>"$err"; then
  bad "假服務啟動不了：$(cat "$err")"
elif ! wait_for_file "$cpid"; then bad "忽略 TERM 的子程序沒有起來"
else
  child=$(cat "$cpid")
  alive "$child" && ok || bad "停止之前，忽略 TERM 的子程序應該活著"
  serve_stop
  if alive "$child"; then bad "serve_stop 之後，忽略 TERM 的子程序還活著（PID ${child}）"; kill -KILL "$child" 2>/dev/null; else ok; fi
  [ -s "$marker" ] && ok || bad "serve_stop 沒有把 TERM 送給子程序"
  if up "$port"; then bad "serve_stop 之後連接埠還在回應"; else ok; fi
fi
alive "$bystander_pid" && ok || bad "serve_stop 動到了不相干的程序"

# 服務本身先被殺掉，子程序變成孤兒：還是要收得掉。
port=$(serve_free_port); rm -f "$cpid" "$marker"
if ! serve_start "http://127.0.0.1:${port}/page.html" "$log" bash "$tmp/fakeservice.sh" "$port" "$tmp/site" "$cpid" "$marker" 2>"$err"; then
  bad "假服務（孤兒情境）啟動不了：$(cat "$err")"
elif ! wait_for_file "$cpid"; then bad "忽略 TERM 的子程序沒有起來（孤兒情境）"
else
  child=$(cat "$cpid")
  { kill -KILL "$SERVE_PID"; wait "$SERVE_PID"; } 2>/dev/null
  alive "$child" && ok || bad "服務被殺掉之後，忽略 TERM 的子程序應該還活著"
  serve_stop
  if alive "$child"; then bad "服務先結束、子程序變成孤兒之後，serve_stop 沒有收掉它（PID ${child}）"; kill -KILL "$child" 2>/dev/null; else ok; fi
fi

serve_stop; rc=$?
[ "$rc" -eq 0 ] && ok || bad "沒有服務時呼叫 serve_stop 應該什麼都不做、結束碼 0"

printf 'serve.sh 自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
