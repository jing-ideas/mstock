#!/usr/bin/env bash
# MR 關卡的自我測試：在暫存的版本庫裡逐一演練各種情境，確認該擋的擋、該放的放。
# 修改 mr-gate.sh 之後必須執行。scripts/verify.sh 也會自動執行它。
set -u

gate="$(cd "$(dirname "$0")" && pwd)/mr-gate.sh"
command -v jq >/dev/null 2>&1 || { echo "需要 jq 才能執行這個測試"; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/mr-gate-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
mkdir -p "$repo" && cd "$repo" || exit 1
git init -q -b main
git config user.email test@example.com
git config user.name test
git config commit.gpgsign false

pass=0; failed=0

# 把一條指令包成 hook 會收到的 JSON，回傳 allow / deny / ask。
decide() {
  local out code
  out=$(jq -cn --arg c "$1" --arg d "$repo" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
        | CLAUDE_PROJECT_DIR="$repo" bash "$gate" hook 2>/dev/null)
  code=$?
  if [ "$code" -eq 2 ]; then echo deny
  elif [ "$code" -eq 0 ] && printf '%s' "$out" | grep -q '"permissionDecision":"ask"'; then echo ask
  elif [ "$code" -eq 0 ]; then echo allow
  else echo "error($code)"; fi
}

expect() {  # expect <預期> <情境說明> <指令>
  local got
  got=$(decide "$3")
  if [ "$got" = "$1" ]; then pass=$((pass + 1))
  else failed=$((failed + 1)); printf '  不符  %s：預期 %s，實際 %s\n' "$2" "$1" "$got"; fi
}

expect_mark() {  # expect_mark <ok|fail> <情境說明>
  local code
  bash "$gate" mark >/dev/null 2>&1; code=$?
  if { [ "$1" = ok ] && [ "$code" -eq 0 ]; } || { [ "$1" = fail ] && [ "$code" -ne 0 ]; }; then
    pass=$((pass + 1))
  else failed=$((failed + 1)); printf '  不符  %s：預期 %s，實際結束碼 %s\n' "$2" "$1" "$code"; fi
}

commit() { git add -A && git commit -q -m "$1"; }

# 每種寫法只缺一樣東西，這樣每條蓋章規則都被單獨測到。
write_doc() {  # write_doc <檔案> <filled|unfilled|norisk|nosection|noresult>
  mkdir -p docs/mr
  {
    echo "# MR：測試"
    [ "$2" = norisk ] || echo "- 風險等級：中　理由：測試"
    echo "## 4. 驗證計畫與證據"
    if [ "$2" = unfilled ]; then echo "| 1 | 算得對 | 手算對照 | pytest | （待填） |"
    else echo "| 1 | 算得對 | 手算對照 | pytest | 3 passed |"; fi
    echo "## 5. 這些檢查抓不到什麼"
    echo "## 6. 需要你親自看或驗證的"
    [ "$2" = nosection ] || echo "## 7. 自審結果"
    [ "$2" = noresult ] || echo "共 2 個發現：已修 2"
    echo "## 8. 風險與還原"
  } > "$1"
}

# --- 主分支上的提交
expect allow "版本庫還沒有任何提交時，可以在 main 做第一次提交" 'git commit -m "init"'
echo a > a.txt; commit init
expect deny  "已有提交後，不能直接在 main 提交"                'git commit -m "x"'
expect deny  "加上 -C 選項也一樣擋"                            'git -C . commit -m "x"'
expect deny  "接在其他指令後面也擋"                            'git add -A && git commit -m "x"'
expect deny  "用完整路徑呼叫 git 也擋"                         '/usr/bin/git commit -m "x"'
expect ask   "在 main 上 cherry-pick 要使用者確認"             'git cherry-pick abc1234'
expect ask   "在 main 上 revert 要使用者確認"                  'git revert HEAD'
expect ask   "在 main 上 reset --hard 要使用者確認"            'git reset --hard feat/x'
expect allow "放棄 cherry-pick 不受限制"                       'git cherry-pick --abort'
expect allow "同一行先開新分支再提交，放行"                    'git switch -c feat/y && git commit -m "x"'
expect allow "無關的指令放行"                                  'ls -la'
expect allow "只是印出含有 git commit 的文字，放行"            'echo "git commit on main"'

# --- 功能分支
git switch -q -c feat/x
expect allow "在功能分支上提交，放行"                          'git commit -m "x"'
expect deny  "同一行先切回 main 再提交，擋下"                  'git switch main && git commit -m "x"'
echo b > b.txt; commit work

# --- 蓋章的條件
expect_mark fail "沒有 MR 說明不能蓋章"
write_doc docs/mr/feat-x.md unfilled; commit "doc 未填"
expect_mark fail "MR 說明還有（待填）不能蓋章"
write_doc docs/mr/feat-x.md norisk; commit "doc 沒寫風險等級"
expect_mark fail "MR 說明沒寫風險等級不能蓋章"
write_doc docs/mr/feat-x.md nosection; commit "doc 缺章節"
expect_mark fail "MR 說明缺少必要章節不能蓋章"
write_doc docs/mr/feat-x.md noresult; commit "doc 沒寫自審結果"
expect_mark fail "MR 說明沒寫自審結果不能蓋章"
write_doc docs/mr/feat-x.md filled
expect_mark fail "有未提交的變更不能蓋章"
commit "doc 填好"

# --- 未蓋章時的合併與提 MR
expect deny  "未蓋章不能提 MR"                                 'gh pr create --fill'
git switch -q main
expect deny  "未蓋章的分支不能合併進 main"                     'git merge --no-ff feat/x'
expect allow "放棄合併不受限制"                                'git merge --abort'
expect_mark fail "在 main 上不能蓋章"

# --- 蓋章後
git switch -q feat/x
expect_mark ok "條件齊全時可以蓋章"
expect allow "已蓋章可以提 MR"                                 'gh pr create --fill'
expect allow "把 main 合併進功能分支（同步），放行"            'git merge main'
expect allow "在功能分支上 rebase 到 main，放行"               'git rebase main'
expect allow "推送功能分支，放行"                              'git push -u origin feat/x'
expect ask   "強制推送要使用者確認"                            'git push --force origin feat/x'
expect ask   "同一行先切回 main 再合併已蓋章分支，要使用者確認" 'git switch main && git merge --no-ff feat/x'
git switch -q main
expect ask   "已蓋章的分支合併進 main，要使用者確認"           'git merge --no-ff feat/x'
expect ask   "合併訊息裡的文字不影響判斷"                      'git merge --no-ff -m "merge main things" feat/x'
expect deny  "看不出合併對象時擋下"                            'git merge --no-ff "$BRANCH"'
expect ask   "推送 main 要使用者確認"                          'git push origin main'
expect ask   "在代管平台上合併要使用者確認"                    'gh pr merge 12 --squash'

# --- 蓋章後又有新提交：章失效
git switch -q feat/x
echo c > c.txt; commit "蓋章後的新提交"
expect deny  "蓋章後有新提交，不能提 MR"                       'gh pr create --fill'
git switch -q main
expect deny  "蓋章後有新提交，不能合併"                        'git merge --no-ff feat/x'

# --- 真的合併時：合併提交可以落在 main
git switch -q feat/x && bash "$gate" mark >/dev/null 2>&1
git switch -q main && git merge -q --no-ff --no-commit feat/x 2>/dev/null
expect allow "合併進行中，完成合併的提交放行"                  'git commit -m "merge feat/x"'

printf 'MR 關卡自我測試：%d 項通過，%d 項不符\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
