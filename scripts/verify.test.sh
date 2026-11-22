#!/usr/bin/env bash
# 檢查 verify.sh 的守衛「真的會抓到違規」：在暫存的版本庫裡故意放入違規，預期 verify.sh 失敗。
# 修改 verify.sh 之後必須執行。檢查若在程式寫錯時不會失敗，就等於沒有檢查。
set -u

here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/verify-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
pass=0; failed=0

fresh() {
  rm -rf "$tmp/repo"
  mkdir -p "$tmp/repo/scripts" "$tmp/repo/.claude/hooks"
  cd "$tmp/repo" || exit 1
  git init -q -b main
  cp "$here/scripts/verify.sh" scripts/
  cp "$here/.claude/settings.json" .claude/
  cp "$here/.claude/hooks/mr-gate.sh" "$here/.claude/hooks/mr-gate.test.sh" .claude/hooks/
  cp "$here/.gitignore" .gitignore
}

# 一個假的 git：遇到 grep 子指令就回報錯誤，其餘原樣交給真的 git。用來模擬「搜尋本身出錯」。
mkdir -p "$tmp/bin"
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = grep ] && { echo "模擬的搜尋錯誤" >&2; exit 2; }; done\nexec "%s" "$@"\n' \
  "$(command -v git)" > "$tmp/bin/git"
chmod +x "$tmp/bin/git"
verify_path=$PATH

expect() {  # expect <pass|fail> <情境說明>
  local code
  PATH=$verify_path VERIFY_SKIP_GATE_TEST=1 bash scripts/verify.sh >/dev/null 2>&1; code=$?
  if { [ "$1" = pass ] && [ "$code" -eq 0 ]; } || { [ "$1" = fail ] && [ "$code" -ne 0 ]; }; then
    pass=$((pass + 1))
  else failed=$((failed + 1)); printf '  不符  %s：預期 %s，實際結束碼 %s\n' "$2" "$1" "$code"; fi
}

fresh
expect pass "乾淨的版本庫應該通過"

fresh; echo "X=1" > .env; git add -f .env
expect fail ".env 被加入版本庫"

fresh; echo "X=1" > .env
expect pass ".env 存在但被 .gitignore 擋住，應該通過"

fresh; mkdir -p data; echo x > data/stockwatch.db; git add -f data/stockwatch.db
expect fail "資料庫被加入版本庫"

# 金鑰字串在執行時才組出來，避免這支測試檔本身被掃描到。
fresh; printf 'ALPACA_API_%s=%s\n' KEY PKTESTTESTTEST1234 > notes.txt
expect fail "環境變數式的金鑰寫在檔案裡"

fresh; printf 'FINNHUB_%s = "%s"\n' TOKEN abcdefghij0123456789 > settings.py
expect fail "金鑰寫死在常數裡"

fresh; printf 'ALPACA_API_KEY=\nFINNHUB_API_KEY=\n' > .env.example
expect pass ".env.example 裡的空白欄位應該通過"

fresh; mkdir -p src/stockwatch/engine; echo "import alpaca" > src/stockwatch/engine/x.py
expect fail "廠商名稱出現在 providers/ 以外"

fresh; mkdir -p src/stockwatch/providers; echo "import alpaca" > src/stockwatch/providers/a.py
expect pass "廠商名稱在 providers/ 裡應該通過"

fresh; mkdir -p src/stockwatch/providers; echo "client.submit_order(x)" > src/stockwatch/providers/a.py
expect fail "下單相關程式碼（即使在 providers/ 裡）"

fresh; echo '{"hooks":{}}' > .claude/settings.json
expect fail "關卡被從設定檔拿掉"

fresh; echo '{ 壞掉的 json' > .claude/settings.json
expect fail "設定檔格式壞掉"

# 違規的寫法在執行時才組出來，避免這支測試檔本身被掃描到。
fresh; printf 'name=x; echo "$%s%s"\n' name '（說明）' > tool.sh
expect fail "Shell 腳本裡變數名後面直接接中文字"

fresh; printf 'name=x; echo "${%s}%s"\n' name '（說明）' > tool.sh
expect pass "變數名用大括號包住再接中文字，應該通過"

# 檢查本身出錯時不能當成「沒有違規」。
fresh; echo x > a.txt; git add a.txt; printf 'garbage' > .git/index
expect fail "列不出版本庫的檔案時（索引損壞），檢查要算失敗"

fresh; verify_path="$tmp/bin:$PATH"
expect fail "搜尋指令本身出錯時，檢查要算失敗"
verify_path=$PATH

printf 'verify.sh 守衛測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
