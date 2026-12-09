#!/usr/bin/env bash
# 檢查 verify.sh 的守衛「真的會抓到違規」：在暫存的版本庫裡故意放入違規，預期 verify.sh 失敗。
# 修改 verify.sh 之後必須執行。檢查若在程式寫錯時不會失敗，就等於沒有檢查。
set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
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
  # 這個專案一定有 src/ 與 pyproject.toml；缺了就是失敗（有專門的情境測）。
  mkdir -p src/stockwatch; : > src/stockwatch/__init__.py
  printf '[project]\nname = "x"\n' > pyproject.toml
}

# 假的工具，放在 PATH 最前面，其餘原樣交給真的：
# - git：只有在搜尋（grep 子指令）的參數裡含有 FAKE_GIT_FAIL 指定的文字時回報錯誤。
# - grep：參數裡含有 FAKE_GREP_FAIL 指定的文字時回報錯誤（結束碼 2）。
# - uv：成功，除非參數裡含有 FAKE_UV_FAIL 指定的文字。暫存的版本庫裡沒有真的 ruff 與 pytest 可跑，
#   而真的 uv 會去連網安裝，所以換成替身；專案自己的 ruff 與 pytest 由真正的 verify.sh 執行驗證。
# 用來讓「某一項檢查本身出錯」，而且一次只弄壞一項。
mkdir -p "$tmp/bin"
real_git=$(command -v git)
real_grep=$(command -v grep)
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
cat > "$tmp/bin/grep" <<EOF
#!/bin/sh
if [ -n "\${FAKE_GREP_FAIL:-}" ]; then
  for a in "\$@"; do
    case "\$a" in *"\$FAKE_GREP_FAIL"*) echo "模擬的 grep 錯誤" >&2; exit 2 ;; esac
  done
fi
exec "$real_grep" "\$@"
EOF
cat > "$tmp/bin/uv" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_UV_FAIL:-}" ]; then
  case " $* " in *"$FAKE_UV_FAIL"*) echo "模擬的 uv 失敗" >&2; exit 1 ;; esac
fi
case " $* " in *" pytest "*) echo "3 passed in 0.01s" ;; esac
exit 0
EOF
chmod +x "$tmp/bin/git" "$tmp/bin/grep" "$tmp/bin/uv"
default_path="$tmp/bin:$PATH"
verify_path=$default_path
fake_fail=""; fake_grep_fail=""; fake_uv_fail=""

skip_gate=1   # 預設略過關卡自我測試（它很慢，而且測試的是別的東西）；測「關卡自我測試」本身的情境才改成 0
fake_tmpdir=""   # 不是空字串時，用它當 TMPDIR（例如指到不存在的位置，讓 mktemp 失敗）
fake_cdpath=""   # 不是空字串時，把它匯出成 CDPATH
run_verify() {
  env PATH="$verify_path" FAKE_GIT_FAIL="$fake_fail" FAKE_GREP_FAIL="$fake_grep_fail" FAKE_UV_FAIL="$fake_uv_fail" \
    VERIFY_SKIP_GATE_TEST="$skip_gate" ${fake_tmpdir:+TMPDIR="$fake_tmpdir"} ${fake_cdpath:+CDPATH="$fake_cdpath"} \
    bash scripts/verify.sh 2>&1
}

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
fake_fail=""; verify_path=$default_path

# 路徑含中文或引號：git 預設會把這種路徑加上引號與跳脫字元輸出，比對不到，被 git add -f 的檔案就漏過去。
fresh; mkdir -p data; echo x > "data/資料.db"; git add -f "data/資料.db"
expect fail "中文路徑的資料庫被加入版本庫" "底下的檔案會進版本庫"
fresh; echo "X=1" > ".env.中文"; git add -f ".env.中文"
expect fail "中文檔名的 .env 檔被加入版本庫" ".env 檔會進版本庫"
fresh; mkdir -p logs; echo x > 'logs/a"b.log'; git add -f 'logs/a"b.log'
expect fail "路徑裡有引號的執行紀錄被加入版本庫" "底下的檔案會進版本庫"
fresh; mkdir -p "reports/日報"; echo x > "reports/日報/今天.md"
expect pass "中文路徑的報告存在但被 .gitignore 擋住，應該通過"

# 檔名的特殊寫法：換行、.env 的各種變體、資料夾、大小寫。比對是逐筆、看路徑的每一段，不是一行一行的文字比對。
nl=$'\n'
fresh; echo "X=1" > ".env.example${nl}local"; git add -f -- ".env.example${nl}local"
expect fail "檔名是 .env.example 後面接換行再接別的字" ".env 檔會進版本庫"
fresh; echo "X=1" > ".env.prod.env.example"; git add -f -- ".env.prod.env.example"
expect fail "檔名只是結尾像 .env.example 的 .env 變體" ".env 檔會進版本庫"
fresh; mkdir -p .env; echo "X=1" > .env/secret.txt; git add -f -- .env/secret.txt
expect fail ".env/ 資料夾底下的檔案" ".env 檔會進版本庫"
fresh; mkdir -p config/.env.example; echo "X=1" > config/.env.example/secret.txt; git add -f -- config/.env.example/secret.txt
expect fail "資料夾叫 .env.example，裡面的檔案不是範例" ".env 檔會進版本庫"
fresh; echo "X=1" > .ENV; git add -f -- .ENV
expect fail "大寫的 .ENV（macOS 的磁碟不分大小寫）" ".env 檔會進版本庫"
fresh; echo "X=1" > .Env.Local; git add -f -- .Env.Local
expect fail "大小寫混用的 .Env.Local" ".env 檔會進版本庫"
fresh; mkdir -p Data; echo x > Data/x.db; git add -f -- Data/x.db
expect fail "大寫開頭的 Data/ 資料夾" "底下的檔案會進版本庫"
fresh; mkdir -p src/Reports; echo x > src/Reports/a.md; git add -f -- src/Reports/a.md
expect fail "子資料夾裡的 Reports/" "底下的檔案會進版本庫"
fresh; mkdir -p "ok${nl}logs"; echo x > "ok${nl}logs/a.log"; git add -f -- "ok${nl}logs/a.log"
expect pass "資料夾名稱含換行，但沒有哪一段剛好是 logs，不算"
fresh; mkdir -p config; echo "KEY=" > .env.example; echo "KEY=" > config/.env.example; git add -- .env.example config/.env.example
expect pass "根目錄與子資料夾裡的 .env.example 都放行"
fresh; echo x > envfile.txt; echo x > .environment; git add -f -- envfile.txt .environment
expect pass "名稱只是開頭像 env 的檔案，不算"

# 檔名裡的控制字元（跳脫碼、歸位字元）不能原樣印出來，不然會把「失敗」那一行蓋掉。
fresh; esc=$'\033'; cr=$'\r'; echo x > ".env.${esc}[31m紅${cr}字"; git add -f -- ".env.${esc}[31m紅${cr}字"
out=$(run_verify); code=$?
if [ "$code" -eq 0 ]; then failed=$((failed + 1)); echo "  不符  控制字元的檔名：預期 fail，實際結束碼 0"
elif printf '%s' "$out" | LC_ALL=C grep -q "$esc"; then failed=$((failed + 1)); echo "  不符  控制字元的檔名：輸出裡還有跳脫碼"
elif printf '%s' "$out" | LC_ALL=C grep -q "$cr"; then failed=$((failed + 1)); echo "  不符  控制字元的檔名：輸出裡還有歸位字元"
elif ! printf '%s\n' "$out" | grep -qF -- ".env.?[31m紅?字"; then failed=$((failed + 1)); echo "  不符  控制字元的檔名：輸出裡沒有換成問號的路徑"
else pass=$((pass + 1)); fi

# 同一個道理：下單程式碼的檢查是 grep 直接印出路徑（不經過上面的逐筆判斷），路徑裡的控制字元也要換掉。
fresh; esc=$'\033'; mkdir -p src/stockwatch/engine; echo 'client.submit_order(1)' > "src/stockwatch/engine/x${esc}[31mY.py"
out=$(run_verify); code=$?
if [ "$code" -eq 0 ]; then failed=$((failed + 1)); echo "  不符  控制字元的原始碼檔名：預期 fail，實際結束碼 0"
elif printf '%s' "$out" | LC_ALL=C grep -q "$esc"; then failed=$((failed + 1)); echo "  不符  控制字元的原始碼檔名：輸出裡還有跳脫碼"
elif ! printf '%s\n' "$out" | grep -qF -- "x?[31mY.py:1"; then failed=$((failed + 1)); echo "  不符  控制字元的原始碼檔名：輸出裡沒有換成問號的路徑"
else pass=$((pass + 1)); fi

# 列不出檔案清單時，這兩項要印失敗，不能印通過（不然整個機密檢查看起來像是過了）。
check_unlisted() {  # check_unlisted <情境說明>
  local out code
  out=$(run_verify); code=$?
  if [ "$code" -eq 0 ]; then failed=$((failed + 1)); echo "  不符  ${1}：預期 fail，實際結束碼 0"
  elif printf '%s\n' "$out" | grep -qF -- "通過  沒有 .env 檔會進版本庫"; then failed=$((failed + 1)); echo "  不符  ${1}：列不出清單，卻印了「通過  沒有 .env 檔會進版本庫」"
  elif printf '%s\n' "$out" | grep -qF -- "通過  資料庫、執行紀錄、報告不會進版本庫"; then failed=$((failed + 1)); echo "  不符  ${1}：列不出清單，卻印了「通過  資料庫、執行紀錄、報告不會進版本庫」"
  elif ! printf '%s\n' "$out" | grep -F -- "失敗" | grep -qF -- ".env 檔的檢查沒有執行"; then failed=$((failed + 1)); echo "  不符  ${1}：沒有印「.env 檔的檢查沒有執行」"
  elif ! printf '%s\n' "$out" | grep -F -- "失敗" | grep -qF -- "資料庫、執行紀錄、報告的檢查沒有執行"; then failed=$((failed + 1)); echo "  不符  ${1}：沒有印「資料庫、執行紀錄、報告的檢查沒有執行」"
  else pass=$((pass + 1)); fi
}
fresh; echo x > a.txt; git add a.txt; printf 'garbage' > .git/index
check_unlisted "索引損壞，列不出版本庫的檔案"
fresh; fake_tmpdir="$tmp/不存在的暫存位置"
check_unlisted "建不出暫存資料夾"
fake_tmpdir=""

# 下單程式碼的檢查只能印出「檔案:行號」，不能印出那一行原始碼（同一行可能有金鑰）。
fresh; mkdir -p src/stockwatch/engine; printf 'client.submit_order(%s)\n' "SUPERSECRETVALUE9876" > src/stockwatch/engine/x.py
out=$(run_verify); code=$?
if [ "$code" -eq 0 ]; then failed=$((failed + 1)); echo "  不符  下單程式碼：預期 fail，實際結束碼 0"
elif printf '%s' "$out" | grep -qF "SUPERSECRETVALUE9876"; then failed=$((failed + 1)); echo "  不符  下單程式碼：輸出裡出現了那一行的內容"
elif ! printf '%s' "$out" | grep -qF "src/stockwatch/engine/x.py:1"; then failed=$((failed + 1)); echo "  不符  下單程式碼：輸出裡沒有 src/stockwatch/engine/x.py:1"
else pass=$((pass + 1)); fi

# 環境裡匯出了 CDPATH：相對路徑的 cd 不能因此跑到別的資料夾（那裡有同名的 scripts/）。
fresh; mkdir -p "$tmp/bait/scripts"; fake_cdpath="$tmp/bait"
expect pass "環境裡匯出了 CDPATH"
fake_cdpath=""; rm -rf "$tmp/bait"

# 前提不成立時要失敗，不能安靜地略過。這個專案一定有 git 版本庫、src/、pyproject.toml。
fresh; rm -rf .git
expect fail "不在 git 版本庫裡（Shell 腳本檢查）" "Shell 腳本檢查：這裡不是 git 版本庫"
expect fail "不在 git 版本庫裡（機密檢查）" "機密檢查：這裡不是 git 版本庫"
fresh; rm -rf src
expect fail "沒有 src/" "找不到 src/ 目錄"
fresh; rm -f pyproject.toml
expect fail "沒有 pyproject.toml" "找不到 pyproject.toml"

# 暫存資料夾建不出來時，列不出檔案，不能當成沒有違規。
fresh; fake_tmpdir="$tmp/不存在的暫存位置"
expect fail "建不出暫存資料夾" "無法建立暫存資料夾"
fake_tmpdir=""

# 檢查本身出錯時不能當成沒有違規（grep、uv）。
fresh; fake_grep_fail="submit_order"
expect fail "下單程式碼的搜尋本身出錯" "下單程式碼檢查本身執行失敗"
fake_grep_fail="finnhub"
expect fail "廠商名稱的搜尋本身出錯" "廠商名稱檢查本身執行失敗"
fake_grep_fail=""
# 第二段過濾（排除 providers/ 底下的）也是 grep，出錯時不能當成「全都在 providers/ 裡」。
fresh; mkdir -p src/stockwatch/providers; echo "import finnhub" > src/stockwatch/providers/a.py
fake_grep_fail="/providers/"
expect fail "廠商名稱的第二段過濾本身出錯" "廠商名稱的第二段過濾本身執行失敗"
fake_grep_fail=""
expect pass "第二段過濾沒有出錯時，廠商名稱在 providers/ 裡就通過"
fake_uv_fail="ruff check"; expect fail "ruff 靜態檢查沒有通過" "ruff 靜態檢查"
fake_uv_fail="ruff format"; expect fail "程式碼格式沒有通過" "程式碼格式"
fake_uv_fail="pytest"; expect fail "pytest 沒有通過" "測試沒有全部通過"
fake_uv_fail=""
expect pass "沒有要求出錯時，替身的 uv 讓 ruff 與 pytest 都通過"

# 關卡自我測試本身：不略過時，缺檔、失敗都要算失敗；只有明確要求略過才略過，而且要印出「略過」。
skip_gate=0
fresh; rm -f .claude/hooks/mr-gate.test.sh
expect fail "關卡自我測試不見了（沒有要求略過）" "找不到關卡自我測試"

fresh; printf '#!/bin/sh\necho "替身的關卡自我測試：失敗"\nexit 1\n' > .claude/hooks/mr-gate.test.sh
expect fail "關卡自我測試沒有通過" "關卡自我測試沒有通過"

fresh; printf '#!/bin/sh\necho "替身的關卡自我測試：197 項通過，0 項不符"\nexit 0\n' > .claude/hooks/mr-gate.test.sh
expect pass "關卡自我測試通過"
out=$(run_verify)
if printf '%s\n' "$out" | grep -qF "替身的關卡自我測試：197 項通過"; then pass=$((pass + 1))
else failed=$((failed + 1)); echo "  不符  關卡自我測試通過時，基線檢查應該印出它的最後一行"; fi

skip_gate=1
fresh; rm -f .claude/hooks/mr-gate.test.sh
out=$(run_verify); code=$?
if [ "$code" -ne 0 ]; then failed=$((failed + 1)); echo "  不符  明確要求略過關卡自我測試時，缺檔不該算失敗（結束碼 ${code}）"
elif ! printf '%s\n' "$out" | grep -qF "略過  關卡自我測試"; then failed=$((failed + 1)); echo "  不符  略過關卡自我測試時，要印出「略過  關卡自我測試」"
else pass=$((pass + 1)); fi

printf 'verify.sh 守衛測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
