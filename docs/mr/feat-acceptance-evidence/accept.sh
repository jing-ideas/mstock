#!/usr/bin/env bash
# 這個 MR 的驗收腳本：產生 MR 說明「成果驗收」一節引用的證據。
# 由 .claude/hooks/mr-gate.sh evidence 執行，第一個參數是輸出目錄。
#
# 這個 MR 改的是審查機制，所以成果有三樣：
#   1. 用示範頁面演練「看板截圖」：改動前、改動後、整頁各一張
#   2. 功能沒做出來或頁面壞掉時，截圖工具實際印出的拒絕訊息
#   3. 關卡遇到沒有證據、證據過時、證據被手改的 MR 時，實際印出的訊息
# 示範頁面的資料全部是寫死的假資料。
set -euo pipefail

out=${1:?用法：accept.sh <輸出目錄>}
mkdir -p "$out"
root=$(git rev-parse --show-toplevel)
mr="$root/.claude/skills/mr"
gate="$root/.claude/hooks/mr-gate.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/accept.XXXXXX")
# shellcheck source=/dev/null
. "$mr/serve.sh"
trap 'serve_stop; rm -rf "$work"' EXIT

shot() { uv run --quiet "$mr/shot.py" "$@"; }

serve_streamlit "$mr/testdata/demo_app.py" "$work/server.log" --with-requirements "$mr/testdata/requirements.txt"
app=$SERVE_URL

# ---------------------------------------------------------------- 一、看板截圖
# 改動前後各拍頁面最上方的一段，方便並排比較；另外拍一張整頁。
shot "$app?case=before" "$out/demo-before.png" --viewport-only --height 700 --expect-text 異常倍數
shot "$app?case=after"  "$out/demo-after.png"  --viewport-only --height 700 --expect-text 量比
shot "$app?case=after"  "$out/demo-full.png"   --expect-text 量比 --expect-text 頁尾標記

# ---------------------------------------------------------------- 二、截圖工具的拒絕訊息
# 每一段都必須真的被拒絕，而且是為了這一段要示範的理由被拒絕。
# 只看有沒有被拒絕的話，為了別的理由被擋下來也會算數，產出的證據就與標題不符。
must_refuse() {  # must_refuse <說明> <拒絕訊息必須包含的文字> <網址> <shot.py 的選項…>
  local title=$1 reason=$2 url=$3 said; shift 3
  printf '## %s\n$ shot.py "%s" 輸出.png %s\n' "$title" "$url" "$*"
  if said=$(shot "$url" "$work/refused.png" "$@" 2>&1); then echo "意外：應該被拒絕，卻拍成功了" >&2; return 1; fi
  printf '%s\n' "$said"
  [ ! -e "$work/refused.png" ] || { echo "意外：被拒絕之後還留著圖檔" >&2; return 1; }
  printf '%s' "$said" | grep -qF -- "$reason" || { echo "意外：拒絕的訊息裡沒有「${reason}」" >&2; return 1; }
  printf '（結束碼不是 0，沒有產生圖檔）\n\n'
}
{
  must_refuse "功能還沒做：頁面上沒有「量比」，卻要求截圖裡要看得到量比" "畫面上看不到預期的文字：量比" \
    "$app?case=before" --expect-text 量比
  must_refuse "頁面壞掉：程式丟出了沒有處理的錯誤" "頁面上有未處理的錯誤：ValueError" \
    "$app?case=broken" --expect-text 示範錯誤
} | sed "s#$app#<示範頁面>#g" > "$out/shot-refusal.txt"

# ---------------------------------------------------------------- 三、關卡的訊息
# 在暫存的版本庫裡演練。日期與作者固定，讓每次產生的內容相同。
gate_demo() {
  local repo="$work/repo"
  mkdir -p "$repo" && cd "$repo"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  export GIT_AUTHOR_NAME=示範 GIT_AUTHOR_EMAIL=demo@example.com
  export GIT_COMMITTER_NAME=示範 GIT_COMMITTER_EMAIL=demo@example.com
  export GIT_AUTHOR_DATE="2026-01-05T00:00:00Z" GIT_COMMITTER_DATE="2026-01-05T00:00:00Z"

  # 每一步除了通過或拒絕，還要核對關卡說的話。只看通過或拒絕的話，
  # 被另一條規則碰巧擋下來也會算數，示範就證明不了它要證明的事。
  step() {  # step <說明> <mark|evidence> <預期：通過|拒絕> <關卡的訊息必須包含的文字>
    local rc=0 said
    printf '## %s\n$ mr-gate.sh %s\n' "$1" "$2"
    said=$(bash "$gate" "$2" 2>&1) || rc=$?
    printf '%s\n' "$said" | sed 's/^/  /'
    if [ "$3" = 通過 ] && [ "$rc" -ne 0 ]; then echo "意外：應該通過卻被拒絕" >&2; return 1; fi
    if [ "$3" = 拒絕 ] && [ "$rc" -eq 0 ]; then echo "意外：應該被拒絕卻通過了" >&2; return 1; fi
    printf '%s' "$said" | grep -qF -- "$4" || { echo "意外：關卡的訊息裡沒有「${4}」" >&2; return 1; }
    printf '（%s）\n\n' "$3"
  }

  git init -q -b main
  echo "版本 1" > app.txt; git add -A; git commit -q -m "初始"
  git switch -q -c feat/demo
  echo "版本 2：首頁加上量比" > app.txt
  mkdir -p docs/mr/feat-demo
  cat > docs/mr/feat-demo.md <<'DOC'
# MR：首頁加上量比
- 風險等級：中　理由：示範
## 2. 成果驗收
| 1 | 首頁看得到量比 | [首頁的輸出](feat-demo/home.txt) | 第一行是「量比 1.8」 |
## 5. 正確性驗證
## 6. 這些檢查抓不到什麼
## 7. 需要你親自看或驗證的
## 8. 自審結果
沒有發現
## 9. 風險與還原
DOC
  echo 'echo "量比 1.8" > "$1/home.txt"' > docs/mr/feat-demo/accept.sh
  echo "量比 1.8" > docs/mr/feat-demo/home.txt
  git add -A; git commit -q -m "功能與 MR 說明"

  step "一、證據檔是自己放進去的，沒有經過關卡：不能蓋章" mark 拒絕 "不是透過關卡取得"
  step "二、透過關卡執行驗收腳本，取得證據" evidence 通過 "成果證據已取得"
  step "三、證據來自目前的程式：可以蓋章" mark 通過 "蓋章"
  echo "量比 9.9" > docs/mr/feat-demo/home.txt; git commit -q -am "手改證據檔"
  step "四、取得證據之後手改了證據檔的內容：不能蓋章" mark 拒絕 "內容與關卡取得證據時不同"
  step "　　重新取得證據，蓋掉手改的內容" evidence 通過 "成果證據已取得"
  git commit -q -am "重新取得證據"
  echo "版本 3：又改了程式" > app.txt; git commit -q -am "取得證據之後又改程式"
  step "五、取得證據之後程式又改過：不能蓋章，要重新取得證據" mark 拒絕 "又改過"
  step "　　重新取得證據" evidence 通過 "成果證據已取得"
  sed -i.bak 's/^| 1 .*$/| 1 | 首頁看得到量比 | 我看過了 | 沒問題 |/' docs/mr/feat-demo.md && rm -f docs/mr/feat-demo.md.bak
  git commit -q -am "MR 說明拿掉證據連結"
  step "六、證據是新的，但成果驗收只寫「我看過了」，沒有連到證據：不能蓋章" mark 拒絕 "沒有附上成果證據"
}
( gate_demo ) > "$out/gate-demo.txt"
