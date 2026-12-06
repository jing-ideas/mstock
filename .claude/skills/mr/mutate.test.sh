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
wait "$first"; code=$?
out=$(cat first.log)
expect_code "先開始的那一個不受影響，照常完成" 0

# --- 不同位置的兩個版本庫，對同名的檔案同時做反向檢查：互不干擾（兩個 worktree 就是這樣）
# 測試指令會停 2 秒，兩邊的執行時間因此一定重疊；兩個都要照常完成，不能有一個被擋下。
mkdir -p "$tmp/repo2" && cp add.sh add.test.sh good.json "$tmp/repo2/" || exit 1
git -C "$tmp/repo2" init -q -b main
SLOW=2 python3 "$here/mutate.py" good.json > a.log 2>&1 &
first=$!
( cd "$tmp/repo2" && SLOW=2 python3 "$here/mutate.py" good.json > b.log 2>&1 ) &
second=$!
wait "$first"; code=$?; out=$(cat a.log)
expect_code "另一個位置的版本庫同時對同名檔案反向檢查時，第一個照常完成" 0
wait "$second"; code=$?; out=$(cat "$tmp/repo2/b.log")
expect_code "另一個位置的版本庫同時對同名檔案反向檢查時，第二個也照常完成" 0
expect_line "第二個真的做完了反向檢查，不是被擋下" "1 處改壞，測試抓到 1 處"
if [ -z "$(ls "$TMPDIR")" ]; then ok; else out=$(ls "$TMPDIR"); bad "兩個反向檢查跑完之後還留著暫存副本"; fi

# --- 上一次沒收乾淨留下的暫存位置，擁有者已經不在：直接接手
# 暫存位置由版本庫的位置與檔案名稱一起決定（見 mutate.py 的 scratch_base）。
base="$TMPDIR/$(python3 -c 'import hashlib, pathlib; print("mutate-" + hashlib.sha1(f"{pathlib.Path.cwd().resolve()}:add.sh".encode()).hexdigest()[:8])')"
mkdir -p "$base"; sh -c 'echo $$' > "$base/owner.pid"
out=$(mutate good.json); code=$?
expect_code "留下來的暫存位置沒有人在用時，直接接手" 0

printf '反向檢查工具自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
