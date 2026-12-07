#!/usr/bin/env bash
# scripts/verify-full.sh 的自我測試：在暫存的版本庫裡，把 verify.sh、各個自我測試、e2e.sh 換成替身
# （成功、失敗、輸出含「略過」、會把自己看到的環境變數存下來），確認蓋章用的完整檢查該失敗的時候會失敗。
# 修改 verify-full.sh 之後必須執行。不啟動看板、不連網。失敗的情境一律檢查理由的文字，不只看結束碼。
set -u

here=$(cd "$(dirname "$0")/.." && pwd)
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

# 不在版本庫裡：列不出檔案，不能當成沒有測試漏掉。
fresh; rm -rf .git
run_full
expect fail "不在版本庫裡，列不出 *.test.sh" "無法列出版本庫的檔案"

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
git add -A
run_full VERIFY_SKIP_GATE_TEST=1
expect pass "真正的 verify.sh：呼叫者設了 VERIFY_SKIP_GATE_TEST=1" "通過  基線檢查 scripts/verify.sh"
ran "$GATE_TEST" && good || bad "呼叫者設了 VERIFY_SKIP_GATE_TEST=1 時，關卡自我測試沒有執行"
expect_absent "關卡自我測試沒有被略過" "略過  關卡自我測試"
has "略過  靜態檢查與測試" && good || bad "verify.sh 的略過行（這個暫存版本庫沒有 pyproject.toml）要印出來"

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
