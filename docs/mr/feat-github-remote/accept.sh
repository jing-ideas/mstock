#!/usr/bin/env bash
# 這個 MR 的驗收腳本：產生 MR 說明「成果驗收」一節引用的證據。
# 由 .claude/hooks/mr-gate.sh evidence 執行，第一個參數是輸出目錄。
#
# 成果有三樣：
#   1. GitHub 上的私有庫：查它實際的狀態（存在、私有、預設分支、沒登入的人看不到）
#   2. 人在功能分支上時的各種推送寫法：關卡修正前後各自的反應
#   3. 基線檢查不能執行時蓋章：關卡修正前後各自的反應
# 第 2、3 樣在暫存的版本庫裡演練，只是問關卡「這條指令可以執行嗎」，不會真的推送任何東西。
# 「修正前」用的是這個 MR 開工時 main 上的關卡，從版本庫裡取出來。
set -euo pipefail

out=${1:?用法：accept.sh <輸出目錄>}
mkdir -p "$out"
root=$(git rev-parse --show-toplevel)
repo=Carl-LQ/mstock
before_commit=5d438b6   # 這個 MR 開工時 main 的提交
work=$(mktemp -d "${TMPDIR:-/tmp}/accept.XXXXXX")
trap 'rm -rf "$work"' EXIT
gate_after="$root/.claude/hooks/mr-gate.sh"
gate_before="$work/gate-before.sh"
git -C "$root" show "$before_commit:.claude/hooks/mr-gate.sh" > "$gate_before"

# 每一項除了看結果，還要核對理由。只看結果的話，為了別的理由得到同樣的結果也會算數。
must_be()      { [ "$2" = "$3" ] || { echo "意外：${1}應該是「${3}」，實際是「${2}」" >&2; exit 1; }; }
must_contain() { case "$2" in *"$3"*) ;; *) echo "意外：${1}裡沒有「${3}」，實際是「${2}」" >&2; exit 1 ;; esac; }

# ---------------------------------------------------------------- 一、GitHub 上的庫
{
  echo "## GitHub 上的庫：用登入的帳號查到的實際狀態"
  echo "\$ gh api repos/$repo"
  IFS=$'\t' read -r name private default <<<"$(gh api "repos/$repo" --jq '[.full_name, .private, .default_branch] | @tsv')"
  printf '名稱：%s\n是否私有：%s\n預設分支：%s\n\n' "$name" "$private" "$default"
  must_be "庫的名稱" "$name" "$repo"
  must_be "是否私有" "$private" true
  must_be "預設分支" "$default" main

  echo "## 遠端有沒有 main 分支"
  echo "\$ gh api repos/$repo/branches/main"
  branch=$(gh api "repos/$repo/branches/main" --jq .name)
  must_be "遠端的分支" "$branch" main
  printf '有，名稱是 %s\n\n' "$branch"

  echo "## 沒有登入的人看得到嗎"
  echo "\$ curl https://api.github.com/repos/$repo   （不帶任何登入資訊）"
  status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 "https://api.github.com/repos/$repo")
  must_be "未登入查詢的回應" "$status" 404
  printf 'HTTP %s：GitHub 回答「找不到」，外人看不到這個庫\n\n' "$status"

  echo "## 這個專案的設定檔指定的代管平台"
  echo "\$ grep MR_HOST .claude/mr.conf"
  host=$(grep -E '^MR_HOST=' "$root/.claude/mr.conf" || true)
  must_be "設定檔裡的代管平台" "$host" "MR_HOST=github"
  printf '%s\n' "$host"
} > "$out/github.txt"

# ---------------------------------------------------------------- 暫存的版本庫
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=示範 GIT_AUTHOR_EMAIL=demo@example.com
export GIT_COMMITTER_NAME=示範 GIT_COMMITTER_EMAIL=demo@example.com
export GIT_AUTHOR_DATE="2026-01-05T00:00:00Z" GIT_COMMITTER_DATE="2026-01-05T00:00:00Z"
demo="$work/repo"
mkdir -p "$demo/scripts" "$demo/docs/mr" && cd "$demo"
git init -q -b main
printf '#!/bin/sh\necho "基線檢查：這支腳本故意失敗"\nexit 1\n' > scripts/verify.sh
chmod +x scripts/verify.sh
echo "版本 1" > app.txt; git add -A; git commit -q -m "初始"
git switch -q -c feat/demo

# ---------------------------------------------------------------- 二、推送 main 的各種寫法
# 把一條指令交給關卡，印出它的決定：放行、擋下，或要你確認（附上關卡說的理由）。
decide() {  # decide <關卡腳本> <指令>
  local said code=0
  said=$(jq -cn --arg c "$2" --arg d "$demo" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
         | CLAUDE_PROJECT_DIR="$demo" bash "$1" hook 2>"$work/err") || code=$?
  if [ "$code" -eq 2 ]; then printf '擋下。%s' "$(cat "$work/err")"
  elif [ "$code" -ne 0 ]; then printf '關卡出錯，結束碼 %s' "$code"
  elif printf '%s' "$said" | grep -q '"permissionDecision":"ask"'; then
    printf '要你確認。%s' "$(printf '%s' "$said" | jq -r .hookSpecificOutput.permissionDecisionReason)"
  else printf '放行'; fi
}
row() {  # row <指令> <修正前必須包含> <修正後必須包含>
  local before after
  before=$(decide "$gate_before" "$1"); after=$(decide "$gate_after" "$1")
  printf '$ %s\n  修正前：%s\n  修正後：%s\n\n' "$1" "$before" "$after"
  must_contain "修正前對「${1}」的反應" "$before" "$2"
  must_contain "修正後對「${1}」的反應" "$after" "$3"
}
{
  echo "情境：人在功能分支 feat/demo 上。下面每一條指令都交給關卡，問它可不可以執行。"
  echo "修正後的規則：只放行標準寫法「git push [-u] <遠端> <已存在的本機功能分支>」，認不得的一律先問。"
  echo
  main="推送 main 到遠端需要你本人確認"; odd="不是標準寫法"; force="強制推送會改寫遠端歷史"
  echo "## 推送功能分支的標準寫法：應該照常放行，不多問"
  row 'git push -u origin feat/demo'                 "放行"   "放行"
  row 'git push origin feat/demo'                    "放行"   "放行"
  row 'git push -u origin feat/demo 2>&1 | tail -3'  "放行"   "放行"
  echo "## 把東西推到遠端的 main：每一條都應該先問"
  row 'git push origin main'                         "$main"  "$main"
  row 'git push origin main;echo 完成'               "放行"   "$main"
  row 'git push origin HEAD:main'                    "$main"  "$odd"
  row 'git push origin HEAD:refs/heads/main'         "放行"   "$odd"
  row 'git push origin refs/heads/main'              "放行"   "$odd"
  row 'git push origin heads/main'                   "放行"   "$odd"
  row 'git push origin "main"'                       "放行"   "$odd"
  row 'git push --all origin'                        "放行"   "$odd"
  row 'git push origin --all;echo 完成'              "放行"   "$odd"
  echo "## 強制推送：每一條都應該先問"
  row 'git push --force origin feat/demo'            "$force" "$odd"
  row 'git push origin feat/demo --force;echo 完成'  "放行"   "$odd"
  row 'git push -uf origin feat/demo'                "放行"   "$odd"
  row 'git push origin +feat/demo'                   "放行"   "$odd"
  row 'git push origin "+feat/demo"'                 "放行"   "$odd"
  row '(git push --mirror)'                          "放行"   "$odd"
  echo "## 其他認不得的寫法：應該先問"
  row 'git push'                                     "放行"   "$odd"
  row 'git push origin HEAD'                         "放行"   "$odd"
  row 'git push origin "$b"'                         "放行"   "$odd"
  row 'git push origin no-such-branch'               "放行"   "$odd"
  echo "## 關卡原本認不出是推送的寫法：應該先問"
  row 'HTTPS_PROXY=http://proxy.example:8080 git push origin main'  "放行"  "$main"
  row 'if true; then git push origin main; fi'       "放行"   "$main"
  row 'git --no-pager push origin main'              "放行"   "$main"
  row "bash -c 'git push origin main'"               "放行"   "$odd"
  echo "## 不是推送的指令：不應該被當成推送"
  row 'git stash push -m 暫存'                       "放行"   "放行"
} > "$out/gate-push.txt"

# ---------------------------------------------------------------- 三、基線檢查不能執行時蓋章
cat > docs/mr/feat-demo.md <<'DOC'
# MR：示範
- 風險等級：中　理由：示範
## 2. 成果驗收
使用者看得到的變化：無。理由：這是示範用的 MR 說明。
## 5. 正確性驗證
## 6. 這些檢查抓不到什麼
## 7. 需要你親自看或驗證的
## 8. 自審結果
沒有發現
## 9. 風險與還原
DOC
git add -A; git commit -q -m "MR 說明"

mark() {  # mark <標題> <關卡腳本> <預期：蓋章|拒絕> <關卡的訊息必須包含的文字>
  local said rc=0
  said=$(bash "$2" mark 2>&1) || rc=$?
  printf '  %s：\n' "$1"
  printf '%s\n' "$said" | sed 's/^/    /'
  if [ "$rc" -eq 0 ]; then must_be "${1}的結果" 蓋章 "$3"; else must_be "${1}的結果" 拒絕 "$3"; fi
  must_contain "${1}的訊息" "$said" "$4"
  rm -rf .git/mr-gate   # 拿掉剛蓋的章，下一步從沒有章的狀態開始
}
{
  echo "情境：示範用的版本庫裡，基線檢查 scripts/verify.sh 是一支故意失敗的腳本。"
  echo "MR 說明其餘都齊全，所以蓋不蓋得了章，只看基線檢查這一關。"
  echo
  echo "## 一、基線檢查可以執行，但沒有通過：應該拒絕"
  mark "修正前" "$gate_before" 拒絕 "基線檢查沒有通過"
  mark "修正後" "$gate_after"  拒絕 "基線檢查沒有通過"
  echo
  chmod -x scripts/verify.sh; git commit -q -am "拿掉基線檢查的執行權限"
  echo "## 二、同一支腳本，拿掉執行權限：應該拒絕，不能當成沒有基線檢查"
  mark "修正前" "$gate_before" 蓋章 "蓋章"
  mark "修正後" "$gate_after"  拒絕 "沒有執行權限"
  echo
  git rm -q scripts/verify.sh; git commit -q -m "刪掉基線檢查"
  echo "## 三、基線檢查整支不見了：應該拒絕"
  mark "修正前" "$gate_before" 蓋章 "蓋章"
  mark "修正後" "$gate_after"  拒絕 "找不到基線檢查"
  echo
  mkdir -p .claude; echo 'BASELINE_CMD=""' > .claude/mr.conf; git add -A; git commit -q -m "設定：這個專案沒有基線檢查"
  echo "## 四、專案在設定裡明確寫「沒有基線檢查」：可以蓋章"
  mark "修正後" "$gate_after"  蓋章 "蓋章"
} > "$out/gate-baseline.txt"
