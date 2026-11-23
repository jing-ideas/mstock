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

# 一個假的 git：只有在搜尋（grep 子指令）的參數裡含有 FAKE_GIT_FAIL 指定的文字時回報錯誤，
# 其餘原樣交給真的 git。用來讓「某一項搜尋本身出錯」，而且一次只弄壞一項。
mkdir -p "$tmp/bin"
real_git=$(command -v git)
cat > "$tmp/bin/git" <<EOF
#!/bin/sh
if [ -n "\${FAKE_GIT_FAIL:-}" ]; then
  case " \$* " in *" grep "*)
    for a in "\$@"; do
      case "\$a" in *"\$FAKE_GIT_FAIL"*) echo "模擬的搜尋錯誤" >&2; exit 2 ;; esac
    done ;;
  esac
fi
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/bin/git"
verify_path=$PATH
fake_fail=""

run_verify() { PATH=$verify_path FAKE_GIT_FAIL=$fake_fail VERIFY_SKIP_GATE_TEST=1 bash scripts/verify.sh 2>&1; }

# 預期失敗的情境一律要指定「理由」：基線檢查印出的失敗項目必須包含這段文字。
# 只看結束碼不夠：別的檢查碰巧也失敗時，原本要測的那一項壞了也看不出來。
expect() {  # expect <pass|fail> <情境說明> [理由]
  local code out why=""
  out=$(run_verify); code=$?
  if [ "$1" = pass ]; then
    [ "$code" -eq 0 ] || why="預期 pass，實際結束碼 ${code}"
  elif [ -z "${3:-}" ]; then why="這個情境沒有指定失敗的理由"
  elif [ "$code" -eq 0 ]; then why="預期 fail，實際結束碼 0"
  elif ! printf '%s\n' "$out" | grep -F -- "失敗" | grep -qF -- "$3"; then why="失敗了，但理由不是「${3}」"
  fi
  if [ -z "$why" ]; then pass=$((pass + 1))
  else failed=$((failed + 1)); printf '  不符  %s：%s\n' "$2" "$why"; fi
}

fresh
expect pass "乾淨的版本庫應該通過"

fresh; echo "X=1" > .env; git add -f .env
expect fail ".env 被加入版本庫" ".env 檔會進版本庫"

fresh; echo "X=1" > .env
expect pass ".env 存在但被 .gitignore 擋住，應該通過"

fresh; mkdir -p data; echo x > data/stockwatch.db; git add -f data/stockwatch.db
expect fail "資料庫被加入版本庫" "底下的檔案會進版本庫"

fresh; mkdir -p src/data; echo x > src/data/stockwatch.db; git add -f src/data/stockwatch.db
expect fail "子資料夾裡的 data/ 被加入版本庫" "底下的檔案會進版本庫"

fresh; mkdir -p src/data notebooks/logs; echo x > src/data/stockwatch.db; echo x > notebooks/logs/run.log
expect pass "子資料夾裡的 data/ 與 logs/ 存在但被 .gitignore 擋住，應該通過"

# 金鑰字串在執行時才組出來，避免這支測試檔本身被掃描到。
fresh; printf 'ALPACA_API_%s=%s\n' KEY PKTESTTESTTEST1234 > notes.txt
expect fail "環境變數式的金鑰寫在檔案裡" "疑似有金鑰"

fresh; printf 'FINNHUB_%s = "%s"\n' TOKEN abcdefghij0123456789 > settings.py
expect fail "金鑰寫死在常數裡" "疑似有金鑰"

# 找到金鑰時只能指出位置，不能把金鑰印出來：基線檢查的輸出會進執行紀錄。
fresh; printf 'ALPACA_API_%s=%s\n' KEY PKTESTTESTTEST1234 > notes.txt
out=$(run_verify)
if printf '%s' "$out" | grep -qF "PKTESTTESTTEST1234"; then
  failed=$((failed + 1)); echo "  不符  找到金鑰時不能把金鑰印出來：輸出裡出現了金鑰"
elif ! printf '%s' "$out" | grep -qF "notes.txt:1"; then
  failed=$((failed + 1)); echo "  不符  找到金鑰時要指出檔案與行號：輸出裡沒有 notes.txt:1"
else pass=$((pass + 1)); fi

fresh; printf 'ALPACA_API_KEY=\nFINNHUB_API_KEY=\n' > .env.example
expect pass ".env.example 裡的空白欄位應該通過"

fresh; mkdir -p src/stockwatch/engine; echo "import alpaca" > src/stockwatch/engine/x.py
expect fail "廠商名稱出現在 providers/ 以外" "廠商名稱出現在 providers/ 以外"

fresh; mkdir -p src/stockwatch/providers; echo "import alpaca" > src/stockwatch/providers/a.py
expect pass "廠商名稱在 providers/ 裡應該通過"

fresh; mkdir -p src/stockwatch/providers; echo "client.submit_order(x)" > src/stockwatch/providers/a.py
expect fail "下單相關程式碼（即使在 providers/ 裡）" "下單相關程式碼"

fresh; echo '{"hooks":{}}' > .claude/settings.json
expect fail "關卡被從設定檔拿掉" "沒有掛上 mr-gate.sh"

fresh; echo '{ 壞掉的 json' > .claude/settings.json
expect fail "設定檔格式壞掉" "沒有掛上 mr-gate.sh"

# 違規的寫法在執行時才組出來，避免這支測試檔本身被掃描到。
fresh; printf 'name=x; echo "$%s%s"\n' name '（說明）' > tool.sh
expect fail "Shell 腳本裡變數名後面直接接中文字" "變數名後面直接接了中文字"

fresh; printf 'name=x; echo "${%s}%s"\n' name '（說明）' > tool.sh
expect pass "變數名用大括號包住再接中文字，應該通過"

fresh; printf 'NOTE="$%s%s"\n' name '（說明）' > .claude/mr.conf
expect fail "關卡的設定檔裡變數名後面直接接中文字" "變數名後面直接接了中文字"

# 檢查本身出錯時不能當成「沒有違規」。
fresh; echo x > a.txt; git add a.txt; printf 'garbage' > .git/index
expect fail "列不出版本庫的檔案時（索引損壞），檢查要算失敗" "無法列出版本庫的檔案"

fresh; verify_path="$tmp/bin:$PATH"
expect pass "假的 git 沒有被要求出錯時，檢查照常通過"
fake_fail="mr.conf"
expect fail "Shell 寫法的搜尋本身出錯時，檢查要算失敗" "Shell 腳本檢查本身執行失敗"
fake_fail=".example"
expect fail "金鑰的搜尋本身出錯時，檢查要算失敗" "金鑰掃描本身執行失敗"
fake_fail=""; verify_path=$PATH

printf 'verify.sh 守衛測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
