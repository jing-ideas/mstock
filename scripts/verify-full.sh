#!/usr/bin/env bash
# 完整檢查：蓋章時（.claude/mr.conf 的 BASELINE_CMD）執行。平常開發跑 scripts/verify.sh 就好。
# 依序執行，每一步一行結果，任何一步失敗整體就失敗（失敗後仍會跑完其餘步驟，讓一次看到全部問題）：
#   一、scripts/verify.sh：每天的基線檢查。
#   二、審查機制自己的自我測試：每日基線不跑，因為它們慢、有的要開瀏覽器。
#       清單（下面的 SELF_TESTS）是明列的：清單裡的檔案找不到算失敗，不是略過；
#       版本庫裡有 *.test.sh 沒列進清單也算失敗，否則新增的測試永遠不會在蓋章時跑。
#   三、scripts/e2e.sh：端到端檢查（啟動看板、用瀏覽器看頁面）。
# 需相容 macOS 內建的 bash 3.2。
#
# 每一步都在清空的環境裡執行，只傳下面 ALLOWED_ENV 明列的變數（而且有值才傳）。
# 蓋章時的檢查不能被呼叫者的環境悄悄削弱：例如 VERIFY_SKIP_GATE_TEST=1 會略過關卡自我測試、
# SHOT_TEST_SKIP_STREAMLIT=1 會略過 Streamlit 的情境、SHOT_TEST_UV_ARGS 會換掉要測的套件版本。
# 做法是預設全部擋下、只放行明列的，不是列舉要清掉哪些變數（列不完）。
# 這只防不小心：故意匯出殼層函式或設定 BASH_ENV 的呼叫者擋不住（見下面 clean_env 的說明）。
# 某一步的輸出裡只要有含「略過」的行，就算這一步通過也會印出來，讓蓋章時看得到有什麼被略過。
set -u
# CDPATH= ：環境裡匯出了 CDPATH 時，相對路徑的 cd 會跑到別的資料夾，還會把路徑印出來。
CDPATH= cd -- "$(dirname -- "$0")/.." || exit 1

# 審查機制的自我測試。新增 *.test.sh 時要加進這裡，沒列到的會讓這支腳本失敗（見下面的比對）。
SELF_TESTS=(
  .claude/skills/mr/consult-agy.test.sh
  .claude/skills/mr/mutate.test.sh
  .claude/skills/mr/serve.test.sh
  .claude/skills/mr/shot.test.sh
  scripts/e2e.test.sh
  scripts/verify-full.test.sh
  scripts/verify.test.sh
)

# 由 scripts/verify.sh 執行的自我測試（那邊缺檔算失敗），所以不必列在上面，也不算「沒列到」。
RUN_BY_VERIFY=(
  .claude/hooks/mr-gate.test.sh
)

# 允許傳進每一步的環境變數：使用者與工具找得到家目錄與指令所需的，加上代理伺服器的設定（這台電腦
# 設了 HTTP_PROXY、HTTPS_PROXY；本機的連線檢查另外用 --noproxy）。其餘一律不傳。
ALLOWED_ENV=(
  HOME PATH TMPDIR LANG LC_ALL LC_CTYPE USER LOGNAME SHELL TERM
  HTTP_PROXY HTTPS_PROXY http_proxy https_proxy NO_PROXY no_proxy ALL_PROXY all_proxy
)
env_args=()
for name in "${ALLOWED_ENV[@]}"; do
  value=${!name:-}
  [ -z "$value" ] || env_args+=("$name=$value")
done

fail=0
steps=0

# 在清空的環境裡執行指令。（空陣列在 bash 3.2 加 set -u 會出錯，所以用 ${陣列[@]+…} 的寫法。）
# 清空環境只防「不小心」帶進來的變數（例如手滑匯出了 VERIFY_SKIP_GATE_TEST=1），不防「故意」的：
# 呼叫者可以匯出名為 command、exit、grep 之類的殼層函式，或設定 BASH_ENV，改變這支腳本自己的行為，
# 這裡擋不住。要擋這種情況，得在關卡啟動這支腳本的地方處理；這裡不再逐一列舉。
# 下面寫 command env 只是順手讓一個名為 env 的函式蓋不掉它，這不是防護。
clean_env() { command env -i ${env_args[@]+"${env_args[@]}"} "$@"; }

# 執行一步：run_step <名稱> <失敗時顯示輸出的最後幾行（0 是全部）> <指令…>
# 成功印一行（名稱加指令輸出的最後一行），失敗印出輸出的最後幾行；含「略過」的行不論成敗都印出來。
run_step() {
  local name=$1 keep=$2 out rc=0 skipped
  shift 2
  steps=$((steps + 1))
  out=$(clean_env "$@" 2>&1 </dev/null) || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf '  通過  %s：%s\n' "$name" "$(printf '%s\n' "$out" | tail -n 1)"
  else
    fail=$((fail + 1))
    printf '  失敗  %s（結束碼 %s）\n' "$name" "$rc"
    if [ "$keep" -gt 0 ]; then printf '%s\n' "$out" | tail -n "$keep"; else printf '%s\n' "$out"; fi | sed 's/^/          /'
  fi
  skipped=$(printf '%s\n' "$out" | grep -F '略過' | head -n 20)
  if [ -n "$skipped" ]; then printf '%s\n' "$skipped" | sed 's/^/          /'; fi
}

run_step "基線檢查 scripts/verify.sh" 0 bash scripts/verify.sh

# 版本庫裡的每一個 *.test.sh，都要在清單裡（或是由 verify.sh 執行的）。包含還沒加進 git 的新檔案。
# 路徑用 -z（NUL 分隔）列出並關掉 core.quotePath：不然含中文或引號的路徑，git 會加上引號與跳脫字元輸出
# （例如 "tools/\346\226\260.test.sh"），跟清單比對不到。比對用完整路徑，不是只看檔名。
# 找不到的一律算沒列到；只有 git 自己說「已刪除、只是還留在索引裡」的才跳過。錯誤訊息另外存，不混進清單。
steps=$((steps + 1))
lsdir=$(mktemp -d "${TMPDIR:-/tmp}/verify-full.XXXXXX")
if [ -z "$lsdir" ] || [ ! -d "$lsdir" ]; then
  fail=$((fail + 1))
  printf '  失敗  自我測試清單：無法建立暫存資料夾，不能確認有沒有測試沒列進清單\n'
else
  trap 'rm -rf "$lsdir"' EXIT
  trap 'exit 130' INT TERM
  if ! clean_env git -c core.quotePath=false ls-files -z --cached --others --exclude-standard -- '*.test.sh' >"$lsdir/all" 2>"$lsdir/err" \
     || ! clean_env git -c core.quotePath=false ls-files -z --deleted -- '*.test.sh' >"$lsdir/deleted" 2>>"$lsdir/err"; then
    fail=$((fail + 1))
    printf '  失敗  自我測試清單：無法列出版本庫的檔案，不能確認有沒有測試沒列進清單\n'
    head -n 5 "$lsdir/err" | sed 's/^/          /'
  else
    unlisted=0
    while IFS= read -r -d '' f; do
      known=no
      for t in ${SELF_TESTS[@]+"${SELF_TESTS[@]}"} ${RUN_BY_VERIFY[@]+"${RUN_BY_VERIFY[@]}"}; do
        [ "$t" != "$f" ] || known=yes
      done
      [ "$known" = no ] || continue
      gone=no
      while IFS= read -r -d '' d; do
        [ "$d" != "$f" ] || gone=yes
      done < "$lsdir/deleted"
      [ "$gone" = no ] || continue
      unlisted=$((unlisted + 1))
      printf '  失敗  %s：版本庫裡有這個自我測試，但沒列進 scripts/verify-full.sh 的 SELF_TESTS，蓋章時不會跑它。請把它加進清單（或刪掉這個檔案）。\n' "${f//[[:cntrl:]]/?}"
    done < "$lsdir/all"
    if [ "$unlisted" -eq 0 ]; then printf '  通過  自我測試清單：版本庫裡的 *.test.sh 都列進清單了\n'; else fail=$((fail + 1)); fi
  fi
fi

for t in "${SELF_TESTS[@]}"; do
  if [ -f "$t" ]; then
    run_step "$t" 20 bash "$t"
  else
    steps=$((steps + 1)); fail=$((fail + 1))
    printf '  失敗  %s：找不到這個自我測試。清單是明列的，缺檔不能略過；檔案被改名或刪除時，請同步修改 scripts/verify-full.sh。\n' "$t"
  fi
done

run_step "端到端檢查 scripts/e2e.sh" 0 bash scripts/e2e.sh

if [ "$fail" -eq 0 ]; then
  echo "完整檢查：${steps} 個步驟全部通過"
else
  echo "完整檢查：${steps} 個步驟中有 ${fail} 個失敗"
  exit 1
fi
