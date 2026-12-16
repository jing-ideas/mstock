#!/usr/bin/env bash
# scripts/verify-full.sh 的自我測試：在暫存的版本庫裡，把 verify.sh、各個自我測試、e2e.sh 換成替身
# （成功、失敗、輸出含「略過」、會把自己看到的環境變數存下來），確認蓋章用的完整檢查該失敗的時候會失敗。
# 修改 verify-full.sh 之後必須執行。不啟動看板、不連網。失敗的情境一律檢查理由的文字，不只看結束碼。
set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/verify-full-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
pass=0; failed=0

repo="$tmp/repo"; order="$tmp/order.log"; envdir="$tmp/env"
mkdir -p "$envdir" "$tmp/elsewhere"

# 要跟 scripts/verify-full.sh 的 SELF_TESTS 對得上：少寫一個，替身仿造的版本庫裡就缺了那個檔案，
# 「全部通過」的情境會失敗，提醒這裡要同步修改。
TESTS=(
  .claude/skills/mr/consult-agy.test.sh
  .claude/skills/mr/mutate.test.sh
  .claude/skills/mr/serve.test.sh
  .claude/skills/mr/shot.test.sh
  scripts/e2e.test.sh
  scripts/verify-full.test.sh
  scripts/verify.test.sh
)
GATE_TEST=.claude/hooks/mr-gate.test.sh
STEPS=$(( ${#TESTS[@]} + 3 ))   # verify.sh、自我測試清單的比對、每個自我測試、e2e.sh

# 可以傳進每一步的環境變數（這裡獨立寫一份，不從被測的腳本讀）。
ALLOWED="HOME PATH TMPDIR LANG LC_ALL LC_CTYPE USER LOGNAME SHELL TERM HTTP_PROXY HTTPS_PROXY http_proxy https_proxy NO_PROXY no_proxy ALL_PROXY all_proxy"
# 殼層自己會加的，不算呼叫者傳進來的。
SHELL_MADE="PWD SHLVL _ OLDPWD"
# 呼叫者環境裡「不該傳進去」的例子，涵蓋略過檢查的、改掉要測的版本的、與版本庫位置有關的、與金鑰有關的。
FORBIDDEN="VERIFY_SKIP_GATE_TEST SHOT_TEST_SKIP_STREAMLIT SHOT_TEST_UV_ARGS UV_OFFLINE GIT_DIR CLAUDE_PROJECT_DIR SECRET_TOKEN PYTHONPATH VIRTUAL_ENV"

# 替身：記下自己被執行（順序）、把看到的環境變數存下來，印出指定的行，用指定的結束碼結束。
stub() {  # stub <路徑> <結束碼> [輸出的每一行…]
  local path=$1 code=$2 line
  shift 2
  mkdir -p "$(dirname "$path")"
  {
    echo '#!/usr/bin/env bash'
    echo "echo '$path' >> '$order'"
    echo "env > '$envdir/dump$(printf '%s' "$path" | tr '/' '_').env'"   # 檔名不能以「.」開頭，不然 *.env 比對不到
    for line in "$@"; do printf 'printf "%%s\\n" %q\n' "$line"; done
    echo "exit $code"
  } > "$path"
  chmod +x "$path"
}

fresh() {
  rm -rf "$repo" "$envdir" "$order"; mkdir -p "$repo/scripts" "$envdir"; : > "$order"
  cd "$repo" || exit 1
  git init -q -b main
  cp "$here/scripts/verify-full.sh" scripts/
  stub scripts/verify.sh 0 "基線檢查：全部通過"
  stub scripts/e2e.sh 0 "e2e：1 個案例全部通過"
  stub "$GATE_TEST" 0 "替身的關卡自我測試：通過"
  local t
  for t in "${TESTS[@]}"; do stub "$t" 0 "替身 ${t} 通過"; done
  git add -A
}

out=""; code=0
run_full() {  # run_full [NAME=值…]：在別的資料夾執行，並在呼叫者的環境裡額外加上這些變數
  out=$(cd "$tmp/elsewhere" && env "$@" bash "$repo/scripts/verify-full.sh" 2>&1); code=$?
}

# 呼叫者匯出一個名為 env 的殼層函式（bash 會把匯出的函式傳給子殼層），蓋掉 env 指令。
# 這只測「env 這一個名字」：匯出名為 command、exit、grep 的函式或設定 BASH_ENV，這支腳本一樣擋不住
#（verify-full.sh 的 clean_env 有照實寫）。所以這一項不是在證明防得了匯出函式。
# 函式照樣呼叫真的 env，但先在記錄檔寫一行：verify-full.sh 若用到它，記錄檔就不是空的。
hijack_log="$tmp/hijack.log"
run_full_hijacked() {
  : > "$hijack_log"
  out=$(cd "$tmp/elsewhere" && HIJACK_LOG="$hijack_log" bash -c 'env() { echo "被蓋掉的 env 被呼叫了" >> "$HIJACK_LOG"; command env "$@"; }; export -f env; exec bash "$0"' "$repo/scripts/verify-full.sh" 2>&1); code=$?
}

bad()  { failed=$((failed + 1)); printf '  不符  %s\n' "$1"; }
good() { pass=$((pass + 1)); }
has()  { printf '%s\n' "$out" | grep -qF -- "$1"; }
last_line() { printf '%s\n' "$out" | tail -n 1; }

# expect <pass|fail> <情境說明> [輸出裡必須有的文字…]
expect() {
  local want=$1 name=$2 why="" needle
  shift 2
  if [ "$want" = pass ]; then [ "$code" -eq 0 ] || why="預期成功，實際結束碼 ${code}"
  else [ "$code" -ne 0 ] || why="預期失敗，實際結束碼 0"; fi
  for needle in "$@"; do
    [ -n "$why" ] || has "$needle" || why="輸出裡沒有「${needle}」"
  done
  if [ -z "$why" ]; then good; else bad "${name}：${why}"; printf '%s\n' "$out" | tail -n 8 | sed 's/^/        /'; fi
}
expect_absent() { if has "$2"; then bad "${1}：輸出裡不該有「${2}」"; else good; fi; }
expect_equal()  { if [ "$2" = "$3" ]; then good; else bad "${1}：預期「${2}」，實際「${3}」"; fi; }
ran() { grep -qxF -- "$1" "$order"; }   # 這個替身有被執行過
env_names() { sed 's/=.*//' "$1" | sort -u; }

# ---------------------------------------------------------------- 全部通過
fresh; run_full
expect pass "全部通過" "通過  基線檢查 scripts/verify.sh" "通過  自我測試清單" "通過  端到端檢查 scripts/e2e.sh"
expect_equal "全部通過時最後一行" "完整檢查：${STEPS} 個步驟全部通過" "$(last_line)"
expect_equal "第一個執行的是 verify.sh" "scripts/verify.sh" "$(head -n 1 "$order")"
expect_equal "最後一個執行的是 e2e.sh" "scripts/e2e.sh" "$(tail -n 1 "$order")"
expect_equal "清單裡每個自我測試都有執行（verify.sh 與 e2e.sh 之外）" \
  "$(printf '%s\n' "${TESTS[@]}" | sort | tr '\n' ' ')" \
  "$(grep -vxF -e scripts/verify.sh -e scripts/e2e.sh -e "$GATE_TEST" "$order" | sort | tr '\n' ' ')"
if ran "$GATE_TEST"; then bad "關卡自我測試由 verify.sh 跑，verify-full.sh 不該重複執行它"; else good; fi

# ---------------------------------------------------------------- 任何一步失敗，整體就失敗
fresh; stub scripts/verify.sh 1 "基線檢查：有失敗項目" "替身的失敗訊息"
run_full
expect fail "verify.sh 失敗" "失敗  基線檢查 scripts/verify.sh（結束碼 1）" "替身的失敗訊息"
expect_equal "有失敗時最後一行" "完整檢查：${STEPS} 個步驟中有 1 個失敗" "$(last_line)"
ran scripts/e2e.sh && good || bad "verify.sh 失敗之後，其餘步驟仍要跑完（e2e.sh 沒有執行）"

fresh; stub scripts/e2e.sh 1 "替身的 e2e 失敗訊息"
run_full
expect fail "e2e.sh 失敗" "失敗  端到端檢查 scripts/e2e.sh（結束碼 1）" "替身的 e2e 失敗訊息"
expect_equal "e2e 失敗時最後一行" "完整檢查：${STEPS} 個步驟中有 1 個失敗" "$(last_line)"

fresh; i=1; lines=(); while [ "$i" -le 30 ]; do lines+=("line-$(printf '%02d' "$i")"); i=$((i + 1)); done
stub scripts/e2e.test.sh 1 "${lines[@]}"
run_full
expect fail "自我測試失敗，印出輸出的最後 20 行" "失敗  scripts/e2e.test.sh（結束碼 1）" "line-30" "line-11"
expect_absent "不印第 20 行以前的輸出" "line-10"
ran scripts/verify.test.sh && good || bad "某個自我測試失敗之後，其餘自我測試仍要跑完"

# ---------------------------------------------------------------- 清單裡的檔案不存在
fresh; rm .claude/skills/mr/shot.test.sh; git add -A
run_full
expect fail "清單裡的自我測試不存在" "失敗  .claude/skills/mr/shot.test.sh：找不到這個自我測試" "不能略過"
expect_equal "缺檔時最後一行" "完整檢查：${STEPS} 個步驟中有 1 個失敗" "$(last_line)"

# ---------------------------------------------------------------- 版本庫裡有沒列進清單的 *.test.sh
fresh; stub tools/new.test.sh 0 "新的自我測試"; git add -A
run_full
expect fail "已加進 git、沒列進清單的 *.test.sh" "失敗  tools/new.test.sh：版本庫裡有這個自我測試，但沒列進" "SELF_TESTS"
ran tools/new.test.sh && bad "沒列進清單的測試不該被執行" || good

fresh; stub .claude/skills/other/thing.test.sh 0 "新的自我測試"   # 還沒 git add
run_full
expect fail "還沒加進 git、沒列進清單的 *.test.sh" "失敗  .claude/skills/other/thing.test.sh：版本庫裡有這個自我測試，但沒列進"

fresh; stub tools/gone.test.sh 0 "會被刪掉"; git add -A; rm tools/gone.test.sh
run_full
expect pass "已刪除、只是還留在索引裡的 *.test.sh 不算沒列到"

# 路徑含中文或引號：git 預設會加上引號與跳脫字元輸出，要用 -z 與 core.quotePath=false 才認得。
fresh; stub tools/新增.test.sh 0 "中文檔名"; git add -A
run_full
expect fail "沒列進清單、檔名含中文的 *.test.sh" "失敗  tools/新增.test.sh：版本庫裡有這個自我測試，但沒列進"

fresh; stub 'tools/a"b.test.sh' 0 "引號檔名"; git add -A
run_full
expect fail "沒列進清單、檔名含引號的 *.test.sh" '失敗  tools/a"b.test.sh：版本庫裡有這個自我測試，但沒列進'

# 比對用完整路徑：資料夾不同、檔名跟清單裡的某一項相同，不算已列進清單。
fresh; stub tools/verify.test.sh 0 "同名但不同資料夾"; git add -A
run_full
expect fail "沒列進清單、檔名跟清單裡的相同但在別的資料夾" "失敗  tools/verify.test.sh：版本庫裡有這個自我測試，但沒列進"
ran tools/verify.test.sh && bad "沒列進清單的測試不該被執行" || good

# 比對是整條路徑完全相同，不是「結尾相同」：多一層資料夾的 nested/scripts/verify.test.sh 結尾跟清單裡的一項一樣，
# 但它是另一個檔案，沒列進清單就要失敗。
fresh; stub nested/scripts/verify.test.sh 0 "結尾相同、前面多一層資料夾"; git add -A
run_full
expect fail "沒列進清單、路徑結尾跟清單裡的一項相同" "失敗  nested/scripts/verify.test.sh：版本庫裡有這個自我測試，但沒列進"
ran nested/scripts/verify.test.sh && bad "沒列進清單的測試不該被執行" || good

# 已刪除的豁免只看 git 自己說的「已刪除」：中文與引號的路徑也要認得。
fresh; stub tools/已刪.test.sh 0 "會被刪掉"; stub 'tools/c"d.test.sh' 0 "會被刪掉"; git add -A; rm tools/已刪.test.sh 'tools/c"d.test.sh'
run_full
expect pass "已刪除、只是還留在索引裡的 *.test.sh（中文與引號的路徑）不算沒列到"

# 不在版本庫裡：列不出檔案，不能當成沒有測試漏掉。
fresh; rm -rf .git
run_full
expect fail "不在版本庫裡，列不出 *.test.sh" "無法列出版本庫的檔案"

# 列已刪除的檔案這一步出錯，也要算失敗（不能因為第一步成功就當成沒事）。
fresh; mkdir -p "$tmp/fakebin"
real_git=$(command -v git)
cat > "$tmp/fakebin/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  case "\$a" in --deleted) echo "模擬的 git 錯誤" >&2; exit 1 ;; esac
done
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/fakebin/git"
run_full PATH="$tmp/fakebin:$PATH"
expect fail "列已刪除的檔案時 git 出錯" "無法列出版本庫的檔案" "模擬的 git 錯誤"
rm -rf "$tmp/fakebin"

# 建不出暫存資料夾：不能確認清單，要算失敗。
fresh
run_full TMPDIR="$tmp/不存在的暫存位置"
expect fail "建不出暫存資料夾" "無法建立暫存資料夾"

# 呼叫者匯出了名為 env 的函式：verify-full.sh 寫的是 command env，不會被它蓋掉。只涵蓋 env 這一個名字。
fresh; run_full_hijacked
expect pass "呼叫者匯出了名為 env 的函式，其餘情況都正常"
expect_equal "名為 env 的函式不該被呼叫" "" "$(cat "$hijack_log")"

# 環境裡匯出了 CDPATH：用相對路徑執行時，cd 不能因此跑到別的資料夾（那裡有同名的 scripts/）。
fresh; mkdir -p "$tmp/bait/scripts"
out=$(cd "$repo" && env CDPATH="$tmp/bait" bash scripts/verify-full.sh 2>&1); code=$?
expect pass "環境裡匯出了 CDPATH，用相對路徑執行" "通過  基線檢查 scripts/verify.sh"
expect_equal "CDPATH 不影響最後一行" "完整檢查：${STEPS} 個步驟全部通過" "$(last_line)"
rm -rf "$tmp/bait"

# ---------------------------------------------------------------- 環境變數
# 呼叫者的環境裡有略過檢查的、改掉要測的版本的、指向別處的變數：一個都不能傳進任何一步。
# GIT_DIR 指到不存在的位置：連 verify-full.sh 自己查版本庫的 git 也不能受影響。
fresh
run_full VERIFY_SKIP_GATE_TEST=1 SHOT_TEST_SKIP_STREAMLIT=1 SHOT_TEST_UV_ARGS=--with-nothing UV_OFFLINE=1 \
  GIT_DIR=/nonexistent CLAUDE_PROJECT_DIR=/nonexistent SECRET_TOKEN=abc123 PYTHONPATH=/nonexistent VIRTUAL_ENV=/nonexistent \
  NO_PROXY= no_proxy= ALL_PROXY= all_proxy=
expect pass "呼叫者的環境裡有一堆不該傳的變數"
leaked=""; extra=""; dumps=0
for f in "$envdir"/*.env; do
  dumps=$((dumps + 1))
  for name in $FORBIDDEN NO_PROXY no_proxy ALL_PROXY all_proxy; do
    env_names "$f" | grep -qx "$name" && leaked="${leaked} ${name}@$(basename "$f")"
  done
  for name in $(env_names "$f"); do
    case " $ALLOWED $SHELL_MADE " in *" $name "*) ;; *) extra="${extra} ${name}" ;; esac
  done
done
expect_equal "每個替身都有存下它看到的環境變數（verify.sh、e2e.sh、閘門以外的各個自我測試）" "$(( ${#TESTS[@]} + 2 ))" "$dumps"
expect_equal "呼叫者的環境變數（含值是空的代理設定）沒有傳進任何一步" "" "$leaked"
expect_equal "每一步看到的變數都在允許清單裡" "" "$extra"

# 允許清單裡的每一個變數（有值的）都要原樣傳進每一步。
fresh
assign=(); for name in $ALLOWED; do
  case $name in
    PATH) value=$PATH ;; HOME) value=${HOME:-/tmp} ;; TMPDIR) value=${TMPDIR:-/tmp} ;;
    LANG|LC_ALL|LC_CTYPE) value=C ;; SHELL) value=/bin/bash ;; TERM) value=dumb ;; USER|LOGNAME) value=tester ;;
    *) value="http://127.0.0.1:9/${name}" ;;
  esac
  assign+=("$name=$value")
done
run_full "${assign[@]}"
expect pass "允許清單裡的變數都有值"
missing=""
for f in "$envdir"/*.env; do
  for pair in "${assign[@]}"; do
    grep -qxF -- "$pair" "$f" || missing="${missing} ${pair%%=*}@$(basename "$f")"
  done
done
expect_equal "允許清單裡的每個變數都原樣傳進每一步" "" "$missing"

# 蓋章時的檢查不能被 VERIFY_SKIP_GATE_TEST=1 略過：換成真正的 verify.sh，關卡自我測試照樣執行。
fresh
cp "$here/scripts/verify.sh" scripts/verify.sh
cp "$here/.claude/settings.json" .claude/
cp "$here/.claude/hooks/mr-gate.sh" .claude/hooks/
cp "$here/.gitignore" .gitignore
# 真的 verify.sh 要求有 src/、pyproject.toml 與 uv；暫存版本庫裡沒有真的 ruff 與 pytest，uv 換成替身。
mkdir -p src/stockwatch "$tmp/uvbin"; : > src/stockwatch/__init__.py
printf '[project]\nname = "x"\n' > pyproject.toml
printf '#!/bin/sh\ncase " $* " in *" pytest "*) echo "3 passed in 0.01s" ;; esac\nexit 0\n' > "$tmp/uvbin/uv"; chmod +x "$tmp/uvbin/uv"
git add -A
run_full VERIFY_SKIP_GATE_TEST=1 PATH="$tmp/uvbin:$PATH"
expect pass "真正的 verify.sh：呼叫者設了 VERIFY_SKIP_GATE_TEST=1" "通過  基線檢查 scripts/verify.sh"
ran "$GATE_TEST" && good || bad "呼叫者設了 VERIFY_SKIP_GATE_TEST=1 時，關卡自我測試沒有執行"
expect_absent "關卡自我測試沒有被略過" "略過  關卡自我測試"
# 真的 verify.sh 現在沒有「前提不成立就略過」的做法：缺 pyproject.toml 是失敗，不是略過。
rm pyproject.toml; git add -A
run_full VERIFY_SKIP_GATE_TEST=1 PATH="$tmp/uvbin:$PATH"
expect fail "真正的 verify.sh：缺 pyproject.toml 要失敗" "失敗  基線檢查 scripts/verify.sh" "找不到 pyproject.toml"
expect_absent "缺 pyproject.toml 不是略過" "略過  靜態檢查與測試"

# ---------------------------------------------------------------- 「略過」的行要印出來
fresh; stub scripts/verify.sh 0 "略過  某項檢查（沒有這個工具）" "基線檢查：全部通過"
run_full
expect pass "輸出含「略過」的步驟照樣通過" "通過  基線檢查 scripts/verify.sh：基線檢查：全部通過" "略過  某項檢查（沒有這個工具）"

fresh; stub .claude/skills/mr/shot.test.sh 0 "  略過  Streamlit 的情境" "截圖工具自我測試：1 項通過，0 項不符"
run_full
expect pass "自我測試輸出含「略過」" "略過  Streamlit 的情境"

fresh; run_full
expect_absent "沒有略過時不印「略過」" "略過"

printf 'verify-full.sh 自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
