#!/usr/bin/env bash
# 反向檢查工具 mutate.py 的自我測試：確認四種結果都判得對、不會動到專案的檔案，
# 而且同一個檔案一次只讓一個反向檢查執行。修改 mutate.py 之後必須執行。
set -u

here="$(cd "$(dirname "$0")" && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mutate-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
# 讓被測的工具把暫存副本放在這次測試自己的資料夾裡，不與真正的反向檢查共用位置。
export TMPDIR="$tmp/scratch"
mkdir -p "$TMPDIR" "$tmp/repo" && cd "$tmp/repo" || exit 1
git init -q -b main

pass=0; failed=0
ok()  { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); printf '  不符  %s\n' "$1"; printf '%s\n' "${out:-}" | sed 's/^/        /' | head -n 8; }

mutate() { python3 "$here/mutate.py" "$@" 2>&1; }

expect_line() {  # expect_line <情境說明> <輸出裡必須有的文字>
  if printf '%s\n' "$out" | grep -qF -- "$2"; then ok; else bad "$1"; fi
}
expect_code() {  # expect_code <情境說明> <預期的結束碼>
  if [ "$code" -eq "$2" ]; then ok; else bad "$1（實際結束碼 ${code}）"; fi
}

# 被檢查的小程式：把兩個數字相加。
cat > add.sh <<'SH'
#!/bin/sh
# 示範用的小程式
echo $(($1 + $2))
SH
# 它的測試：只檢查 1 + 2。算錯時印出「不符」；小程式自己執行失敗時直接以 3 結束，什麼都不印。
cat > add.test.sh <<'SH'
#!/bin/sh
[ -z "${SLOW:-}" ] || sleep "$SLOW"
result=$(sh add.sh 1 2) || exit 3
[ "$result" = 3 ] || { echo "不符  1 + 2 應該是 3，實際是 $result"; exit 1; }
SH
before=$(cksum < add.sh)

spec() {  # spec <檔名> <mutations 的 JSON 陣列>
  printf '{"source": "add.sh", "copy": ["add.test.sh"], "test": ["sh", "add.test.sh"], "failure_marker": "不符", "mutations": %s}\n' "$2" > "$1"
}
CAUGHT='{"name": "加號改成減號", "replace": [["$1 + $2", "$1 - $2"]]}'
MISSED='{"name": "只改了註解", "replace": [["# 示範用的小程式", "# 改過的註解"]]}'
CRASH='{"name": "程式直接結束", "replace": [["echo $(($1 + $2))", "exit 7"]]}'
STALE='{"name": "清單裡的片段已經不存在", "replace": [["這段文字不在檔案裡", "x"]]}'

# --- 四種結果
spec all.json "[$CAUGHT, $MISSED, $CRASH, $STALE]"
out=$(mutate all.json); code=$?
expect_line "算錯而且測試回報了：抓到"            "抓到  加號改成減號"
expect_line "改了測試沒檢查的地方：沒抓到"        "沒抓到  只改了註解"
expect_line "測試沒有正常回報失敗：當掉"          "當掉  程式直接結束"
expect_line "清單的片段找不到：無法套用"          "無法套用  清單裡的片段已經不存在"
expect_line "總結只把「抓到」算進去"              "4 處改壞，測試抓到 1 處"
expect_code "有任何一處不是「抓到」時，結束碼是 1" 1

spec good.json "[$CAUGHT]"
out=$(mutate good.json); code=$?
expect_code "全部抓到時，結束碼是 0" 0

out=$(mutate all.json --only 註解); code=$?
expect_line "--only 只跑名稱符合的項目" "1 處改壞，測試抓到 0 處"

# --- 還沒改壞就沒通過的測試，不能拿來做反向檢查
printf '{"source": "add.sh", "copy": ["add.test.sh"], "test": ["sh", "-c", "echo 不符; exit 1"], "failure_marker": "不符", "mutations": [%s]}\n' "$CAUGHT" > broken.json
out=$(mutate broken.json); code=$?
expect_line "測試本來就沒通過時，拒絕執行" "還沒改壞任何東西"
expect_code "測試本來就沒通過時，結束碼是 2" 2

# --- 不動專案的檔案，也不留下暫存副本
if [ "$(cksum < add.sh)" = "$before" ]; then ok; else out=""; bad "專案裡的檔案被改動了"; fi
if [ -z "$(ls "$TMPDIR")" ]; then ok; else out=$(ls "$TMPDIR"); bad "跑完之後還留著暫存副本"; fi

# --- 同一個檔案一次只讓一個反向檢查執行
SLOW=3 python3 "$here/mutate.py" good.json > first.log 2>&1 &
first=$!
sleep 1
out=$(mutate good.json); code=$?
expect_line "另一個反向檢查正在跑同一個檔案時，拒絕執行" "另一個反向檢查正在"
expect_code "被拒絕時結束碼是 2" 2
# 暫存位置從工具自己的輸出取得，不在測試裡抄一次它的雜湊公式：公式改了，測試不會跟著空轉。
base=$(printf '%s\n' "$out" | sed -n 's/.*暫存位置 \(.*\)）。等它跑完再試。.*/\1/p')
# 取到的要是測試自己的暫存資料夾底下、名字以 mutate- 開頭的位置（路徑寫法可能多一個斜線，所以比對實體路徑）。
case "$(basename "$base")" in mutate-*) pre=ok ;; *) pre= ;; esac
if [ -n "$pre" ] && [ "$(cd "$(dirname "$base")" && pwd -P)" = "$(cd "$TMPDIR" && pwd -P)" ]; then ok
else bad "從輸出取不到暫存位置：「${base}」"; fi
wait "$first"; code=$?
out=$(cat first.log)
expect_code "先開始的那一個不受影響，照常完成" 0

# --- 上一次沒收乾淨留下的暫存位置，擁有者已經不在：直接接手，並把殘留的東西清掉
# 埋一個擁有者已經結束的位置，裡面放一個殘留的檔案。接手成功才會以 0 結束；沒接手的話，
# 工具會拒絕執行（結束碼 2）。
# 「殘留的東西有清掉」要在執行途中看：跑完之後工具本來就會把整個暫存位置收掉，
# 那時候看不出接手有沒有清。所以讓測試指令停 3 秒，趁它還在跑的時候檢查：
# 暫存位置在、殘留的檔案不在，而且擁有者記的是這個新執行的行程。
# 取不到暫存位置（base 是空的）時什麼都不能埋：路徑會變成 /owner.pid、/leftover，寫到根目錄去。
if [ -z "$base" ]; then
  out=""; bad "取不到暫存位置，沒辦法測接手"
else
  if [ -d "$base" ]; then out="$base"; bad "第一個反向檢查結束之後，暫存位置還在"; fi
  mkdir -p "$base"; sh -c 'echo $$' > "$base/owner.pid"; echo 殘留 > "$base/leftover"
  SLOW=3 python3 "$here/mutate.py" good.json > takeover.log 2>&1 &
  second=$!
  # 固定等 1 秒的話，機器忙時 python 還沒開始接手，測試會隨機失敗。改成每 0.1 秒看一次，條件成立就往下，
  # 最多等 5 秒。接手之後暫存位置會一直在到測試指令（停 3 秒）跑完，所以條件一成立就看得到，不會漏看。
  for _ in $(seq 1 50); do
    if [ -d "$base" ] && [ ! -e "$base/leftover" ] && [ "$(cat "$base/owner.pid" 2>/dev/null)" = "$second" ]; then break; fi
    sleep 0.1
  done
  if [ -d "$base" ] && [ ! -e "$base/leftover" ] && [ "$(cat "$base/owner.pid" 2>/dev/null)" = "$second" ]; then ok
  else out=$(ls -A "$base" 2>&1; cat "$base/owner.pid" 2>&1); bad "接手之後（執行途中），殘留的東西還在，或擁有者不是新的執行"; fi
  wait "$second"; code=$?
  out=$(cat takeover.log)
  expect_code "留下來的暫存位置沒有人在用時，直接接手" 0
fi

# --- 位置不同、或檔案不同的反向檢查同時執行：互不干擾
# 測試指令會停 2 秒，五個執行的時間因此一定重疊；五個都要照常完成，不能有任何一個被擋下。
#   a、b  同一個版本庫的兩個 worktree（真的用 git worktree add 建立），對同名的檔案
#   c     同一個版本庫，對另一個檔案
#   d、e  位置與檔名用冒號拼起來會一樣的兩組：/…/r 與 d:f.sh，/…/r:d 與 f.sh
git config user.email test@example.com; git config user.name test; git config commit.gpgsign false
git add add.sh add.test.sh good.json && git commit -q -m init || exit 1
git worktree add -q -b second "$tmp/wt2" || exit 1
cp add.sh add2.sh
sed 's/add\.sh/add2.sh/g' add.test.sh > add2.test.sh
sed -e 's/add\.sh/add2.sh/g' -e 's/add\.test\.sh/add2.test.sh/g' good.json > good2.json
mkproj() {  # mkproj <資料夾> <小程式的檔名>：建立一個小版本庫，有小程式、它的測試與反向檢查清單
  mkdir -p "$1" && git -C "$1" init -q -b main || exit 1
  cp add.sh "$1/$2"
  cat > "$1/t.test.sh" <<'SH'
[ -z "${SLOW:-}" ] || sleep "$SLOW"
result=$(sh "$PROG" 1 2) || exit 3
[ "$result" = 3 ] || { echo "不符  1 + 2 應該是 3，實際是 $result"; exit 1; }
SH
  printf '{"source": "%s", "copy": ["t.test.sh"], "test": ["sh", "t.test.sh"], "failure_marker": "不符", "mutations": [%s]}\n' "$2" "$CAUGHT" > "$1/s.json"
}
mkproj "$tmp/c/r" "d:f.sh"
mkproj "$tmp/c/r:d" "f.sh"
SLOW=2 python3 "$here/mutate.py" good.json > a.log 2>&1 &
pa=$!
( cd "$tmp/wt2" && SLOW=2 python3 "$here/mutate.py" good.json > b.log 2>&1 ) &
pb=$!
SLOW=2 python3 "$here/mutate.py" good2.json > c.log 2>&1 &
pc=$!
( cd "$tmp/c/r" && PROG='d:f.sh' SLOW=2 python3 "$here/mutate.py" s.json > d.log 2>&1 ) &
pd=$!
( cd "$tmp/c/r:d" && PROG='f.sh' SLOW=2 python3 "$here/mutate.py" s.json > e.log 2>&1 ) &
pe=$!
finished() {  # finished <行程> <情境說明> <記錄檔>
  wait "$1"; code=$?; out=$(cat "$3")
  expect_code "$2：照常完成" 0
  expect_line "$2：真的做完了反向檢查，不是被擋下" "1 處改壞，測試抓到 1 處"
}
finished "$pa" "兩個 worktree 同時對同名檔案反向檢查，主資料夾這一個" a.log
finished "$pb" "兩個 worktree 同時對同名檔案反向檢查，連結的 worktree 這一個" "$tmp/wt2/b.log"
finished "$pc" "同一個版本庫同時對兩個不同的檔案反向檢查，第二個檔案" c.log
finished "$pd" "位置加檔名用冒號拼起來一樣的兩組，第一組" "$tmp/c/r/d.log"
finished "$pe" "位置加檔名用冒號拼起來一樣的兩組，第二組" "$tmp/c/r:d/e.log"
if [ -z "$(ls "$TMPDIR")" ]; then ok; else out=$(ls "$TMPDIR"); bad "同時執行的反向檢查跑完之後還留著暫存副本"; fi

printf '反向檢查工具自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
