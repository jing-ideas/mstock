#!/usr/bin/env bash
# 這個 MR 的驗收腳本：產生 MR 說明「成果驗收」一節引用的證據。
# 由 .claude/hooks/mr-gate.sh evidence 執行，第一個參數是輸出目錄。
#
# 成果有四樣：
#   1. GitHub 上的私有庫：查它實際的狀態（存在、私有、預設分支、沒登入的人看不到）
#   2. 人在功能分支上時的各種推送寫法：關卡修正前後各自的反應
#   3. 基線檢查不能執行時蓋章：關卡修正前後各自的反應
#   4. 為什麼指令裡與設定檔裡的設定也要管：在本機的示範遠端實際推兩次，看遠端的 main 有沒有被換掉
# 第 2、3 樣在暫存的版本庫裡演練，只是問關卡「這條指令可以執行嗎」，不會真的推送任何東西。
# 第 4 樣真的會推送，但遠端是暫存資料夾裡的空版本庫，不連網路。
# 「修正前」用的是這個 MR 開工時 main 上的關卡，從版本庫裡取出來。
# 安全審查找到的寫法另外對照「審查時的版本」：審查員看的是這個分支當時的關卡。
set -euo pipefail

out=${1:?用法：accept.sh <輸出目錄>}
mkdir -p "$out"
root=$(git rev-parse --show-toplevel)
repo=Carl-LQ/mstock
before_commit=5d438b6     # 這個 MR 開工時 main 的提交
reviewed_commit=5ab00d4   # 安全審查時這個分支的提交
work=$(mktemp -d "${TMPDIR:-/tmp}/accept.XXXXXX")
trap 'rm -rf "$work"' EXIT
gate_after="$root/.claude/hooks/mr-gate.sh"
gate_before="$work/gate-before.sh"
gate_reviewed="$work/gate-reviewed.sh"
git -C "$root" show "$before_commit:.claude/hooks/mr-gate.sh" > "$gate_before"
git -C "$root" show "$reviewed_commit:.claude/hooks/mr-gate.sh" > "$gate_reviewed"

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
row3() {  # row3 <指令> <main 上必須包含> <審查時必須包含> <修正後必須包含>
  local before reviewed after
  before=$(decide "$gate_before" "$1"); reviewed=$(decide "$gate_reviewed" "$1"); after=$(decide "$gate_after" "$1")
  printf '$ %s\n  main 上的關卡：%s\n  安全審查時的版本：%s\n  修正後：%s\n\n' "$1" "$before" "$reviewed" "$after"
  must_contain "main 上的關卡對「${1}」的反應" "$before" "$2"
  must_contain "審查時的版本對「${1}」的反應" "$reviewed" "$3"
  must_contain "修正後對「${1}」的反應" "$after" "$4"
}
{
  echo "情境：人在功能分支 feat/demo 上。下面每一條指令都交給關卡，問它可不可以執行。"
  echo "修正後的規則：只放行標準寫法「git push [-u] <遠端> <已存在的本機功能分支>」，認不得的一律先問。"
  echo "標準寫法必須是一個完整的指令：git 前面、git 與 push 之間不能有別的字，分支後面只能接 2>&1 與指令的結尾。"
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
  row 'git --git-dir .git push --force origin main'  "放行"   "$main"
  row "bash -c 'git push origin main'"               "放行"   "$odd"
  echo "## 不是推送的指令：不應該被當成推送"
  row 'git stash push -m 暫存'                       "放行"   "放行"
  echo
  echo "下面兩段多對照一個版本：安全審查時這個分支上的關卡（提交 ${reviewed_commit}）。"
  echo
  echo "## 安全審查找到的寫法：審查時的版本只看指令的一部分，會放行。應該先問"
  row3 'git push origin feat/demo 2>&1 --force'                       "要你確認" "放行" "$odd"
  row3 'git push origin feat/demo 2>&1 --force-with-lease | tail -3'  "要你確認" "放行" "$odd"
  row3 'git push origin feat/demo &>/dev/null --force'                "要你確認" "放行" "$odd"
  row3 'git push origin feat/demo >/dev/null main'                    "要你確認" "放行" "$main"
  row3 'git push origin feat/demo 2>&1 feat/demo:main'                "要你確認" "放行" "$odd"
  row3 'git push -f -o push origin feat/demo'                         "要你確認" "放行" "$odd"
  row3 'git push origin feat/demo 2>/dev/null +main'                  "放行"     "放行" "$odd"
  echo "## 同一類、這次一併找到的寫法：指令裡別處的東西改掉了推送的目的地或對象。應該先問"
  cfg='remote.origin.push=refs/heads/feat/demo:refs/heads/main'
  row3 "git -c $cfg push origin feat/demo"                            "放行" "放行" "$odd"
  row3 "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.push GIT_CONFIG_VALUE_0=refs/heads/feat/demo:refs/heads/main git push origin feat/demo" \
                                                                      "放行" "放行" "$odd"
  row3 "git \\"$'\n'"push origin main"                                "放行" "放行" "$main"
  row3 'git push origin Feat/Demo'                                    "放行" "放行" "$odd"
  git config remote.origin.push refs/heads/feat/demo:refs/heads/main
  echo "（下一條執行前，示範版本庫的設定檔加了 remote.origin.push = refs/heads/feat/demo:refs/heads/main）"
  row3 'git push origin feat/demo'                                    "放行" "放行" "設定了 remote.origin.push"
  git config --unset remote.origin.push
  git config push.default upstream; git config branch.feat/demo.remote origin; git config branch.feat/demo.merge refs/heads/main
  echo "（下一條執行前，示範版本庫的設定檔改成 push.default = upstream，而且 feat/demo 的上游是 origin 的 main）"
  row3 'git push origin feat/demo'                                    "放行" "放行" "上游是 refs/heads/main"
  git config --unset push.default; git config --unset branch.feat/demo.remote; git config --unset branch.feat/demo.merge
  echo "## 副作用，不是漏洞：前面帶代理伺服器設定的標準寫法"
  echo "它不會改變推送落在哪個分支，main 上的關卡放行沒有錯。現在只放行完整的標準寫法，所以它也會問。"
  row3 'HTTPS_PROXY=http://proxy.example:8080 git push -u origin feat/demo' "放行" "放行" "$odd"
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

# ---------------------------------------------------------------- 四、為什麼 git 前面的設定也要管
(
  r="$work/redirect"
  git init -q --bare "$r/remote.git"
  git init -q -b main "$r/local" && cd "$r/local"
  git commit -q --allow-empty -m "main 原本的提交"
  git remote add origin ../remote.git
  git push -q origin main
  git switch -q -c feat/x
  git commit -q --allow-empty -m "功能分支上還沒審查的提交"
  echo "情境：遠端是暫存資料夾裡的空版本庫（不連網路），已經有 main。人在功能分支 feat/x 上。"
  echo "下面這條推送，除了 git 與 push 之間多一個 -c 設定，其餘和標準寫法一模一樣。"
  echo
  echo "遠端的 main 原本是：$(git -C ../remote.git log -1 --format='%h %s' main)"
  echo
  echo "\$ git -c remote.origin.push=refs/heads/feat/x:refs/heads/main push origin feat/x"
  git -c remote.origin.push=refs/heads/feat/x:refs/heads/main push origin feat/x 2>&1 | sed 's/^/  /'
  echo
  now=$(git -C ../remote.git log -1 --format='%h %s' main)
  echo "遠端的 main 現在是：${now}"
  must_be "推送之後遠端 main 的提交" "$(git -C ../remote.git rev-parse main)" "$(git rev-parse feat/x)"
  echo
  echo "結論：功能分支被推到了遠端的 main。所以關卡只放行 git 前面、git 與 push 之間什麼都沒有的寫法。"
  echo
  echo "## 設定寫在版本庫的設定檔裡，指令本身就是標準寫法"
  git -C ../remote.git update-ref refs/heads/main "$(git rev-parse main)"
  git config push.default upstream; git config branch.feat/x.remote origin; git config branch.feat/x.merge refs/heads/main
  echo "先把遠端的 main 改回：$(git -C ../remote.git log -1 --format='%h %s' main)"
  echo "設定檔裡：push.default = $(git config push.default)；feat/x 的上游 = $(git config branch.feat/x.remote) 的 $(git config branch.feat/x.merge)"
  echo
  echo "\$ git push origin feat/x"
  git push origin feat/x 2>&1 | sed 's/^/  /'
  echo
  echo "遠端的 main 現在是：$(git -C ../remote.git log -1 --format='%h %s' main)"
  must_be "設定檔改了上游時，遠端 main 的提交" "$(git -C ../remote.git rev-parse main)" "$(git rev-parse feat/x)"
  echo
  echo "結論：指令一字不差是標準寫法，功能分支照樣落在遠端的 main。所以關卡放行標準寫法之前，"
  echo "還要看 remote.<遠端>.push 與 push.default、分支的上游這兩組設定。"
) > "$out/push-redirect.txt"
