#!/usr/bin/env bash
# MR 關卡：確保提 MR 或合併之前，「目前這個提交」已經走完自審流程。
#
#   mr-gate.sh hook     由 Claude Code 的 PreToolUse hook 呼叫，從標準輸入讀取 JSON
#   mr-gate.sh mark     自審完成後呼叫：檢查 MR 說明與基線，然後為目前提交蓋章
#   mr-gate.sh status   顯示目前分支的蓋章狀態
#
# 三條規則：
#   1. 不在主分支上直接提交（第一次提交與合併提交除外）。
#   2. 分支沒有蓋章，或蓋章之後又有新提交，就不能提 MR，也不能合併進主分支。
#   3. 合併進主分支、推送主分支、強制推送，一律交給使用者本人確認。
#
# 章蓋在 .git/mr-gate/ 裡，不進版本庫，也不會弄髒工作區。
# 這支腳本與專案無關。專案若要改預設值，在 .claude/mr.conf 覆寫下面四個變數。

set -u

MAIN_BRANCH="main"                 # 受保護的主分支
MR_DOC_DIR="docs/mr"               # MR 說明：<MR_DOC_DIR>/<分支名，斜線換成連字號>.md
BASELINE_CMD="scripts/verify.sh"   # 一鍵基線檢查
PLACEHOLDER="（待填）"              # MR 說明樣板中代表「還沒填」的記號

say()  { printf '%s\n' "$*" >&2; }
die()  { say "MR 關卡：$*"; exit 1; }
slug() { printf '%s' "$1" | tr '/' '-'; }

enter_repo() {
  cd "${1:-$PWD}" 2>/dev/null || return 1
  local top
  top=$(git rev-parse --show-toplevel 2>/dev/null) || return 1
  cd "$top" || return 1
  # shellcheck disable=SC1091
  [ -f .claude/mr.conf ] && . ./.claude/mr.conf
  return 0
}

stamp_file() { printf '%s/mr-gate/%s' "$(git rev-parse --git-common-dir)" "$(slug "$1")"; }

# 章存在，而且等於該分支最新的提交，才算通過。
stamp_ok() {
  local tip stamp
  tip=$(git rev-parse --verify -q "$1^{commit}" 2>/dev/null) || return 1
  stamp=$(cat "$(stamp_file "$1")" 2>/dev/null) || return 1
  [ "$tip" = "$stamp" ]
}

# ---------------------------------------------------------------- hook 模式

deny() { say "MR 關卡：$*"; exit 2; }

ask() {
  if command -v jq >/dev/null 2>&1; then
    jq -cn --arg r "$*" \
      '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r}}'
  else
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"MR gate: needs your confirmation"}}\n'
  fi
  exit 0
}

CMD=""
has() { printf '%s\n' "$CMD" | grep -Eq -- "$1"; }

hook() {
  local input cwd=""
  input=$(cat)
  if command -v jq >/dev/null 2>&1; then
    CMD=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)
    cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
  else
    CMD=$input
  fi
  case "$CMD" in *git*|*gh*|*glab*) ;; *) exit 0 ;; esac
  enter_repo "${CLAUDE_PROJECT_DIR:-${cwd:-$PWD}}" || exit 0

  # S：一個指令的開頭（行首，或接在 ; & | ( 之後）。
  # G：git（可帶路徑，例如 /usr/bin/git）加上可能的 -C、-c 選項。
  local S='(^|[;&|({]|\$\()[[:space:]]*'
  local G="${S}([^[:space:];&|]*/)?git([[:space:]]+-[cC][[:space:]]+[^[:space:]]+)*[[:space:]]+"

  # 判斷指令實際作用在哪個分支。同一行先切換分支再操作時，以切換後的分支為準。
  local current effective
  current=$(git symbolic-ref --short -q HEAD || true)
  effective=$current
  if has "${G}(checkout[[:space:]]+-[bB]|switch[[:space:]]+-[cC])[[:space:]]"; then
    effective="(新分支)"
  elif has "${G}(checkout|switch)[[:space:]]+${MAIN_BRANCH}([[:space:];&|]|$)"; then
    effective=$MAIN_BRANCH
  fi

  # 規則 1：不在主分支上直接提交。
  if has "${G}commit([[:space:]]|$)" && [ "$effective" = "$MAIN_BRANCH" ] \
     && git rev-parse --verify -q HEAD >/dev/null 2>&1 \
     && [ ! -f "$(git rev-parse --git-dir)/MERGE_HEAD" ]; then
    deny "不要直接在 ${MAIN_BRANCH} 上提交。請先開分支（git switch -c <類型>/<名稱>），再依 mr 技能的流程進行。"
  fi

  # 規則 2a：提 MR 之前，目前分支必須已蓋章。
  if has "${S}(gh[[:space:]]+pr|glab[[:space:]]+mr)[[:space:]]+create"; then
    stamp_ok "$current" || deny "分支 ${current} 尚未完成自審，或自審之後又有新提交。請先執行 mr 技能的收尾流程，最後用 .claude/hooks/mr-gate.sh mark 蓋章。"
  fi

  # 規則 2b 與 3：合併進主分支。
  if has "${G}merge([[:space:]]|$)" && [ "$effective" = "$MAIN_BRANCH" ] \
     && ! has "${G}merge[[:space:]]+--(abort|continue|quit)"; then
    local plain rest tok found="" missing=""
    # 先拿掉引號內的文字（例如合併訊息），再取出 merge 後面的參數。
    plain=$(printf '%s\n' "$CMD" | sed -e 's/"[^"]*"//g' -e "s/'[^']*'//g")
    rest=$(printf '%s\n' "$plain" | grep -E -- "${G}merge" | head -n 1 \
           | sed -e 's/.*[[:space:]]merge[[:space:]]\{1,\}//' -e 's/[;&|].*//')
    set -f
    for tok in $rest; do
      case "$tok" in -*) continue ;; esac
      if git rev-parse --verify -q "$tok^{commit}" >/dev/null 2>&1; then
        found="$found $tok"
        stamp_ok "$tok" || missing="$missing $tok"
      fi
    done
    set +f
    [ -n "$found" ] || deny "看不出要合併哪個分支。請直接寫出分支名，例如：git merge --no-ff feat/xxx"
    [ -z "$missing" ] || deny "分支${missing} 尚未完成自審，或自審之後又有新提交，不能合併進 ${MAIN_BRANCH}。請先執行 mr 技能的收尾流程並蓋章。"
    ask "合併到 ${MAIN_BRANCH} 需要你本人確認。分支${found} 已通過自審。MR 說明在 ${MR_DOC_DIR}/ 底下。"
  fi

  # 規則 3：其他會直接改動主分支歷史的操作（不經過 commit 或 merge 也能讓提交落在主分支）。
  if [ "$effective" = "$MAIN_BRANCH" ] \
     && has "${G}(cherry-pick|revert|rebase|pull|am|reset[[:space:]]+--hard)([[:space:]]|$)" \
     && ! has "${G}(cherry-pick|revert|rebase|am)[[:space:]]+--(abort|continue|quit|skip)"; then
    ask "這個操作會直接改動 ${MAIN_BRANCH} 的歷史，需要你本人確認。"
  fi

  # 規則 3：在代管平台上合併、強制推送、推送主分支。
  if has "${S}(gh[[:space:]]+pr|glab[[:space:]]+mr)[[:space:]]+merge"; then
    ask "在代管平台上合併 MR 需要你本人確認。"
  fi
  if has "${G}push([[:space:]]|$)"; then
    if has "${G}push.*[[:space:]](--force|--force-with-lease|-f)([[:space:]=]|$)"; then
      ask "強制推送會改寫遠端歷史，需要你本人確認。"
    fi
    if [ "$effective" = "$MAIN_BRANCH" ] || has "${G}push.*[[:space:]:]${MAIN_BRANCH}([[:space:]]|$)"; then
      ask "推送 ${MAIN_BRANCH} 到遠端需要你本人確認。"
    fi
  fi
  exit 0
}

# ---------------------------------------------------------------- mark 模式

mark() {
  enter_repo "$PWD" || die "這裡不是 git 版本庫"
  local branch doc unfilled h
  branch=$(git symbolic-ref --short -q HEAD) || die "目前不在任何分支上"
  [ "$branch" != "$MAIN_BRANCH" ] || die "目前在 ${MAIN_BRANCH} 上。蓋章只用於功能分支。"
  [ -z "$(git status --porcelain)" ] || die "還有未提交的變更。章是蓋在提交上的，請先全部提交。"

  doc="${MR_DOC_DIR}/$(slug "$branch").md"
  git ls-files --error-unmatch "$doc" >/dev/null 2>&1 || die "找不到已提交的 MR 說明：${doc}"

  unfilled=$(grep -nF -- "$PLACEHOLDER" "$doc" || true)
  if [ -n "$unfilled" ]; then
    say "$unfilled"
    die "MR 說明還有沒填的地方（上面列出的行）。沒有證據的項目不能留白，也不能寫成已驗證。"
  fi
  for h in '## 4.' '## 5.' '## 6.' '## 7.' '## 8.'; do
    grep -qF -- "$h" "$doc" || die "MR 說明缺少章節：${h}"
  done
  grep -Eq '風險等級：[[:space:]]*(低|中|高)' "$doc" || die "MR 說明沒有寫明風險等級（低／中／高）"
  grep -Eq '共[[:space:]]*[0-9]+[[:space:]]*個發現|沒有發現' "$doc" \
    || die "MR 說明第 7 節沒有寫自審結果。請寫「共 N 個發現：…」或「沒有發現」。"

  if [ -x "$BASELINE_CMD" ]; then
    "$BASELINE_CMD" || die "基線檢查沒有通過，不能蓋章。"
  fi

  mkdir -p "$(dirname "$(stamp_file "$branch")")"
  git rev-parse HEAD > "$(stamp_file "$branch")"
  printf 'MR 關卡：已為 %s 的提交 %s 蓋章。之後若再有新提交，需要重新自審並蓋章。\n' \
    "$branch" "$(git rev-parse --short HEAD)"
}

status() {
  enter_repo "$PWD" || die "這裡不是 git 版本庫"
  local branch
  branch=$(git symbolic-ref --short -q HEAD || echo "(不在分支上)")
  printf '分支：%s\n目前提交：%s\n' "$branch" "$(git rev-parse --short HEAD 2>/dev/null || echo 無)"
  if stamp_ok "$branch"; then
    printf '蓋章狀態：已蓋章，與目前提交一致\n'
  elif [ -f "$(stamp_file "$branch")" ]; then
    printf '蓋章狀態：章已過期（蓋章之後有新提交）\n'
  else
    printf '蓋章狀態：尚未蓋章\n'
  fi
}

case "${1:-}" in
  hook)   hook ;;
  mark)   mark ;;
  status) status ;;
  *)      say "用法：mr-gate.sh hook|mark|status"; exit 64 ;;
esac
