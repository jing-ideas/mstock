#!/usr/bin/env bash
# MR 關卡：確保提 MR 或合併之前，「目前這個提交」已經走完自審流程。
#
#   mr-gate.sh hook       由 Claude Code 的 PreToolUse hook 呼叫，從標準輸入讀取 JSON
#   mr-gate.sh evidence   執行這個 MR 的驗收腳本產生成果證據，並記下證據對應的提交
#   mr-gate.sh mark       自審完成後呼叫：檢查 MR 說明、成果證據與基線，然後為目前提交蓋章
#   mr-gate.sh status     顯示目前分支的蓋章狀態
#
# 三條規則：
#   1. 不在主分支上直接提交（第一次提交與合併提交除外）。
#   2. 分支沒有蓋章，或蓋章之後又有新提交，就不能提 MR，也不能合併進主分支。
#   3. 合併進主分支，交給使用者本人確認。
#      推送只放行一種標準寫法：git push [-u] <遠端> <已存在的本機功能分支>。
#      其餘的推送（主分支、強制推送、認不得的寫法）一律交給使用者本人確認。
#
# hook 模式判斷「指令作用在哪裡」的原則：只認得出來的才放行，認不得的一律問使用者。
#   - 專案版本庫由 CLAUDE_PROJECT_DIR 決定，設定檔（.claude/mr.conf）只從那裡載入。
#     指令的 cwd 只有在它屬於同一個版本庫（同一個 git common dir，也就是專案的某個 worktree）
#     時才採用，用來決定檢查哪個分支；在別的版本庫裡不採用，它的分支與設定都不能替本專案放行。
#   - 指令自己換了資料夾或版本庫（cd、pushd、git -C、--git-dir、--work-tree、GIT_DIR=…），
#     關卡不解析目標，一律問使用者。
#
# 成果證據：每個 MR 要從使用者看得到的地方（畫面、指令輸出、報告）拿出證據。
# 證據由 MR 自己的驗收腳本產生，放在 <MR_DOC_DIR>/<分支名>/ 底下。
# 關卡記下兩件事：證據是在哪個提交上取得的，以及證據資料夾當時的內容。
# 之後程式改過，或資料夾的內容與當時不同，證據就不算數，必須重新取得才能蓋章。
#
# 章與證據的紀錄放在 .git 裡，不進版本庫，也不會弄髒工作區。
# 這支腳本與專案無關。專案若要改預設值，在 .claude/mr.conf 覆寫下面的變數。

set -u

MAIN_BRANCH="main"                 # 受保護的主分支
MR_DOC_DIR="docs/mr"               # MR 說明：<MR_DOC_DIR>/<分支名，斜線換成連字號>.md；成果證據在同名資料夾
BASELINE_CMD="scripts/verify.sh"   # 一鍵基線檢查。找不到或不能執行時拒絕蓋章；沒有基線檢查的專案明確設成空字串
PLACEHOLDER="（待填"                # 樣板中代表「還沒填」的記號。不含右括號，「（待填）」與「（待填：…）」都算
ACCEPT_SCRIPT="accept.sh"          # 驗收腳本的檔名，放在成果證據資料夾裡
NO_OUTCOME="使用者看得到的變化：無"   # 沒有任何看得見的成果時，在「成果驗收」一節寫這句並說明理由
NEUTRAL_PATHS=""                   # 取得證據之後仍可改動、不會讓證據過時的路徑。預設只有 MR 說明目錄。
                                   # 以空白分隔，用 git 的 glob 寫法：* 不跨目錄，** 跨目錄。寧可少列。

say()  { printf '%s\n' "$*" >&2; }
die()  { say "MR 關卡：$*"; exit 1; }
slug() { printf '%s' "$1" | tr '/' '-'; }

# enter_repo <資料夾> [<設定檔來源>]：進入資料夾所屬版本庫的根目錄，並載入 .claude/mr.conf。
# 設定檔是會被 source 執行的，只能從信任的版本庫載入：省略第二個參數時從進入的版本庫載入，
# 寫了資料夾就改從那個資料夾所屬的版本庫載入，寫 - 就不載入（用預設值）。
enter_repo() {
  cd "${1:-$PWD}" 2>/dev/null || return 1
  local top conf_top
  top=$(git rev-parse --show-toplevel 2>/dev/null) || return 1
  cd "$top" || return 1
  conf_top=$top
  case "${2:-}" in
    "") ;;
    -)  return 0 ;;
    *)  conf_top=$(git -C "$2" rev-parse --show-toplevel 2>/dev/null) || return 1 ;;
  esac
  # shellcheck disable=SC1091
  [ -f "$conf_top/.claude/mr.conf" ] && . "$conf_top/.claude/mr.conf"
  return 0
}

# 資料夾所屬版本庫的 git common dir（各 worktree 共用的那個 .git），取實體路徑。
# 只查詢，不 source 任何東西：這一步用來決定「信不信這個資料夾」，不能執行它的任何內容。
common_dir_of() {  # common_dir_of <資料夾>
  local d
  [ -n "${1:-}" ] || return 1
  d=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  [ -n "$d" ] || return 1
  (cd "$d" 2>/dev/null && pwd -P)
}

stamp_file() { printf '%s/mr-gate/%s' "$(git rev-parse --git-common-dir)" "$(slug "$1")"; }

evidence_dir()   { printf '%s/%s' "$MR_DOC_DIR" "$(slug "$1")"; }
evidence_stamp() { printf '%s/mr-gate-evidence/%s' "$(git rev-parse --git-common-dir)" "$(slug "$1")"; }

# MR 說明的章節是二級標題，可帶編號，例如「## 8. 自審結果」。標題要以章節名稱開頭才算。
# has_section 與 section_of 用同一條規則，免得「章節存在」與「章節內文」認的不是同一節。
section_re()  { printf '^## ([0-9]+[.] )?%s' "$1"; }
has_section() { grep -Eq -- "$(section_re "$2")" "$1"; }
# 印出某個章節的內文：從該標題的下一行，到下一個二級標題之前。
section_of()  { awk -v re="$(section_re "$2")" '/^## /{p = ($0 ~ re); next} p' "$1"; }

# 證據資料夾此刻的內容雜湊，等同於全部提交之後 git 為這個資料夾記錄的 tree。
evidence_tree() {
  local index tree rc
  index=$(mktemp "${TMPDIR:-/tmp}/mr-index.XXXXXX") || return 1
  rm -f "$index"   # 只借用檔名，索引檔要由 git 自己建立
  tree=$(GIT_INDEX_FILE="$index" git add -A -- "$1" >/dev/null 2>&1 \
         && GIT_INDEX_FILE="$index" git write-tree --prefix="$1/" 2>/dev/null); rc=$?
  rm -f "$index"
  [ "$rc" -eq 0 ] && [ -n "$tree" ] && printf '%s\n' "$tree"
}

# 從標準輸入的 Markdown 取出所有相對連結（含圖片）的目標，一行一個。網址與頁內錨點不算。
# 目標取到第一個空白為止，所以 ![圖](路徑 "標題") 這種帶標題的寫法也抓得到。
# 路徑裡多餘的「/./」與重複的斜線會先拿掉，同一個檔案只會有一種寫法。
doc_links() {
  grep -oE '\]\([^)]*\)' \
    | sed -e 's/^](//' -e 's/)$//' -e 's/^[[:space:]]*<\{0,1\}//' -e 's/[[:space:]>].*$//' \
          -e 's/[#?].*$//' -e ':again' -e 's|/\./|/|' -e 'tagain' -e 's|//*|/|g' -e 's|^\./||' \
    | grep -Ev '^([a-zA-Z][a-zA-Z0-9+.-]*:|$)' || true
}

# 連結目標是不是證據資料夾裡的檔案。驗收腳本本身、資料夾本身、含 .. 的路徑都不算。
is_evidence_link() {  # is_evidence_link <分支名換成連字號後的資料夾名> <連結目標>
  case "$2" in
    *..*) return 1 ;;
    "$1/${ACCEPT_SCRIPT}") return 1 ;;
    "$1"/?*) return 0 ;;
  esac
  return 1
}

# 證據資料夾裡 git 會收進版本庫的檔案（已追蹤的，加上未追蹤且沒被忽略的），一行一個。
evidence_files() { git -c core.quotePath=false ls-files --cached --others --exclude-standard -- "$1"; }

# 工作區中，MR 說明目錄以外的未提交變更。
dirty_outside_docs() { git status --porcelain --untracked-files=all -- . ":(exclude)${MR_DOC_DIR}"; }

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
    # 沒有 jq 時自己跳脫反斜線與雙引號，換行與定位字元換成空格。
    local r=$*
    r=${r//\\/\\\\}; r=${r//\"/\\\"}; r=${r//$'\n'/ }; r=${r//$'\t'/ }
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"%s"}}\n' "$r"
  fi
  exit 0
}

CMD=""
has() { printf '%s\n' "$CMD" | grep -Eq -- "$1"; }

# 標準寫法的推送：一個完整的指令，只有「git push [-u] <遠端> <分支>」，後面最多接 2>&1。
#   - 前面是指令的開頭：整條指令的開頭，或接在 ; && || | ( 換行之後，而且這些符號沒有被反斜線跳脫、
#     也不是 >| 這種重導向的一部分。git 前面不能有別的字：環境變數可以改掉 git 的設定。
#   - git 與 push 之間什麼都沒有：-c、-C 這類全域選項可以改掉推送的目的地或換一個版本庫。
#   - 各段之間只能是空格或定位字元。換行在 shell 裡是指令的分隔，不是空白。
#   - 遠端只能是名字，不能是網址、路徑或選項。分支的第一個字不能是連字號：git 會把 -f 當成選項。
#   - 分支後面緊接著指令的結尾：行尾，或 ; && || | )。其他東西（例如 &> 之後的 --force）一概不認。
# 群組：1 前面的文字，2 指令開頭的符號，7 遠端，8 分支，10 指令結尾的符號。
NL='
'
ROUTINE_PUSH='^(.*)(^|(^|[^\\>])(;|&&|[|]|[(]|'"$NL"'))[[:blank:]]*git[[:blank:]]+push[[:blank:]]+((-u|--set-upstream)[[:blank:]]+)?([A-Za-z0-9][A-Za-z0-9._-]*)[[:blank:]]+([A-Za-z0-9_][A-Za-z0-9._/-]*)([[:blank:]]+2>&1)?[[:blank:]]*($|[;)'"$NL"']|&&|[|])'
# [^\\>] 代表「不是反斜線，也不是 >」。反斜線寫兩次，不論方括號裡的反斜線被當成一般字元還是跳脫字元，意思都一樣。

# 標準寫法裡的分支必須是已存在的本機分支，而且不是主分支。用 for-each-ref 比對完整的名字：
# 在不分大小寫的檔案系統上，show-ref 會把 MAIN、Feat/X 當成 main、feat/x。
routine_branch() {  # routine_branch <分支>
  [ "$1" != "$MAIN_BRANCH" ] && [ "$(git for-each-ref --format='%(refname)' "refs/heads/$1")" = "refs/heads/$1" ]
}

# 指令是不是關卡要判斷的種類：提交、合併、改寫歷史、推送，以及在代管平台上建立或合併 MR。
# 粗略偵測，寧可多抓：多抓只是多問一次，漏抓會讓規則被繞過。git 與子指令之間可以隔著任何選項。
JOINED=""
GATED_GIT='(^|[^[:alnum:]_.-])git[^;&|]*[[:space:]](commit|merge|cherry-pick|revert|rebase|pull|am|reset|push)([[:space:]]|$)'
GATED_HOST='(^|[^[:alnum:]_.-])(gh|glab)[^;&|]*[[:space:]](pr|mr)[[:space:]]+([^;&|]*[[:space:]])?(create|merge)([[:space:]]|$)'
hasj() { printf '%s\n' "$JOINED" | grep -Eq -- "$1"; }
is_gated() { hasj "$GATED_GIT" || hasj "$GATED_HOST"; }

# 指令自己換了資料夾或版本庫：cd、pushd、popd，git 的 -C、--git-dir、--work-tree（env 的 --chdir 也算），
# 以及 GIT_DIR、GIT_COMMON_DIR、GIT_WORK_TREE 這類指定位置的環境變數。這裡不解析目標資料夾，只認得「有換」。
DIR_SWITCH='(^|[^[:alnum:]_./-])(cd|pushd|popd)([^[:alnum:]_./-]|$)|(^|[[:space:]])(-C([[:space:]]|$)|--(git-dir|work-tree|chdir)([=[:space:]]|$))|(^|[^[:alnum:]_])GIT_[A-Z_]*(DIR|TREE)='

# 提 MR 時指定了別的分支或倉庫（--head、-H、--repo、-R；glab 是 --source-branch、-s）。
# 短選項可以合併或黏著值（-fH、-Rowner/repo），所以只要單破折號的字裡有 H、R、s 就算。
PR_RETARGET='(^|[[:space:]])(--(head|repo|source-branch)([=[:space:]]|$)|-[A-Za-z]*[HRs])'

hook() {
  local input cwd=""
  input=$(cat)
  if command -v jq >/dev/null 2>&1; then
    CMD=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)
    cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
  else
    # 沒有 jq 就讀不出指令與 cwd，所有規則都沒辦法判斷。不能把整段 JSON 當成指令去比對
    # （那樣每條規則都會失效）。輸入裡提到 git、gh、glab 的一律要使用者確認。
    case "$input" in
      *git*|*gh*|*glab*) ask "找不到 jq，關卡讀不出指令內容，沒辦法判斷這條指令，需要你本人確認。請安裝 jq。" ;;
    esac
    exit 0
  fi
  case "$CMD" in *git*|*gh*|*glab*) ;; *) exit 0 ;; esac

  # S：一個指令的開頭（行首，或接在 ; & | ( 之後）。
  # G：git（可帶路徑，例如 /usr/bin/git）加上可能的 -C、-c 選項。
  local S='(^|[;&|({]|\$\()[[:space:]]*'
  local G="${S}([^[:space:];&|]*/)?git([[:space:]]+-[cC][[:space:]]+[^[:space:]]+)*[[:space:]]+"

  # 先照 shell 的規則把跳脫的換行接起來：「git \」與下一行的「-C」是同一個指令。
  JOINED=${CMD//"\\$NL"/}

  # 指令自己換了資料夾或版本庫，就不能假設它作用在 cwd 或專案版本庫目前的分支上。
  # 關卡不解析目標資料夾（寫法列舉不完），凡是關卡要判斷的指令，只要出現任何換資料夾的寫法就問。
  if is_gated && hasj "$DIR_SWITCH"; then
    ask "這條指令自己換了資料夾或版本庫（cd、pushd、git -C、--git-dir、--work-tree、GIT_DIR 等），關卡不解析目標，沒辦法知道它作用在哪個分支，需要你本人確認。"
  fi

  # 判斷要檢查哪個版本庫、哪個分支。信任的依據是 CLAUDE_PROJECT_DIR 指向的專案版本庫：
  #   - 設定檔只從專案版本庫載入。cwd 所在的版本庫若不是專案，不能因為對話 cd 進去就執行它的設定檔，
  #     也不能拿它的分支、git 設定替本專案放行。
  #   - cwd 只有在屬於同一個版本庫（git common dir 相同，也就是專案的某個 worktree）時才採用：
  #     桌面版的 worktree 對話，以及對話中途切換 worktree 之後，CLAUDE_PROJECT_DIR 仍指向主資料夾，
  #     只有 cwd 跟著指令走。先看 CLAUDE_PROJECT_DIR 的話，會拿主資料夾的分支判斷 worktree 裡的指令：
  #     可能誤擋 worktree 裡的提交，也可能讓還沒蓋章的分支提出 MR。
  #   - 其餘情況（cwd 是空的、不在任何版本庫、屬於別的版本庫）用專案版本庫本身。
  # CLAUDE_PROJECT_DIR 沒設、或不是版本庫，才退回 cwd，再退回這個行程自己所在的資料夾；
  # 這兩個沒有信任的依據，所以不載入它們的設定檔（用預設值）。
  # 退路的值都要先確定不是空的：enter_repo 收到空字串時會改用 ${PWD}，等於跳過了後面的退路。
  # started 要在第一次進入資料夾之前記下來：失敗的 enter_repo 可能已經 cd 到別處。
  local started=$PWD proj=${CLAUDE_PROJECT_DIR:-} proj_common cwd_common target found=""
  if [ -n "$proj" ] && proj_common=$(common_dir_of "$proj"); then
    target=$proj
    if [ -n "$cwd" ] && cwd_common=$(common_dir_of "$cwd") && [ "$cwd_common" = "$proj_common" ]; then
      target=$cwd
    fi
    enter_repo "$target" "$proj" && found=1
  fi
  if [ -z "$found" ]; then
    if [ -n "$cwd" ] && enter_repo "$cwd" -; then found=1
    elif enter_repo "$started" -; then found=1
    fi
  fi
  if [ -z "$found" ]; then
    # 哪裡都找不到版本庫：不知道指令作用在哪個分支。關卡要判斷的指令問使用者，其他照放行。
    ! is_gated || ask "找不到版本庫（CLAUDE_PROJECT_DIR、指令的 cwd、行程所在的資料夾都不是），關卡沒辦法判斷這條指令作用在哪個分支，需要你本人確認。"
    exit 0
  fi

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

  # 規則 2a 的前提：章是蓋在「目前分支」上的，所以只認得「gh pr create」（glab 是 glab mr create）這個標準寫法。
  # 帶了指定別的分支或倉庫的選項（--head、-H、--repo、-R），或寫法認不得（例如 gh -R … pr create、
  # gh pr -R … create、帶路徑的 gh），提出去的 MR 就不一定是目前分支，章不能當根據，要使用者確認。
  local pr_create="${S}([^[:space:];&|]*/)?(gh|glab)[[:space:]]+([^;&|]*[[:space:]])?(pr|mr)[[:space:]]+([^;&|]*[[:space:]])?create([[:space:]]|\$)"
  if hasj "$pr_create" && { hasj "$PR_RETARGET" || ! has "${S}(gh[[:space:]]+pr|glab[[:space:]]+mr)[[:space:]]+create"; }; then
    ask "這條提 MR 的指令指定了別的分支或倉庫，或寫法認不得（標準寫法是 gh pr create）。蓋章是蓋在目前分支上的，沒辦法當根據，需要你本人確認。"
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

  # 規則 3：在代管平台上合併。
  if has "${S}(gh[[:space:]]+pr|glab[[:space:]]+mr)[[:space:]]+merge"; then
    ask "在代管平台上合併 MR 需要你本人確認。"
  fi
  # 推送：只放行一種標準寫法，其餘一律要使用者確認。
  # 要判斷一次推送會不會動到遠端的主分支、會不會改寫遠端的歷史，得知道 git 怎麼解讀參數，
  # 而寫法列舉不完。所以反過來做：只認得「git push [-u] <遠端> <已存在的本機功能分支>」，
  # 認不得的就問。
  #
  # 檢查的是整條指令，不是其中一段：先找出完整的標準寫法（見 ROUTINE_PUSH），逐一確認分支，
  # 再把它從指令裡拿掉。拿掉之後，剩下的文字裡只要還看得到推送，就要確認。
  # 夾在別處的選項、前面的環境變數、後面多出的參數，都會留在剩下的文字裡被看到。
  #
  # P：怎樣算「看得到推送」。刻意比上面的 G 寬，因為推送是唯一會把東西送到外面的動作：
  # git 前面是什麼都可以（環境變數、then、time、引號），git 與 push 之間可以有全域選項。
  # 全域選項後面可以接一個值（-C 目錄、--git-dir .git、-c "名稱=有 空格 的值"），
  # 不必知道是哪幾個選項要接值：git 的全域選項最多接一個值。
  # 代價是多問：指令裡只是提到 git push 這幾個字（例如寫在提交訊息裡）也會被當成推送；
  # git --no-pager log --grep push 這種寫法也會，因為 log 會被當成 --no-pager 的值。
  local P="(^|[^[:alnum:]_.-])git([[:space:]]+-[^[:space:]]*([[:space:]]+(\"[^\"]*\"|'[^']*'|[^-[:space:]][^[:space:]]*))?)*[[:space:]]+push([[:space:]][^;&|)]*)?"
  # 先照 shell 的規則把跳脫的換行接起來：「git \」與下一行的「push」是同一個指令。
  local rest=${CMD//"\\$NL"/} m pre lead remote name term upstream bad=""
  while [[ $rest =~ $ROUTINE_PUSH ]]; do
    m=${BASH_REMATCH[0]}; pre=${BASH_REMATCH[1]}; lead=${BASH_REMATCH[2]}
    remote=${BASH_REMATCH[7]}; name=${BASH_REMATCH[8]}; term=${BASH_REMATCH[10]}
    routine_branch "$name" || { bad=${m#"$pre"}; break; }
    # 分支後面沒寫冒號時，git 推到哪個分支由設定決定。git 的 builtin/push.c 只有兩條路會換掉目的地：
    # remote.<遠端>.push；以及 push.default 是 upstream（舊名 tracking）而且分支設了別的上游。
    # 兩者都可能讓 git push <遠端> <分支> 落在主分支。
    # git 實際上還要求 branch.<分支>.remote 有設（任何遠端都算）。這裡不看這一項，寧可多問。
    [ -z "$(git config --get-all "remote.${remote}.push")" ] \
      || ask "遠端 ${remote} 設定了 remote.${remote}.push，這次推送可能落在別的分支（包括 ${MAIN_BRANCH}），需要你本人確認。"
    case "$(git config --get push.default)" in
      upstream|tracking)
        upstream=$(git config --get-all "branch.${name}.merge")
        [ -z "$upstream" ] || [ "$upstream" = "refs/heads/${name}" ] \
          || ask "push.default 是 upstream，而且分支 ${name} 的上游是 ${upstream}，這次推送可能落在那裡，需要你本人確認。" ;;
    esac
    # 在比對到的位置原地換掉，前後的文字原封不動。不能用「換掉第一個長得一樣的字串」：
    # 同樣的字可能更早出現在另一個指令裡，換錯地方會把那個指令後面的參數藏起來。
    rest="${pre}${lead} :${term}${rest#"$m"}"
  done
  [ -n "$bad" ] || bad=$(printf '%s\n' "$rest" | grep -oE -- "$P" | head -n 1)
  [ -n "$bad" ] || exit 0
  if [ "$effective" = "$MAIN_BRANCH" ] \
     || printf '%s\n' "$bad" | grep -Eq -- "[[:space:]]${MAIN_BRANCH}([[:space:];&|)]|\$)"; then
    ask "推送 ${MAIN_BRANCH} 到遠端需要你本人確認。"
  fi
  ask "這條推送指令不是標準寫法（git push -u origin <功能分支>）。它可能動到遠端的 ${MAIN_BRANCH}，或改寫遠端的歷史，需要你本人確認。"
}

# ------------------------------------------------------------ evidence 模式

evidence() {
  enter_repo "$PWD" || die "這裡不是 git 版本庫"
  local branch dir script stage rc=0 leftover ignored tree top=$PWD
  branch=$(git symbolic-ref --short -q HEAD) || die "目前不在任何分支上"
  [ "$branch" != "$MAIN_BRANCH" ] || die "目前在 ${MAIN_BRANCH} 上。成果證據只用於功能分支。"
  dir=$(evidence_dir "$branch"); script="${dir}/${ACCEPT_SCRIPT}"
  [ -f "$script" ] || die "找不到驗收腳本：${script}。它要接受一個輸出目錄作為參數，用示範資料啟動真正的產品，把截圖或實際輸出存進去。"
  [ -z "$(dirty_outside_docs)" ] || die "程式還有未提交的變更。成果證據必須來自已提交的程式，請先提交。"

  # 驗收腳本寫進空的暫存目錄，全部成功才換進證據資料夾。
  # 這樣資料夾裡只會有這次產出的東西；腳本中途失敗時，原有的證據原封不動。
  stage=$(mktemp -d "${TMPDIR:-/tmp}/mr-evidence.XXXXXX") || die "無法建立暫存目錄"
  give_up() { rm -rf "$stage"; die "$@"; }
  say "MR 關卡：執行驗收腳本 ${script}"
  bash "$script" "$stage" || rc=$?
  [ "$rc" -eq 0 ] || give_up "驗收腳本執行失敗（結束碼 ${rc}），沒有記錄成果證據。先修好問題再重跑。"
  [ -z "$(dirty_outside_docs)" ] || give_up "驗收腳本改動了 ${MR_DOC_DIR}/ 以外的檔案。證據只能寫進它收到的輸出目錄。"
  [ -n "$(find "$stage" -type f | head -n 1)" ] || give_up "驗收腳本沒有產生任何檔案。"
  [ ! -e "${stage}/${ACCEPT_SCRIPT}" ] || give_up "驗收腳本產生了與自己同名的檔案（${ACCEPT_SCRIPT}）。"

  # 會被 .gitignore 忽略的證據檔無法提交，等於沒有證據。
  ignored=$(cd "$stage" && find . -type f | while IFS= read -r f; do
              git -C "$top" check-ignore -q -- "${dir}/${f#./}" && printf '%s/%s\n' "$dir" "${f#./}"; done)
  if [ -n "$ignored" ]; then
    say "$ignored"
    give_up "上面這些證據檔會被 .gitignore 忽略，無法提交。請換個檔名或資料夾名。"
  fi

  # 資料夾裡原有、這次卻沒有產出的檔案，不是可以重新產生的證據。不自動刪除，交給作者決定。
  # 只有頂層的驗收腳本例外；隱藏檔與子資料夾裡的檔案一視同仁。
  leftover=$(evidence_files "$dir" | while IFS= read -r f; do
               [ "$f" != "$script" ] && [ -e "$f" ] && [ ! -e "${stage}/${f#"$dir"/}" ] && printf '%s\n' "$f"; done)
  if [ -n "$leftover" ]; then
    say "$leftover"
    give_up "上面這些檔案不是這次驗收腳本產生的。請刪掉，或改由驗收腳本產生。證據資料夾裡只放可以重新產生的東西。"
  fi

  cp -R "${stage}/." "${dir}/" || give_up "無法把證據寫進 ${dir}/"
  rm -rf "$stage"
  tree=$(evidence_tree "$dir") || die "無法計算證據資料夾的內容雜湊"
  mkdir -p "$(dirname "$(evidence_stamp "$branch")")"
  { git rev-parse HEAD; printf '%s\n' "$tree"; } > "$(evidence_stamp "$branch")"
  evidence_files "$dir" | grep -vxF -- "$script" | sort
  printf 'MR 關卡：成果證據已取得，對應提交 %s。請逐一打開上面的檔案親眼檢查，再寫進 MR 說明。\n' \
    "$(git rev-parse --short HEAD)"
}

# ---------------------------------------------------------------- mark 模式

# MR 說明裡的相對連結都必須指向已提交、非空的一般檔案（不能是資料夾）。壞掉的圖片連結等於沒有證據。
check_links() {
  local doc=$1 base target
  base=$(dirname "$doc")
  while IFS= read -r target; do
    [ -n "$target" ] || continue
    { [ -f "${base}/${target}" ] && [ -s "${base}/${target}" ] \
      && git ls-files --error-unmatch -- "${base}/${target}" >/dev/null 2>&1; } \
      || die "MR 說明裡的連結指向不存在、未提交或空白的檔案：${target}"
  done <<EOF
$(doc_links < "$doc")
EOF
}

# 「成果驗收」一節必須連到證據資料夾裡的檔案，而且證據是在目前的程式上取得的。
check_outcome() {
  local branch=$1 doc=$2 dir sec target n=0 es sha tree p changed ex
  dir=$(evidence_dir "$branch")
  sec=$(section_of "$doc" "成果驗收")

  while IFS= read -r target; do
    if is_evidence_link "$(slug "$branch")" "$target"; then n=$((n + 1)); fi
  done <<EOF
$(printf '%s\n' "$sec" | doc_links)
EOF

  # 明確聲明沒有使用者看得到的變化時不需要證據。聲明要在一行的開頭，而且「無」之後就是標點、
  # 括號或行尾：在句子裡引述不算，「…：無法截圖」這種說別件事的句子也不算。聲明是否合理由審查員判斷。
  if printf '%s\n' "$sec" | grep -Eq -- "^[[:space:]]*${NO_OUTCOME}(。|，|；|：|、|（|！|[[:space:].,;:(!]|\$)"; then
    [ "$n" -eq 0 ] || die "「成果驗收」一節寫了「${NO_OUTCOME}」，卻又附了成果證據。兩者互相矛盾，請二選一。"
    return 0
  fi
  [ "$n" -gt 0 ] || die "「成果驗收」一節沒有附上成果證據。請用驗收腳本產生截圖或實際輸出，並連結進來。若真的沒有使用者看得到的變化，寫「${NO_OUTCOME}」並說明理由。"

  es=$(evidence_stamp "$branch")
  [ -f "$es" ] || die "成果證據不是透過關卡取得的。請執行 .claude/hooks/mr-gate.sh evidence，它會跑驗收腳本並記下證據對應的提交。"
  { IFS= read -r sha; IFS= read -r tree; } < "$es"
  [ "$(git rev-parse -q --verify "HEAD:${dir}" 2>/dev/null)" = "$tree" ] \
    || die "證據資料夾的內容與關卡取得證據時不同：證據檔或驗收腳本被改過、增減過，或還沒提交。請重新執行 .claude/hooks/mr-gate.sh evidence。"
  ex=(":(exclude)${MR_DOC_DIR}")
  set -f
  for p in $NEUTRAL_PATHS; do ex+=(":(exclude,glob)${p}"); done
  set +f
  changed=$(git diff --name-only "$sha" HEAD -- . "${ex[@]}" 2>/dev/null) \
    || die "找不到取得成果證據時的提交。請重新執行 .claude/hooks/mr-gate.sh evidence。"
  if [ -n "$changed" ]; then
    say "$changed"
    die "取得成果證據之後，上面這些檔案又改過，證據可能已經過時。請重新執行 .claude/hooks/mr-gate.sh evidence 並重新檢查證據。"
  fi
}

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
  for h in 成果驗收 正確性驗證 這些檢查抓不到什麼 需要你親自看或驗證的 自審結果 風險與還原; do
    has_section "$doc" "$h" || die "MR 說明缺少章節：${h}"
  done
  grep -Eq '風險等級：[[:space:]]*(低|中|高)' "$doc" || die "MR 說明沒有寫明風險等級（低／中／高）"
  section_of "$doc" "自審結果" | grep -Eq '共[[:space:]]*[0-9]+[[:space:]]*個發現|沒有發現' \
    || die "MR 說明的「自審結果」一節沒有寫結果。請寫「共 N 個發現：…」或「沒有發現」。"
  check_links "$doc"
  check_outcome "$branch" "$doc"

  # 基線檢查找不到或不能執行時要拒絕，不能當成「沒有基線檢查」而略過。
  if [ -n "$BASELINE_CMD" ]; then
    [ -f "$BASELINE_CMD" ] || die "找不到基線檢查 ${BASELINE_CMD}，不能蓋章。這個專案如果真的沒有基線檢查，請在 .claude/mr.conf 寫 BASELINE_CMD=\"\"。"
    [ -x "$BASELINE_CMD" ] || die "基線檢查 ${BASELINE_CMD} 沒有執行權限，不能蓋章。請執行 chmod +x ${BASELINE_CMD} 並提交。"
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
  if [ -f "$(evidence_stamp "$branch")" ]; then
    printf '成果證據：取得於提交 %s\n' "$(head -n 1 "$(evidence_stamp "$branch")" | cut -c1-7)"
  else
    printf '成果證據：尚未取得\n'
  fi
}

case "${1:-}" in
  hook)     hook ;;
  evidence) evidence ;;
  mark)     mark ;;
  status)   status ;;
  *)        say "用法：mr-gate.sh hook|evidence|mark|status"; exit 64 ;;
esac
