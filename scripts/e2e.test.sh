#!/usr/bin/env bash
# scripts/e2e.sh 的自我測試：用暫存的案例資料夾，確認它該失敗的時候會失敗、該通過的時候會通過。
# 修改 e2e.sh 之後必須執行。不啟動看板，不連網，也不依賴真正的案例。
# 失敗的情境一律檢查理由的文字，不只看結束碼。
set -u

here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/e2e-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
pass=0; failed=0

cases="$tmp/cases"       # 測試用的案例資料夾
scratch="$tmp/scratch"   # e2e.sh 的暫存位置（TMPDIR）。跑完之後要是空的
record="$tmp/record.txt"
order="$tmp/order.txt"
mkdir -p "$scratch"
export E2E_TEST_RECORD="$record" E2E_TEST_ORDER="$order"

fresh() { rm -rf "$cases" "$record" "$order"; mkdir -p "$cases"; : > "$record"; : > "$order"; }
add() {  # add <檔名> <內容的每一行…>：在案例資料夾裡寫一個案例
  local f=$1; shift
  printf '%s\n' "$@" > "$cases/$f"
}

out=""; code=0
run_e2e() { out=$(TMPDIR="$scratch" bash "$here/scripts/e2e.sh" "$@" 2>&1 </dev/null); code=$?; }

bad() { failed=$((failed + 1)); printf '  不符  %s\n' "$1"; }
good() { pass=$((pass + 1)); }
has()  { printf '%s\n' "$out" | grep -qF -- "$1"; }

# expect <pass|fail> <情境說明> [輸出裡必須有的文字…]
expect() {
  local want=$1 name=$2 why="" needle
  shift 2
  if [ "$want" = pass ]; then [ "$code" -eq 0 ] || why="預期成功，實際結束碼 ${code}"
  else [ "$code" -ne 0 ] || why="預期失敗，實際結束碼 0"; fi
  for needle in "$@"; do
    [ -n "$why" ] || has "$needle" || why="輸出裡沒有「${needle}」"
  done
  if [ -z "$why" ]; then good; else bad "${name}：${why}"; printf '%s\n' "$out" | tail -n 6 | sed 's/^/        /'; fi
}
expect_absent() {  # expect_absent <情境說明> <輸出裡不該有的文字>
  if has "$2"; then bad "${1}：輸出裡不該有「${2}」"; else good; fi
}
expect_equal() {  # expect_equal <情境說明> <預期> <實際>
  if [ "$2" = "$3" ]; then good; else bad "${1}：預期「${2}」，實際「${3}」"; fi
}
last_line() { printf '%s\n' "$out" | tail -n 1; }

# ---------------------------------------------------------------- 沒有案例、資料夾有問題
fresh; run_e2e "$cases"
expect fail "資料夾是空的" "沒有任何 e2e 案例"

fresh; echo "說明" > "$cases/note.txt"; echo "x" > "$cases/old.sh.bak"
mkdir "$cases/sub"; echo "exit 0" > "$cases/sub/inner.sh"
run_e2e "$cases"
expect fail "只有不是 *.sh 的檔案，子資料夾裡的 *.sh 也不算" "沒有任何 e2e 案例"

run_e2e "$tmp/不存在的資料夾"
expect fail "資料夾不存在" "找不到 e2e 案例資料夾" "不存在的資料夾"

fresh; echo "exit 0" > "$tmp/一個檔案.sh"; run_e2e "$tmp/一個檔案.sh"
expect fail "給的是檔案不是資料夾" "找不到 e2e 案例資料夾"

# 參數：多餘的、空字串都要拒絕，不能安靜地忽略或退回預設資料夾。
fresh; add ok.sh 'exit 0'
run_e2e "$cases" "$cases"
expect fail "多給了一個參數" "用法：scripts/e2e.sh" "只能給一個"
expect_absent "多給參數時不會去跑案例" "通過  ok.sh"
run_e2e "$cases" ""
expect fail "第二個參數是空字串" "用法：scripts/e2e.sh"
run_e2e ""
expect fail "案例資料夾的參數是空字串" "用法：scripts/e2e.sh" "空字串"
expect_absent "空字串不會退回預設資料夾" "通過"

# 案例資料夾是符號連結：要找得到裡面的案例。
fresh; add linked.sh 'exit 0'; ln -s "$cases" "$tmp/link-to-cases"
run_e2e "$tmp/link-to-cases"
expect pass "案例資料夾是符號連結" "通過  linked.sh"
rm -f "$tmp/link-to-cases"

# ---------------------------------------------------------------- 通過與失敗
fresh
add a-pass.sh 'echo "甲的輸出標記"'
add c-pass.sh 'echo "丙的輸出標記"'
run_e2e "$cases"
expect pass "兩個都通過" "通過  a-pass.sh" "通過  c-pass.sh"
expect_equal "兩個都通過時最後一行" "e2e：2 個案例全部通過" "$(last_line)"
expect_absent "通過的案例不印它的輸出" "甲的輸出標記"

add b-fail.sh 'echo "乙的輸出標記"' 'exit 3'
run_e2e "$cases"
expect fail "其中一個失敗，整體就失敗" "失敗  b-fail.sh" "結束碼 3" "乙的輸出標記"
expect_equal "有失敗時最後一行" "e2e：3 個案例中有 1 個失敗" "$(last_line)"
expect "fail" "失敗的案例不會讓後面的案例被略過" "通過  c-pass.sh"

fresh
add only-fail.sh 'i=1' 'while [ "$i" -le 30 ]; do printf "line-%02d\n" "$i"; i=$((i + 1)); done' 'exit 1'
run_e2e "$cases"
expect fail "失敗的案例印出最後 20 行" "line-30" "line-11"
expect_absent "不印第 20 行以前的輸出" "line-10"

fresh; add silent-fail.sh 'exit 1'; run_e2e "$cases"
expect fail "失敗而且沒有輸出" "失敗  silent-fail.sh" "沒有任何輸出"

# 案例用 set -e 之類的方式中途失敗，結束碼一樣要被當成失敗。
fresh; add false-inside.sh 'set -e' 'false' 'echo "不該執行到這裡"'; run_e2e "$cases"
expect fail "案例中途失敗" "失敗  false-inside.sh"
expect_absent "案例中途失敗之後不會繼續" "不該執行到這裡"

# ---------------------------------------------------------------- 執行的順序與環境
# 檔名刻意不照字母順序建立，也包含大小寫與數字開頭：順序要固定是 C 的排序（10 在 2 前面，大寫在小寫前面）。
# 大小寫不同的檔名不能只差在大小寫（macOS 預設不分大小寫，會變成同一個檔案）。
fresh
for f in c.sh 2-a.sh a-x.sh B-x.sh 10-b.sh; do add "$f" "echo ${f} >> \"\$E2E_TEST_ORDER\""; done
run_e2e "$cases"
expect pass "順序測試的案例都通過"
expect_equal "案例依檔名排序執行" "10-b.sh 2-a.sh B-x.sh a-x.sh c.sh" "$(tr '\n' ' ' < "$order" | sed 's/ $//')"
: > "$order"
out=$(LC_ALL=en_US.UTF-8 TMPDIR="$scratch" bash "$here/scripts/e2e.sh" "$cases" 2>&1 </dev/null); code=$?
expect_equal "使用者的語系不改變順序" "10-b.sh 2-a.sh B-x.sh a-x.sh c.sh" "$(tr '\n' ' ' < "$order" | sed 's/ $//')"

# 每個案例拿到自己的暫存資料夾：存在、是空的、只有一個參數；案例跑完就被刪掉（失敗的也是）。
fresh
for f in 1-first.sh 2-second.sh 3-third-fails.sh; do
  add "$f" '[ "$#" -eq 1 ] || exit 9' \
    'echo "$1 $(ls -A "$1" | wc -l | tr -d " ") $(pwd -P)" >> "$E2E_TEST_RECORD"' \
    'echo "留下的檔案" > "$1/leftover.txt"'
done
echo 'exit 1' >> "$cases/3-third-fails.sh"
run_e2e "$cases"
expect fail "暫存資料夾測試的案例" "通過  1-first.sh" "通過  2-second.sh" "失敗  3-third-fails.sh"
expect_equal "三個案例各自記錄了一行" "3" "$(wc -l < "$record" | tr -d ' ')"
expect_equal "每個案例拿到的暫存資料夾一開始都是空的" "0 0 0" \
  "$(awk '{print $2}' "$record" | tr '\n' ' ' | sed 's/ $//')"
expect_equal "三個案例的暫存資料夾各不相同" "3" "$(awk '{print $1}' "$record" | sort -u | wc -l | tr -d ' ')"
gone=yes
while read -r dir _; do [ ! -e "$dir" ] || gone="還在：${dir}"; done < "$record"
expect_equal "案例跑完（包含失敗的）之後暫存資料夾被刪掉" yes "$gone"
expect_equal "案例在版本庫根目錄執行" "$(cd "$here" && pwd -P)" "$(awk '{print $3}' "$record" | sort -u)"
expect_equal "e2e.sh 自己不留下暫存檔" "" "$(ls -A "$scratch")"

# ---------------------------------------------------------------- 預設資料夾與相對路徑
# 預設的案例資料夾是 e2e.sh 所在版本庫的 tests/e2e，不是目前所在的資料夾。
mkdir -p "$tmp/repo/scripts" "$tmp/repo/tests/e2e"
cp "$here/scripts/e2e.sh" "$tmp/repo/scripts/e2e.sh"
echo 'pwd -P > "$E2E_TEST_RECORD"' > "$tmp/repo/tests/e2e/default-case.sh"
mkdir -p "$tmp/elsewhere"
out=$(cd "$tmp/elsewhere" && TMPDIR="$scratch" bash "$tmp/repo/scripts/e2e.sh" 2>&1 </dev/null); code=$?
expect pass "不給資料夾時用 e2e.sh 所在版本庫的 tests/e2e" "通過  default-case.sh"
expect_equal "預設資料夾的最後一行" "e2e：1 個案例全部通過" "$(last_line)"
expect_equal "預設資料夾的案例在 e2e.sh 所在的版本庫根目錄執行" "$(cd "$tmp/repo" && pwd -P)" "$(cat "$record")"

fresh; add rel.sh 'exit 0'
out=$(cd "$tmp" && TMPDIR="$scratch" bash "$here/scripts/e2e.sh" cases 2>&1 </dev/null); code=$?
expect pass "資料夾用相對路徑給" "通過  rel.sh"

rm -rf "$tmp/repo/tests/e2e"
out=$(cd "$tmp/elsewhere" && TMPDIR="$scratch" bash "$tmp/repo/scripts/e2e.sh" 2>&1 </dev/null); code=$?
expect fail "預設資料夾不存在" "找不到 e2e 案例資料夾" "tests/e2e"

printf 'e2e.sh 自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
