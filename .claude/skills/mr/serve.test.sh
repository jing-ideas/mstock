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

# 暫存資料夾：後面的清理會用它的路徑去 pkill -f，所以一定要確認它真的建好了、是個資料夾，路徑不是空的。
tmp=$(mktemp -d "${TMPDIR:-/tmp}/serve-test.XXXXXX")
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "不符  建不出暫存資料夾"; echo "serve.sh 自我測試：0 項通過，1 項不符"; exit 1
fi
bystander_pid=""; other_pid=""
cleanup() {
  serve_stop
  [ -z "$other_pid" ] || { kill "$other_pid"; wait "$other_pid"; } 2>/dev/null
  [ -z "$bystander_pid" ] || { kill "$bystander_pid"; wait "$bystander_pid"; } 2>/dev/null
  # serve.sh 壞掉時（例如反向檢查故意弄壞它），服務收不乾淨：最後依這次測試專用的暫存資料夾名稱，
  # 把留下來的程序強制結束。路徑是 mktemp 剛建的，不會誤傷別的程式。
  [ -n "$tmp" ] && [ -d "$tmp" ] && pkill -KILL -f -- "$tmp" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

pass=0; failed=0
ok()  { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); printf '  不符  %s\n' "$1"; }
expect_equal() {  # expect_equal <情境說明> <預期> <實際>
  if [ "$2" = "$3" ]; then ok; else bad "${1}：預期「${2}」，實際「${3}」"; fi
}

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
#     兩個子程序都在設好 trap 之後才寫檔（忽略 TERM 的寫 PID 檔，另一個寫 <標記檔>.ready），測試等到檔案出現才動手。
cat > "$tmp/fakeservice.sh" <<'EOF'
#!/usr/bin/env bash
bash -c 'trap "" TERM; echo $$ > "$1"; while :; do sleep 1; done' _ "$3" &
bash -c 'trap "echo 收到 > \"$1\"; exit 0" TERM; echo ready > "$1.ready"; while :; do sleep 100 & wait $!; done' _ "$4" &
exec python3 -m http.server "$1" --bind 127.0.0.1 --directory "$2"
EOF
# 三、slowterm.sh <連接埠> <資料夾> <標記檔>：收到 TERM 之後要花 0.5 秒才收尾，收尾完才寫標記。
#     用來確認 serve_stop 送出 TERM 之後有等待，不是馬上強制結束。
cat > "$tmp/slowterm.sh" <<'EOF'
#!/usr/bin/env bash
bash -c 'trap "sleep 0.5; echo 收尾完成 > \"$1\"; exit 0" TERM; echo ready > "$1.ready"; while :; do sleep 100 & wait $!; done' _ "$3" &
exec python3 -m http.server "$1" --bind 127.0.0.1 --directory "$2"
EOF
# 四、daemon.sh <連接埠> <資料夾>：啟動的程式自己立刻結束，真正提供服務的是留在背景的孫程序。
cat > "$tmp/daemon.sh" <<'EOF'
#!/usr/bin/env bash
python3 -m http.server "$1" --bind 127.0.0.1 --directory "$2" >/dev/null 2>&1 &
exit 0
EOF
# 五、sigprobe.sh <結果資料夾>：把 SIGPIPE 與 SIGXFSZ 的處理方式變成結束碼寫下來。
#     yes | head -n1：yes 被 SIGPIPE 終止是 141；SIGPIPE 被忽略時 yes 寫入失敗，以 1 結束。
#     超過檔案大小上限：被 SIGXFSZ 終止是 153；被忽略時寫入失敗，以 1 結束。
cat > "$tmp/sigprobe.sh" <<'EOF'
#!/usr/bin/env bash
yes 2>/dev/null | head -n1 >/dev/null; echo "${PIPESTATUS[0]}" > "$1/pipe.status"
( ulimit -f 1; head -c 100000 /dev/zero > "$1/big.bin" 2>/dev/null ) 2>/dev/null; echo "$?" > "$1/xfsz.status"
rm -f "$1/big.bin"
EOF
# 六、sigservice.sh <連接埠> <網頁資料夾> <結果資料夾>：先做上面的探測，再變成網頁伺服器。
cat > "$tmp/sigservice.sh" <<EOF
#!/usr/bin/env bash
bash "$tmp/sigprobe.sh" "\$3"
exec python3 -m http.server "\$1" --bind 127.0.0.1 --directory "\$2"
EOF

up()   { curl -s -o /dev/null --noproxy '*' -m 2 "http://127.0.0.1:$1/page.html"; }   # 這個連接埠有回應
up6()  { curl -s -g -o /dev/null --noproxy '*' -m 2 "http://[::1]:$1/page.html"; }   # ::1 上的這個連接埠有回應
alive() { kill -0 "$1" 2>/dev/null; }
wait_for_file() {  # wait_for_file <檔案>：最多等 5 秒
  local i; for i in $(seq 50); do [ -s "$1" ] && return 0; sleep 0.1; done; return 1
}
# 留在系統上的程序：命令列裡一定要有這次測試專用的暫存資料夾路徑（${tmp}），不然 mutate.py 同時跑好幾份副本時會看到彼此的程序。
leftover() { ps -ww -axo command= | grep -F -- "$tmp" | grep -F -- "$1" | grep -v grep | head -n 1; }
# 啟動一個「別人的」網頁伺服器占住連接埠，等它有回應。
occupy() {  # occupy <連接埠> [綁定的位址]
  python3 -m http.server "$1" --bind "${2:-127.0.0.1}" --directory "$tmp/site" >/dev/null 2>&1 & other_pid=$!
  local i; for i in $(seq 50); do if [ -n "${2:-}" ]; then up6 "$1" && return 0; else up "$1" && return 0; fi; sleep 0.1; done
  return 1
}
release() { [ -z "$other_pid" ] || { kill "$other_pid"; wait "$other_pid"; } 2>/dev/null; other_pid=""; }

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
idle_marker="$tmp/idle-marker"   # 閒置程序的識別字樣：路徑是這次測試專用的，只找得到自己的
port=$(serve_free_port)
occupy "$port" || bad "測試用的別人的服務沒有起來"

expect_start_fails "連接埠被占用，自己的服務綁不上就結束" "服務啟動不了" \
  "http://127.0.0.1:${port}/page.html" python3 -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/site"
expect_start_fails "連接埠被占用，自己的程式活著但沒在聆聽" "不是剛啟動的服務" \
  "http://127.0.0.1:${port}/page.html" bash -c 'while :; do sleep 1; done' _ "$idle_marker"
[ -z "$(leftover "$idle_marker")" ] && ok || bad "失敗之後，自己啟動的閒置程序還在：$(leftover "$idle_marker")"
alive "$other_pid" && up "$port" && ok || bad "失敗的處理不該動到別人的服務"
release

# 啟動的程式自己結束了，只剩留在背景的孫程序：serve_start 要失敗，而且孫程序也要收掉（它還在同一個程序群組裡）。
# 這一項不檢查訊息：孫程序有沒有來得及綁上連接埠是時序問題，serve_start 可能在確認聆聽者之前就發現服務結束了。
port=$(serve_free_port)
expect_start_fails "啟動的程式已經結束，只剩孫程序" "服務啟動不了" \
  "http://127.0.0.1:${port}/page.html" bash "$tmp/daemon.sh" "$port" "$tmp/site"
sleep 0.5
if up "$port"; then bad "失敗之後，留在背景的孫程序還在回應"; else ok; fi
[ -z "$(leftover "http.server $port")" ] && ok || bad "失敗之後，留在背景的孫程序還在：$(leftover "http.server $port")"

# 確認聆聽者時，服務本身已經結束：不論別人的程式是不是在回應，都要失敗，而且訊息要說服務已經結束。
# 直接呼叫 serve_check_listener：占住連接埠的是別人的程式，SERVE_PID 是一個已經結束、也被 wait 收走的程序。
port=$(serve_free_port)
occupy "$port" || bad "測試用的別人的服務沒有起來"
sleep 0 & dead_pid=$!; wait "$dead_pid"
SERVE_PID=$dead_pid
if serve_check_listener "$port" 2>"$err"; then bad "服務已經結束時，確認聆聽者應該失敗"
elif grep -qF -- "已經結束" "$err"; then ok
else bad "服務已經結束時，訊息要說「已經結束」：$(head -c 300 "$err" | tr '\n' ' ')"; fi
SERVE_PID=""
release

# 同一個連接埠上有兩個聆聽者：一個是自己的（127.0.0.1），一個是別人的（::1）。回應的雖然是自己的，
# 但「聆聽的程式全部都是自己的」不成立，要失敗；不能只要有一個是自己的就放行。
port=$(serve_free_port)
if ! occupy "$port" ::1; then bad "預備條件：測試用的 IPv6 占用者（::1）沒有起來"
else
  expect_start_fails "另一個聆聽者在 ::1 上，不是自己的服務" "不是剛啟動的服務" \
    "http://127.0.0.1:${port}/page.html" python3 -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/site"
fi
release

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
elif ! wait_for_file "$cpid" || ! wait_for_file "$marker.ready"; then bad "假服務的子程序沒有起來"
else
  child=$(cat "$cpid")
  alive "$child" && ok || bad "停止之前，忽略 TERM 的子程序應該活著"
  serve_stop
  if alive "$child"; then bad "serve_stop 之後，忽略 TERM 的子程序還活著（PID ${child}）"; kill -KILL "$child" 2>/dev/null; else ok; fi
  [ -s "$marker" ] && ok || bad "serve_stop 沒有把 TERM 送給子程序"
  if up "$port"; then bad "serve_stop 之後連接埠還在回應"; else ok; fi
fi
alive "$bystander_pid" && ok || bad "serve_stop 動到了不相干的程序"

# 送出 TERM 之後要等服務收尾，不是馬上強制結束：子程序收到 TERM 後要 0.5 秒才寫標記。
saved_stop=$SERVE_STOP_SECONDS; SERVE_STOP_SECONDS=3
port=$(serve_free_port); tmarker="$tmp/slow.marker"
if ! serve_start "http://127.0.0.1:${port}/page.html" "$log" bash "$tmp/slowterm.sh" "$port" "$tmp/site" "$tmarker" 2>"$err"; then
  bad "會慢慢收尾的假服務啟動不了：$(cat "$err")"
elif ! wait_for_file "$tmarker.ready"; then bad "會慢慢收尾的子程序沒有起來"
else
  serve_stop
  [ -s "$tmarker" ] && ok || bad "serve_stop 送出 TERM 之後沒有等服務收尾就強制結束了"
fi
SERVE_STOP_SECONDS=$saved_stop

# 服務本身先被殺掉，子程序變成孤兒：還是要收得掉。
port=$(serve_free_port); rm -f "$cpid" "$marker" "$marker.ready"
if ! serve_start "http://127.0.0.1:${port}/page.html" "$log" bash "$tmp/fakeservice.sh" "$port" "$tmp/site" "$cpid" "$marker" 2>"$err"; then
  bad "假服務（孤兒情境）啟動不了：$(cat "$err")"
elif ! wait_for_file "$cpid" || ! wait_for_file "$marker.ready"; then bad "假服務的子程序沒有起來（孤兒情境）"
else
  child=$(cat "$cpid")
  { kill -KILL "$SERVE_PID"; wait "$SERVE_PID"; } 2>/dev/null
  alive "$child" && ok || bad "服務被殺掉之後，忽略 TERM 的子程序應該還活著"
  serve_stop
  if alive "$child"; then bad "服務先結束、子程序變成孤兒之後，serve_stop 沒有收掉它（PID ${child}）"; kill -KILL "$child" 2>/dev/null; else ok; fi
fi

# ---------------------------------------------------------------- 四、服務的行為跟直接執行一樣
# 啟動器是 Python：Python 啟動時把 SIGPIPE、SIGXFSZ 設成忽略，exec 之後服務會繼承。要還原成預設。
port=$(serve_free_port); sigdir="$tmp/sig"; mkdir -p "$sigdir"
if ! serve_start "http://127.0.0.1:${port}/page.html" "$log" bash "$tmp/sigservice.sh" "$port" "$tmp/site" "$sigdir" 2>"$err"; then
  bad "探測訊號處理方式的假服務啟動不了：$(cat "$err")"
else
  expect_equal "經由 serve_start 啟動的服務裡，yes | head -n1 被 SIGPIPE 終止（結束碼 141）" 141 "$(cat "$sigdir/pipe.status" 2>/dev/null)"
  expect_equal "經由 serve_start 啟動的服務裡，超過檔案大小上限被 SIGXFSZ 終止（結束碼 153）" 153 "$(cat "$sigdir/xfsz.status" 2>/dev/null)"
fi
serve_stop

serve_stop; rc=$?
[ "$rc" -eq 0 ] && ok || bad "沒有服務時呼叫 serve_stop 應該什麼都不做、結束碼 0"

printf 'serve.sh 自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
