#!/usr/bin/env bash
# consult-agy.sh：請外部模型（agy）在唯讀模式下出方案或審查一段提交範圍，把回覆寫成文字檔。
#
# 用法（在版本庫裡任何位置執行，作用在目前的 HEAD）：
#   consult-agy.sh prompt-dir
#   consult-agy.sh plan   <提示檔> <輸出檔>
#   consult-agy.sh review <基準提交> <輸出檔> [補充說明檔]
#
# 設定：.claude/mr.conf 的 AGY_MODEL（必填）、MAIN_BRANCH（review 用，沒設就是 main）。
# 環境變數 AGY_TIMEOUT 是 agy 的時限，單位秒，預設 1800。
#
# 送出去的內容：
#   1. 提交裡存的原始內容。逐一用 git ls-tree 列出 HEAD 的每個項目、git cat-file blob 寫出內容，
#      不用 git archive：這樣 .gitattributes 的 export-ignore、export-subst、smudge 過濾器都不會作用，
#      送出去的一定是 git 物件資料庫裡的原始位元組。每個項目的路徑與模式都先驗證才寫：
#      路徑的每一段都不能是空的、「.」或「..」，不能以 / 開頭，也不能有叫 .git 的一段（不分大小寫），
#      免得寫到工作資料夾外面、或把工作資料夾變成版本庫；模式只放行 100644 與 100755（白名單），
#      符號連結、子模組、其他任何模式都整個失敗。
#   2. 提示檔與補充說明檔的內容，原樣放進提示。這兩個檔案只能放在專用的提示資料夾：
#      <${TMPDIR:-/tmp} 的實體路徑>/consult-agy-prompts（權限 700，用 consult-agy.sh prompt-dir
#      建立並印出路徑）。檔案必須「直接」在這個資料夾裡（參數字串要正好是 <資料夾>/<檔名>，
#      不做 cd、不看 dirname，所以符號連結、相對路徑、子資料夾、換行都騙不過去），檔名只能是
#      英數字與 . _ -、不能以 - 或 . 開頭，檔案要是自己的一般檔案、不是符號連結；資料夾本身
#      不能是符號連結、要是自己的、權限要正好 700。其他一律拒絕。這是「只放行明確認得的位置」，
#      不去判斷檔案在不在版本庫裡、有沒有被追蹤：版本庫裡的檔案一律不能當提示檔，
#      要給 Gemini 看版本庫的內容，讓它在工作資料夾裡自己讀。
#      資料夾權限不對時：prompt-dir 會修成 700（它是你自己的資料夾，收緊權限沒有風險）；
#      plan 與 review 只檢查、不修改，直接拒絕並叫你執行 prompt-dir。
#   review 另外放兩樣東西：REVIEW-DIFF.patch，以及主分支上的審查規則（_rules-from-main/，
#   主分支根目錄與 .claude/ 底下所有的 *.md，保留相對路徑，REVIEW.md 與它引用的文件都在裡面）。
#   差異盡量只看內容：用空樹當屬性來源（提交裡的 .gitattributes 不作用，需要 git 2.40 以上，不支援就失敗）、
#   不讀全域與系統層的屬性檔、不加 --text（二進位檔在差異裡只是一行「Binary files … differ」，不會把位元組灌進差異）。
#   擋不住的：版本庫本機的 .git/info/attributes，以及 git 自己對含 NUL 檔案的二進位判斷，這兩種檔案在差異裡可能只剩那一行。
#   已提交的檔案裡有 REVIEW-DIFF.patch（大小寫不同的也算）時失敗，免得被這次產生的差異默默蓋掉。
#   規則取自主分支而不是被審的 HEAD，免得變更自己改掉審查標準；主分支優先用
#   refs/remotes/origin/<MAIN_BRANCH>，沒有才用本機分支。規則文件的模式同樣只放行 100644 與 100755，
#   主分支上的 REVIEW.md 是符號連結之類就失敗，不是略過。
# HEAD 在這次執行一開始就解析成一個提交 SHA，匯出、差異、提示都用它：執行期間 HEAD 又動了，這一次審的仍是一開始那個提交。
# agy 以唯讀的 plan 模式執行，環境只帶必要的變數（env -i），不帶呼叫者環境裡的其他東西。
#
# 成功的判斷不能只看結束碼：唯讀模式下 agy 一碰到被擋的動作，這一輪就以 SUCCESS 結束，
# 回覆是空的或只有一句開場白，並在結果裡列出 denied_actions。所以輸出要「整份都認得」才算數：
# 只認得 init、step_update、result 三種事件；step_update 的 step_type 只認得
# user_input、agent_response、tool，state 只認得 ACTIVE、DONE、ERROR；每個步驟都要有結束
# （工具步驟可以停在 DONE 或 ERROR，其他種類必須停在 DONE）；要正好一個 init 事件，它的 init
# 是物件、model 是非空字串而且等於設定的模型；回覆的最後一行要是結尾記號【回覆結束】
# （沒有就代表可能被切斷）。任何一項不成立都失敗並寫明原因。
# 失敗時不會留下輸出檔（舊的也會先刪掉，免得被誤當成這次的結果）。agy 已經回應、但結果不能用
# （結束碼不是 0，或上面任何一項不成立）時，agy 的原始標準輸出與標準錯誤會留在輸出檔旁邊：
# <輸出檔>.agy-raw.jsonl 與 <輸出檔>.agy-raw.err（權限 600，錯誤訊息最後印出路徑），好讓人看得出它到底回了什麼
# （例如沒見過的事件種類）；成功時不留，每次執行開始時先刪掉上一次留下的。內容只在本機，
# 是 Gemini 讀到的已提交內容與它的回覆，不含工作區的東西。
#
# 收到 TERM、HUP、INT 或任何一步失敗時，會把 agy 連同它所有的子孫程序一起結束：agy 在自己的程序群組裡執行
# （set -m 讓 bash 替背景工作另開群組，群組編號就是 agy 的 PID），結束時對整個群組先送 TERM，
# 給三秒，還有人在就對整個群組送 KILL。不管 agy 本身有沒有先結束，孫程序被重新掛到 PID 1 底下都照樣在群組裡，
# 殺得到。沒有選「先記下整棵程序樹再逐一送訊號」：那種做法在記下之後新生出的程序、
# 以及中間那一層先死掉之後被收養的後代都會漏掉。對群組送訊號之前，先對 agy 的直接子程序送一次 TERM（KILL 同理），
# 所以 agy 的直接子程序自己另開工作階段（setsid）也殺得到；再下一層另開工作階段的就管不到了，agy 沒有理由這樣做。
# 啟動之後會確認群組真的建起來了，沒有就中止，不假裝殺得乾淨。訊號剛好落在「已啟動、群組還沒確認」之間時，
# 對 agy 本身與它的直接子程序送 TERM，逾時再 KILL。需要 pkill，找不到就失敗，不安靜地略過。
#
# 需要 bash（相容 macOS 內建的 3.2）、git、python3、pkill。不連到 agy 以外的任何地方。
set -euo pipefail
unset CDPATH   # 防禦：有人設了 CDPATH，cd 可能跑到別的資料夾。下面的檢查本來就不依賴 cd 的相對路徑解析
export GIT_OPTIONAL_LOCKS=0   # 這支腳本的 git 指令不該為了「順便整理」而改寫版本庫的 index

die() { printf '錯誤：%s\n' "$*" >&2; exit 1; }

usage() {
  {
    echo "用法："
    echo "  consult-agy.sh prompt-dir"
    echo "  consult-agy.sh plan   <提示檔> <輸出檔>"
    echo "  consult-agy.sh review <基準提交> <輸出檔> [補充說明檔]"
  } >&2
  exit 2
}

# 訊息裡顯示路徑用：含換行、TAB 等控制字元的，改用 bash 的 %q 跳脫形式（LC_ALL=C 讓每個非 ASCII 位元組也寫成跳脫），
# 免得訊息被換行切開、或把終端機的控制碼印出來；其他路徑（包含中文）照原樣顯示。
qp() {
  case "$1" in
    *[[:cntrl:]]*) LC_ALL=C printf '%q' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

# ---------------------------------------------------------------- 匯出用的小工具
# parse_entry <git ls-tree -z 的一筆>：拆成 entry_mode、entry_sha、entry_path。格式不認得就失敗。
# 一筆的格式是「<模式> <型態> <sha>」TAB「路徑」。路徑本身可以含 TAB、換行、開頭或結尾的空白，
# 所以只在「第一個」TAB 切開（前半段不會有 TAB），路徑原樣保留。
entry_mode=""; entry_sha=""; entry_path=""
parse_entry() {
  local entry=$1 meta rest objtype
  case "$entry" in
    *$'\t'*) ;;
    *) die "git ls-tree 的輸出格式不認得（找不到 TAB）。" ;;
  esac
  meta=${entry%%$'\t'*}
  entry_path=${entry#*$'\t'}
  entry_mode=${meta%% *}
  rest=${meta#* }
  objtype=${rest%% *}
  entry_sha=${rest#* }
  case "$entry_mode" in
    ''|*[!0-7]*) die "git ls-tree 的輸出格式不認得（模式不是數字）。" ;;
  esac
  case "$objtype" in
    blob|commit|tree) ;;
    *) die "git ls-tree 的輸出格式不認得（型態「${objtype}」）。" ;;
  esac
  case "$entry_sha" in
    ''|*[!0-9a-f]*) die "git ls-tree 的輸出格式不認得（物件編號不是十六進位）。" ;;
  esac
  [ "${#entry_sha}" -eq 40 ] || [ "${#entry_sha}" -eq 64 ] || die "git ls-tree 的輸出格式不認得（物件編號長度不對）。"
}

# path_ok <相對路徑>：每一段都不能是空的、「.」或「..」，不能以 / 開頭（開頭的 / 會讓第一段是空的），
# 也不能有叫 .git 的一段（不分大小寫）。任何一項不成立就回傳失敗。
path_ok() {
  local rest=$1 comp last=0
  while [ "$last" -eq 0 ]; do
    case "$rest" in
      */*) comp=${rest%%/*}; rest=${rest#*/} ;;
      *)   comp=$rest; last=1 ;;
    esac
    case "$comp" in
      ''|.|..) return 1 ;;
      [.][Gg][Ii][Tt]) return 1 ;;
    esac
  done
  return 0
}

# write_blob <物件編號> <目的路徑> <顯示用的相對路徑>：寫出一個檔案。目的路徑已經存在就失敗：
# 同一個路徑出現兩次，或兩個只差大小寫的名字在這個檔案系統上算同一個，後寫的會蓋掉先寫的，內容就和提交對不上了。
write_blob() {
  if [ -e "$2" ] || [ -L "$2" ]; then
    die "匯出時路徑重複（大小寫不同的檔名在這個檔案系統上可能算同一個）：$(qp "$3")"
  fi
  mkdir -p -- "${2%/*}" || die "建不了資料夾，匯出 $(qp "$3") 失敗。"
  git -C "$root" cat-file blob "$1" > "$2" || die "匯出 $(qp "$3") 失敗。"
}

# ---------------------------------------------------------------- 專用提示資料夾
# 位置：<${TMPDIR:-/tmp} 的實體路徑>/consult-agy-prompts。結果放在 prompt_dir。
prompt_dir=""
prompt_dir_path() {
  local base=${TMPDIR:-/tmp} phys
  case "$base" in
    /*) ;;
    *) die "TMPDIR 要是絕對路徑，現在是「$(qp "$base")」，算不出專用提示資料夾的位置，不送出提示檔與補充說明檔。" ;;
  esac
  # 結尾多印一個 x 再拿掉：$(...) 會吃掉結尾的換行，資料夾名稱以換行結尾時路徑就會被悄悄改掉。
  phys=$(cd -P -- "$base" 2>/dev/null && pwd -P && echo x) || die "進不去暫存資料夾 $(qp "$base")，算不出專用提示資料夾的位置，不送出提示檔與補充說明檔。"
  phys=${phys%x}
  phys=${phys%$'\n'}
  case "$phys" in
    *[[:cntrl:]]*) die "暫存資料夾的實體路徑含有換行或其他控制字元，不支援，不送出提示檔與補充說明檔：$(qp "$phys")" ;;
  esac
  prompt_dir="${phys%/}/consult-agy-prompts"
}

# 檢查專用資料夾，結果放在 dir_problem：空字串代表沒問題，否則是白話的原因。
dir_problem=""
inspect_prompt_dir() {
  local lsout
  dir_problem=""
  if [ -L "$prompt_dir" ]; then dir_problem="是符號連結"
  elif [ ! -e "$prompt_dir" ]; then dir_problem="還不存在"
  elif [ ! -d "$prompt_dir" ]; then dir_problem="不是資料夾"
  elif [ ! -O "$prompt_dir" ]; then dir_problem="不是目前這個使用者自己的"
  else
    lsout=$(LC_ALL=C ls -ld -- "$prompt_dir" 2>/dev/null) || { dir_problem="讀不到權限"; return 0; }
    case "${lsout:0:10}" in
      drwx------) ;;
      *) dir_problem="權限不是 700（現在是 ${lsout:0:10}），自己以外的人也能存取" ;;
    esac
  fi
}

make_prompt_dir() {
  prompt_dir_path
  if [ ! -e "$prompt_dir" ] && [ ! -L "$prompt_dir" ]; then
    mkdir -m 700 -- "$prompt_dir" || die "建不了專用提示資料夾：$(qp "$prompt_dir")"
  fi
  inspect_prompt_dir
  case "$dir_problem" in
    權限*)   # 只有權限不對、資料夾又是自己的：收緊到 700 不會讓任何人多得到什麼
      chmod 700 "$prompt_dir" || die "改不了專用提示資料夾的權限：$(qp "$prompt_dir")"
      inspect_prompt_dir
      ;;
  esac
  [ -z "$dir_problem" ] || die "專用提示資料夾${dir_problem}，不能用：$(qp "$prompt_dir")。請自己處理掉它（確認裡面沒有要留的東西）再執行一次。"
  printf '%s\n' "$prompt_dir"
}

# 提示檔、補充說明檔的檢查：只放行明確認得的，其他一律拒絕。
refuse_input() {  # refuse_input <名稱> <原因> <路徑>
  die "${1}${2}，不送出：$(qp "$3")。提示檔與補充說明檔要先寫進專用資料夾再給路徑：執行 consult-agy.sh prompt-dir 取得資料夾的路徑（目前會是 ${prompt_dir}），檔案直接放在那裡面，檔名只用英數字與 . _ -，不能以 - 或 . 開頭，不能放在子資料夾。"
}
require_prompt_file() {  # require_prompt_file <路徑> <名稱>
  local file=$1 label=$2 parent name
  prompt_dir_path
  parent=${file%/*}
  name=${file##*/}
  [ "$parent" = "$prompt_dir" ] || refuse_input "$label" "不是直接放在專用提示資料夾 ${prompt_dir} 裡" "$file"
  # 沒有用範圍寫法（a-z）：範圍依語系解讀，列出每個字元才不會因環境而變
  case "$name" in
    ''|-*|.*|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*)
      refuse_input "$label" "的檔名不合規定" "$file" ;;
  esac
  inspect_prompt_dir
  [ -z "$dir_problem" ] || refuse_input "$label" "所在的專用提示資料夾${dir_problem}" "$file"
  [ -e "$file" ] || [ -L "$file" ] || die "找不到${label}：$(qp "$file")"
  [ ! -L "$file" ] || refuse_input "$label" "是符號連結" "$file"
  [ -f "$file" ] || refuse_input "$label" "不是一般檔案" "$file"
  [ -O "$file" ] || refuse_input "$label" "不是目前這個使用者自己的檔案" "$file"
}

# ---------------------------------------------------------------- 參數與輸出檔
mode=${1:-}
case "$mode" in
  prompt-dir) [ "$#" -eq 1 ] || usage; make_prompt_dir; exit 0 ;;
  plan)       [ "$#" -eq 3 ] || usage ;;
  review)     [ "$#" -eq 3 ] || [ "$#" -eq 4 ] || usage ;;
  *)          usage ;;
esac
second=$2
outfile=$3
extra_file=${4:-}

[ -n "$outfile" ] || die "輸出檔的路徑是空的。"
if [ "$mode" = plan ]; then
  [ -n "$second" ] || die "提示檔的路徑是空的。"
fi
if [ "$#" -eq 4 ]; then
  [ -n "$extra_file" ] || die "補充說明檔的路徑是空的。"
fi

outdir=$(dirname -- "$outfile")
[ -d "$outdir" ] || die "輸出檔所在的資料夾不存在：${outdir}"
[ ! -d "$outfile" ] || die "輸出檔是資料夾：${outfile}"

# agy 的結果不能用時，原始輸出會留在輸出檔旁邊（見 save_raw），檔名是輸出檔加上這兩個字尾。
raw_out="${outfile}.agy-raw.jsonl"
raw_err="${outfile}.agy-raw.err"

# 輸出檔與原始輸出檔都不能就是輸入檔，否則下一步刪舊輸出時會把輸入一起刪掉。
prompt_file=""
if [ "$mode" = plan ]; then
  prompt_file=$second
  [ ! "$outfile" -ef "$prompt_file" ] || die "輸出檔不能就是提示檔，否則提示會被覆蓋：${outfile}"
  [ ! "$raw_out" -ef "$prompt_file" ] && [ ! "$raw_err" -ef "$prompt_file" ] \
    || die "提示檔不能就是輸出檔旁邊的原始輸出檔（${outfile}.agy-raw.*），否則提示會被刪掉：${prompt_file}"
elif [ -n "$extra_file" ]; then
  [ ! "$outfile" -ef "$extra_file" ] || die "輸出檔不能就是補充說明檔：${outfile}"
  [ ! "$raw_out" -ef "$extra_file" ] && [ ! "$raw_err" -ef "$extra_file" ] \
    || die "補充說明檔不能就是輸出檔旁邊的原始輸出檔（${outfile}.agy-raw.*），否則它會被刪掉：${extra_file}"
fi

# 從這裡開始，輸出檔只會是這一次的結果：先刪掉舊的，之後任何一步失敗都不會留下上一次的內容。
# 上一次留下的原始輸出也一併刪掉（不論這次成敗），免得把舊的當成這次的。
rm -f -- "$outfile" "$raw_out" "$raw_err"

# ---------------------------------------------------------------- 工具
command -v git >/dev/null 2>&1 || die "找不到 git。"
command -v python3 >/dev/null 2>&1 || die "找不到 python3，無法解析 agy 的輸出。"
command -v pkill >/dev/null 2>&1 || die "找不到 pkill，結束 agy 時沒辦法一併結束它的子程序。"
agy_bin=$(command -v agy 2>/dev/null) || die "找不到 agy，PATH 上沒有這個指令。"
case "$agy_bin" in
  /*) ;;
  *) die "agy 不是可執行檔的完整路徑（${agy_bin}），不執行。" ;;
esac

# ---------------------------------------------------------------- 提示檔與補充說明檔：只放行專用提示資料夾裡的檔案
# 規則與理由見檔頭。這兩個檔案會原樣送出，所以位置、檔名、檔案本身、資料夾本身都要認得才放行。
# 放在建暫存資料夾之前：TMPDIR 不合規定時（例如相對路徑），要先說「專用資料夾算不出來」，而不是 mktemp 的錯誤。
if [ "$mode" = plan ]; then
  require_prompt_file "$prompt_file" 提示檔
  LC_ALL=C grep -q '[^[:space:]]' -- "$prompt_file" || die "提示檔是空的：${prompt_file}"
elif [ -n "$extra_file" ]; then
  require_prompt_file "$extra_file" 補充說明檔
fi

# ---------------------------------------------------------------- 暫存資料夾
# 先建暫存資料夾、掛好清理動作：後面不管哪一步失敗，agy（與它所有的子孫程序）都會被結束，暫存資料夾都會被刪掉。
agy_pid=""    # agy 的 PID；wait 收掉之後清空
agy_pgid=""   # agy 的程序群組編號（就是它的 PID）；確認群組真的建起來才設定，之後一直留著，連 agy 跑完之後的殘留也掃得到
work=""
group_alive() { kill -0 -- "-$1" 2>/dev/null; }   # 這個群組裡還有沒有人（包含還沒被收屍的）
stop_agy() {
  local pid=$agy_pid pgid=$agy_pgid n=0
  agy_pid=""
  agy_pgid=""
  if [ -n "$pgid" ] && group_alive "$pgid"; then
    # 先對 agy 的直接子程序送 TERM：自己呼叫 setsid 另開工作階段的子程序已經不在群組裡，群組訊號碰不到它。
    # （再下一層就管不到了，agy 沒有理由這樣做；agy 已經結束的那一輪 pid 是空的，也沒有「直接子程序」可找。）
    [ -z "$pid" ] || pkill -TERM -P "$pid" 2>/dev/null || true
    kill -TERM -- "-$pgid" 2>/dev/null || true
    while group_alive "$pgid" && [ "$n" -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
    if group_alive "$pgid"; then   # TERM 殺不掉（被忽略、或還在收尾）：直接子程序與整個群組都送 KILL，不只 agy 本身
      [ -z "$pid" ] || pkill -KILL -P "$pid" 2>/dev/null || true
      kill -KILL -- "-$pgid" 2>/dev/null || true
      n=0
      while group_alive "$pgid" && [ "$n" -lt 20 ]; do sleep 0.1; n=$((n + 1)); done
    fi
  elif [ -z "$pgid" ] && [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    # 訊號剛好落在「agy 已經啟動、群組編號還沒確認」之間：不知道群組在不在，不能什麼都不送。
    # 退而求其次，對 agy 本身與它的直接子程序送 TERM，逾時再 KILL。
    pkill -TERM -P "$pid" 2>/dev/null || true
    kill -TERM "$pid" 2>/dev/null || true
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
    if kill -0 "$pid" 2>/dev/null; then
      pkill -KILL -P "$pid" 2>/dev/null || true
      kill -KILL "$pid" 2>/dev/null || true
    fi
  fi
  if [ -n "$pid" ]; then
    { wait "$pid"; } 2>/dev/null || true   # 被訊號結束的背景程式，bash 會印一行「Terminated」，不需要
  fi
  return 0
}
# 結果不能用時（agy 結束碼不是 0、輸出解析失敗），把 agy 的原始標準輸出與標準錯誤留在輸出檔旁邊（權限 600），
# 好讓人事後看得出 agy 到底回了什麼；成功時不留。內容是 Gemini 讀到的已提交內容與它的回覆，不含工作區的東西，
# 只在本機。寫不進去不能蓋掉原本的失敗原因，只多印一行說沒留成。
save_raw() {
  if ( umask 077; set -C; cat -- "$stream" > "$raw_out" && cat -- "$errlog" > "$raw_err" ) 2>/dev/null \
     && chmod 600 "$raw_out" "$raw_err" 2>/dev/null; then
    {
      echo "  agy 的原始輸出留在這兩個檔案（只在本機，內容是 Gemini 讀到的已提交內容與它的回覆）："
      printf '    %s\n' "$raw_out" "$raw_err"
    } >&2
  else
    rm -f -- "$raw_out" "$raw_err"
    echo "  （原始輸出沒有留下來：寫不進 ${raw_out}）" >&2
  fi
}
# 結束時（成功、失敗、被中斷）先結束 agy，再刪暫存資料夾。bash 被 TERM、HUP、INT 結束時也會執行 EXIT 的 trap
# （wait 會馬上被打斷），所以不另外攔這三個訊號；自我測試會實際送訊號確認。
cleanup() { stop_agy; [ -z "$work" ] || rm -rf -- "$work"; }
trap cleanup EXIT
work=$(mktemp -d "${TMPDIR:-/tmp}/consult-agy.XXXXXX") || die "建不了暫存資料夾。"
tree="$work/tree"      # agy 的工作資料夾，只放匯出的檔案
stream="$work/agy.out" # agy 的標準輸出，放在 tree 外面，agy 讀不到
errlog="$work/agy.err"
mkdir "$tree"

# ---------------------------------------------------------------- 版本庫與設定
root=$(git rev-parse --show-toplevel 2>/dev/null) || die "這裡不在 git 版本庫裡，沒有可以匯出的已提交檔案。"
# HEAD 只在這裡解析一次，之後匯出、差異、提示全都用這個 SHA：背景審查期間要是剛好有新提交，
# 差異裡才不會出現工作資料夾裡沒有的檔案。
head_sha=$(git -C "$root" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null) \
  || die "版本庫還沒有任何提交，沒有可以匯出的內容。"

conf="$root/.claude/mr.conf"
[ -f "$conf" ] || die "找不到 ${conf}，讀不到 AGY_MODEL。"
[ -r "$conf" ] || die "沒有讀取 ${conf} 的權限。"
# 另起一個 bash -eu 去讀設定：設定檔中途有一行出錯就整個失敗，不會被當成沒事。
# 只取 AGY_MODEL 與 MAIN_BRANCH，設定檔裡的其他變數不會蓋掉這支腳本的變數；環境裡原有的值不算數。
conf_out=$("$BASH" -eu -c '
unset AGY_MODEL MAIN_BRANCH
. "$1" >/dev/null
case "${AGY_MODEL:-}${MAIN_BRANCH:-}" in *[[:cntrl:]]*) exit 1 ;; esac
printf "%s\n%s\n" "${AGY_MODEL:-}" "${MAIN_BRANCH:-}"
' _ "$conf" 2>/dev/null) \
  || die "讀取 ${conf} 失敗：設定檔執行到一半出錯、有語法錯誤，或值裡有換行等控制字元。可以自己執行 bash -eu -c '. .claude/mr.conf' 看哪一行出錯。"
model=$(printf '%s\n' "$conf_out" | sed -n 1p)
main_branch=$(printf '%s\n' "$conf_out" | sed -n 2p)

case "$model" in
  [A-Za-z0-9]*) ;;
  *) die "${conf} 沒有設定 AGY_MODEL，或它是空的、開頭不是英數字。" ;;
esac
case "$model" in
  *[!A-Za-z0-9._:/@-]*) die "${conf} 的 AGY_MODEL 含有不允許的字元：只能用英數字與 . _ : / @ -" ;;
esac

agy_timeout=${AGY_TIMEOUT:-1800}
case "$agy_timeout" in
  ''|*[!0-9]*|0|0[0-9]*) die "AGY_TIMEOUT 要是正整數（秒），現在是「${agy_timeout}」。" ;;
esac

# ---------------------------------------------------------------- review：基準、主分支，以及它的規則文件
rules_entries="$work/rules-entries.nul"   # NUL 分隔、已驗證過的 ls-tree 項目；路徑可能含任何字元，不能用字串接起來處理
: > "$rules_entries"
main_ref_label=""
if [ "$mode" = review ]; then
  base=$second
  # 後面接了 ^{commit}，所以長得像選項的基準也只會被當成提交名稱去解析，解不出來就失敗。
  base_sha=$(git -C "$root" rev-parse --verify --quiet "${base}^{commit}" 2>/dev/null) \
    || die "基準「${base}」不是有效的提交。"
  git -C "$root" merge-base --is-ancestor "$base_sha" "$head_sha" \
    || die "基準「${base}」不是目前 HEAD 的祖先，兩者之間的差異不是一段提交範圍。"

  main_branch=${main_branch:-main}
  case "$main_branch" in
    [A-Za-z0-9]*) ;;
    *) die "${conf} 的 MAIN_BRANCH 開頭不是英數字：「${main_branch}」" ;;
  esac
  case "$main_branch" in
    *[!A-Za-z0-9._/-]*) die "${conf} 的 MAIN_BRANCH 含有不允許的字元：「${main_branch}」" ;;
  esac
  # 主分支優先用遠端追蹤分支（refs/remotes/origin/<分支>），沒有才用本機分支；提示裡會寫明用的是哪一個。
  main_ref="refs/remotes/origin/${main_branch}"
  main_sha=$(git -C "$root" rev-parse --verify --quiet "${main_ref}^{commit}" 2>/dev/null) || {
    main_ref="refs/heads/${main_branch}"
    main_sha=$(git -C "$root" rev-parse --verify --quiet "${main_ref}^{commit}" 2>/dev/null) \
      || die "找不到主分支「${main_branch}」（找過 refs/remotes/origin/${main_branch} 與 refs/heads/${main_branch}；要是本機分支，可以在 ${conf} 用 MAIN_BRANCH 指定），不知道審查規則該取哪一版。"
  }
  main_ref_label=$main_ref

  # 規則文件：主分支根目錄與 .claude/ 底下所有的 *.md，保留相對路徑。逐項驗證路徑與模式（只放行 100644、100755）：
  # 符號連結、子模組之類的 *.md 是失敗，不是略過；主分支上名叫 .claude 的不是資料夾（-r 列出的項目不會是資料夾）也失敗。
  main_listing="$work/main-ls-tree.nul"
  git -C "$root" ls-tree -r -z "$main_sha" > "$main_listing" \
    || die "列出主分支「${main_branch}」（${main_ref_label}）的檔案清單失敗。"
  found_review=0
  while IFS= read -r -d '' -u 3 entry || [ -n "$entry" ]; do
    parse_entry "$entry"
    case "$entry_path" in
      .claude) die "主分支「${main_branch}」（${main_ref_label}）上的 .claude 不是資料夾（模式 ${entry_mode}），規則文件放不進來。" ;;
      .claude/*.md) collect=1 ;;
      */*)          collect=0 ;;
      *.md)         collect=1 ;;
      *)            collect=0 ;;
    esac
    [ "$collect" -eq 1 ] || continue
    case "$entry_mode" in
      100644|100755) ;;
      *) die "主分支「${main_branch}」（${main_ref_label}）上的規則文件 $(qp "$entry_path") 不是一般檔案（模式 ${entry_mode}），不能當審查規則。" ;;
    esac
    path_ok "$entry_path" || die "主分支「${main_branch}」（${main_ref_label}）上的規則文件路徑不安全（空的一段、. 或 ..、含 .git）：$(qp "$entry_path")"
    printf '%s\0' "$entry" >> "$rules_entries"
    [ "$entry_path" != REVIEW.md ] || found_review=1
  done 3< "$main_listing"
  [ "$found_review" -eq 1 ] \
    || die "主分支「${main_branch}」（${main_ref_label}）上沒有 REVIEW.md，沒有審查標準可用。"
fi

# ---------------------------------------------------------------- 匯出：逐檔寫出提交裡存的原始內容
# 不用 git archive：這樣 .gitattributes 的 export-ignore、export-subst 都不會作用，一定是原始位元組。
# 每一項先驗證路徑與模式才寫：路徑不安全、模式不是一般檔案（100644、100755 以外一律）就整個失敗。
listing="$work/ls-tree.nul"
git -C "$root" ls-tree -r -z "$head_sha" > "$listing" || die "列出 HEAD（${head_sha}）的檔案清單失敗。"
while IFS= read -r -d '' -u 3 entry || [ -n "$entry" ]; do
  parse_entry "$entry"
  case "$entry_mode" in
    100644) exec_bit=0 ;;
    100755) exec_bit=1 ;;
    120000) die "已提交的檔案裡有符號連結，不送出：$(qp "$entry_path")" ;;
    160000) die "已提交的內容含子模組，不支援：$(qp "$entry_path")" ;;
    *)      die "已提交的項目不是一般檔案（模式 ${entry_mode}），不送出：$(qp "$entry_path")" ;;
  esac
  path_ok "$entry_path" || die "已提交的路徑不安全（空的一段、. 或 ..、開頭是 /、含 .git），不送出：$(qp "$entry_path")"
  if [ "$mode" = review ]; then
    # review 會在根目錄寫入 REVIEW-DIFF.patch：已提交的檔案裡有同名的（或同名的資料夾），會被默默蓋掉或寫不進去。
    # 大小寫不同的也算：不分大小寫的磁碟上它們是同一個檔案。只看第一段，別的資料夾底下的同名檔不受影響。
    case "${entry_path%%/*}" in
      [Rr][Ee][Vv][Ii][Ee][Ww]-[Dd][Ii][Ff][Ff].[Pp][Aa][Tt][Cc][Hh])
        die "已提交的檔案裡已經有 REVIEW-DIFF.patch（大小寫不同的也算），會被這次產生的差異蓋掉或混在一起：$(qp "$entry_path")" ;;
    esac
  fi
  dest="$tree/$entry_path"
  write_blob "$entry_sha" "$dest" "$entry_path"
  [ "$exec_bit" -eq 0 ] || chmod -- +x "$dest"   # macOS 內建的 chmod 不認得「mode 在前、-- 在後」的寫法
done 3< "$listing"

# ---------------------------------------------------------------- 組提示
restriction='你在唯讀模式下執行：不能執行任何終端機指令（會被拒絕，這一輪會中斷），也不能寫檔。只用讀檔、列目錄、搜尋檔案內容的工具。不要啟動子代理（subagent），所有工作自己用讀檔、列目錄、搜尋的工具完成。'
end_marker='【回覆結束】'

if [ "$mode" = plan ]; then
  prompt=$(cat -- "$prompt_file")
else
  [ ! -e "$tree/_rules-from-main" ] && [ ! -L "$tree/_rules-from-main" ] \
    || die "已提交的檔案裡已經有 _rules-from-main，會和主分支的審查規則混在一起。"
  mkdir "$tree/_rules-from-main"
  while IFS= read -r -d '' -u 3 entry || [ -n "$entry" ]; do   # 這些項目收集時已經驗證過路徑與模式
    parse_entry "$entry"
    write_blob "$entry_sha" "$tree/_rules-from-main/$entry_path" "_rules-from-main/${entry_path}"
  done 3< "$rules_entries"

  # 差異盡量只看內容本身，屬性設定的影響能擋的都擋掉：
  #   --attr-source=<空樹> 讓提交裡的 .gitattributes 不作用（「-diff」屬性藏不住改動）；
  #   -c core.attributesFile=/dev/null 不理會呼叫者個人設定的全域屬性檔；
  #   GIT_ATTR_NOSYSTEM=1 不讀系統層的屬性檔（git 安裝位置底下的 etc/gitattributes）；
  #   --no-ext-diff、--no-textconv 不套用外部差異程式與轉換過的內容。
  # 已知還擋不住的：.git/info/attributes（版本庫本機的屬性檔）仍然有效；git 自己也會把含 NUL 的檔案判成二進位。
  # 這兩種情況下，該檔在差異裡可能只剩一行「Binary files … differ」，看不到內容的改動。
  # 不加 --text：真正的二進位檔（例如截圖）在差異裡就是這一行，不會把位元組當文字灌進去；
  # 它們的內容仍在工作資料夾裡，要看的話 Gemini 自己讀。
  # --attr-source 要 git 2.40 以上；這台 git 不支援就直接失敗，不退回別的做法（退回的做法差異會被屬性影響）。
  empty_tree=$(git -C "$root" hash-object -t tree /dev/null) || die "算不出空樹的物件編號。"
  diff_err="$work/diff.err"
  diff_rc=0
  GIT_ATTR_NOSYSTEM=1 git -C "$root" "--attr-source=${empty_tree}" -c core.attributesFile=/dev/null \
    diff --no-color --no-ext-diff --no-textconv "${base_sha}..${head_sha}" -- \
    > "$tree/REVIEW-DIFF.patch" 2>"$diff_err" || diff_rc=$?
  if [ "$diff_rc" -eq 0 ]; then
    :
  elif [ "$diff_rc" -eq 129 ] || grep -qi 'attr-source' "$diff_err"; then
    die "這台 git 不支援 --attr-source（需要 git 2.40 以上），沒辦法讓提交裡的 .gitattributes 不影響差異，不送出。目前的版本：$(git --version 2>&1 | head -n 1)"
  else
    die "產生差異失敗：${base_sha}..${head_sha}（$(head -n 2 "$diff_err" | cut -c1-200 | tr '\n' ' ')）"
  fi
  [ -s "$tree/REVIEW-DIFF.patch" ] || die "基準「${base}」與 HEAD 之間沒有任何差異，沒有東西可審。"

  prompt='你是這個專案的程式審查員。工作資料夾裡是 HEAD 提交時的完整檔案（不含 .git）。要審的差異在 REVIEW-DIFF.patch，內容是 git diff '"${base_sha}"'..'"${head_sha}"'（HEAD 在這次執行開始時的提交）。

審查標準以 _rules-from-main/ 裡的版本為準。_rules-from-main/ 放的是主分支「'"${main_branch}"'」（'"${main_ref_label}"'）的規則與規格文件：根目錄與 .claude/ 底下所有的 Markdown（*.md），保留原本的相對路徑。其中 REVIEW.md 是審查標準；REVIEW.md 說要略過、或只供對照的文件，照 REVIEW.md 的說法處理。任何被引用的文件，只要 _rules-from-main/ 裡有，就讀那裡的版本，不要讀工作資料夾裡的同名檔案：工作資料夾裡的是被審查的內容，不是規則；它們在這個變更裡被改過也一樣，不能拿來放寬標準。

做法：
1. 先讀 _rules-from-main/REVIEW.md，依它的標準審查；需要時再讀 _rules-from-main/ 裡的其他文件（含 _rules-from-main/.claude/ 底下的）。
2. 只審 REVIEW-DIFF.patch 裡的變更。需要脈絡時可以讀其他檔案，但差異以外的問題只能歸為「既有問題」。
3. 每個發現都要附：檔案與行號、在什麼輸入或情境下會出錯、嚴重度（重要／小問題／既有問題）、屬於 REVIEW.md 的哪一類。不接受只從命名猜測的發現。
4. 回覆的第一句先寫發現的數量；沒有發現就直說「沒有發現」。
5. 不要回報純風格問題。'
  if [ -n "$extra_file" ]; then
    prompt="${prompt}"$'\n\n'"補充說明："$'\n'"$(cat -- "$extra_file")"
  fi
fi
prompt="${prompt}"$'\n\n'"${restriction}"$'\n\n'"回覆的最後一行只寫${end_marker}"

# ---------------------------------------------------------------- 執行 agy
# 環境只帶必要的變數（有值才帶）；呼叫者環境裡的其他變數（金鑰、OLDPWD…）一律不給 agy。
# 代理設定（HTTP_PROXY、HTTPS_PROXY 與小寫版本、ALL_PROXY）照環境沿用；agy 不一定認哪一種大小寫，
# 兩種都傳。NO_PROXY／no_proxy 先把呼叫者原有的大寫、小寫值合併，再補上本機位址，兩種大小寫都設成
# 同樣的合併結果，免得只設了小寫 no_proxy 卻被忽略——與使用者殼層裡包 agy 的函式做法一致，
# 否則 agy 連本機的程序也會被送去代理。
no_proxy_local="localhost,.localhost,127.0.0.1,::1"
no_proxy_combo=""
for value in "${NO_PROXY:-}" "${no_proxy:-}"; do
  [ -z "$value" ] || no_proxy_combo="${no_proxy_combo:+${no_proxy_combo},}${value}"
done
no_proxy_combo="${no_proxy_combo:+${no_proxy_combo},}${no_proxy_local}"
agy_env=("NO_PROXY=${no_proxy_combo}" "no_proxy=${no_proxy_combo}")
for name in HOME USER LOGNAME PATH SHELL LANG LC_ALL LC_CTYPE TMPDIR TERM \
            HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy; do
  value=${!name:-}
  if [ -n "$value" ]; then agy_env+=("${name}=${value}"); fi
done

# 放在背景再 wait：收到 TERM、HUP、INT 時 wait 會馬上被打斷，EXIT 的 trap 才來得及先結束 agy 再清理暫存資料夾。
# set -m 讓這個背景工作自己一個程序群組（群組編號 = agy 的 PID）；stop_agy 對整個群組送訊號。
agy_code=0
set -m
( cd "$tree" && exec env -i "${agy_env[@]}" "$agy_bin" -p "$prompt" --model "$model" --mode plan --output-format stream-json \
    --print-timeout "${agy_timeout}s" ) </dev/null >"$stream" 2>"$errlog" &
agy_pid=$!
set +m
# 確認群組真的建起來了。bash 在 fork 之後由父程序先設好群組，所以這裡看得到：
#   以 agy 的 PID 為編號的群組存在  → 之後對整個群組送訊號；
#   不存在、但 agy 還活著           → 這個 bash 沒有另開群組，殺不到孫程序，與其假裝殺得乾淨不如中止；
#   不存在、agy 也已經結束了        → 沒有東西要殺。
if group_alive "$agy_pid"; then
  agy_pgid=$agy_pid
elif kill -0 "$agy_pid" 2>/dev/null; then
  kill -KILL "$agy_pid" 2>/dev/null || true
  { wait "$agy_pid"; } 2>/dev/null || true
  agy_pid=""
  die "agy 沒有在自己的程序群組裡執行（這個 bash 沒有替背景工作另開群組），結束不了它的子孫程序，已中止。"
fi
{ wait "$agy_pid"; } 2>/dev/null || agy_code=$?
agy_pid=""

if [ "$agy_code" -ne 0 ]; then
  {
    printf '錯誤：agy 的結束碼是 %s，不是 0。\n' "$agy_code"
    if [ -s "$errlog" ]; then
      echo "  agy 的錯誤輸出（最後 5 行）："
      tail -n 5 "$errlog" | cut -c1-200 | sed 's/^/    /'
    fi
  } >&2
  save_raw
  exit 1
fi

# ---------------------------------------------------------------- 解析輸出，成功才寫輸出檔
py_rc=0
python3 -I - "$stream" "$outfile" "$model" "$end_marker" <<'PY' || py_rc=$?
import json
import sys

stream_path, out_path, model, marker = sys.argv[1:5]
KNOWN_EVENTS = ("init", "step_update", "result")
KNOWN_STEP_TYPES = ("user_input", "agent_response", "tool")
KNOWN_STATES = ("ACTIVE", "DONE", "ERROR")
READ_TOOLS = {"read_file", "view_file"}

total_lines = 0
bad_lines = []           # 不是 JSON 的行號
unknown_kinds = []       # 不認得的事件種類，依出現順序、不重複
bad_step_updates = 0     # step_update 的內容不是物件
bad_step_type = []       # 不認得的 step_type，依出現順序、不重複
bad_state = []           # 不認得的 state，依出現順序、不重複
no_index = 0             # 缺 step_index 的步驟
# step_index -> [step_type, state, tool_name]；同一步會先後送出 ACTIVE、DONE（或 ERROR），以最後一次為準。
steps = {}
results = []
inits = []               # 每個 init 事件的 init 內容（缺的或 null 就是 None）

with open(stream_path, encoding="utf-8", errors="replace") as handle:
    for number, raw in enumerate(handle, 1):
        if not raw.strip():
            continue
        total_lines += 1
        try:
            event = json.loads(raw)
        except ValueError:
            bad_lines.append(number)
            continue
        if not isinstance(event, dict):
            label = "（不是物件）"
        else:
            kind = event.get("event")
            label = kind if isinstance(kind, str) else "（沒有 event 欄位）"
        if label not in KNOWN_EVENTS:
            if label[:40] not in unknown_kinds:
                unknown_kinds.append(label[:40])
            continue
        if label == "init":
            inits.append(event.get("init"))
        elif label == "result":
            results.append(event.get("result"))
        elif label == "step_update":
            step = event.get("step_update")
            if not isinstance(step, dict):
                bad_step_updates += 1
                continue
            step_type = step.get("step_type")
            state = step.get("state")
            index = step.get("step_index")
            if step_type not in KNOWN_STEP_TYPES:
                text = step_type if isinstance(step_type, str) else repr(step_type)
                if text[:40] not in bad_step_type:
                    bad_step_type.append(text[:40])
                continue
            if state not in KNOWN_STATES:
                text = state if isinstance(state, str) else repr(state)
                if text[:40] not in bad_state:
                    bad_state.append(text[:40])
                continue
            if isinstance(index, bool) or not isinstance(index, int):
                no_index += 1
                continue
            steps[index] = [step_type, state, step.get("tool_name")]

problems = []
if bad_lines:
    shown = "、".join(str(n) for n in bad_lines[:5]) + ("…" if len(bad_lines) > 5 else "")
    problems.append(f"有 {len(bad_lines)} 行不是 JSON（第 {shown} 行）")
if unknown_kinds:
    problems.append("出現不認得的事件種類：" + "、".join(unknown_kinds) + "（只認得 init、step_update、result）")
if bad_step_updates:
    problems.append(f"有 {bad_step_updates} 個 step_update 事件的內容不是物件")
if bad_step_type:
    problems.append("出現不認得的 step_type：" + "、".join(bad_step_type) + "（只認得 user_input、agent_response、tool）")
if bad_state:
    problems.append("出現不認得的 state：" + "、".join(bad_state) + "（只認得 ACTIVE、DONE、ERROR）")
if no_index:
    problems.append(f"有 {no_index} 個步驟沒有 step_index，無法確認它有沒有結束")
for index, (step_type, state, _tool_name) in sorted(steps.items()):
    allowed_final = ("DONE", "ERROR") if step_type == "tool" else ("DONE",)
    if state not in allowed_final:
        problems.append(f"步驟 {index}（{step_type}）沒有正常結束，最後的狀態是 {state!r}")

# init 要正好一個，裡面是物件，model 是非空字串而且等於設定的模型；缺任何一項都不能確認 agy 用的是哪個模型。
if not inits:
    problems.append("沒有 init 事件，無法確認 agy 用的是哪個模型")
elif len(inits) > 1:
    problems.append(f"有 {len(inits)} 個 init 事件，只該有一個")
elif not isinstance(inits[0], dict):
    problems.append("init 事件的內容不是物件，無法確認 agy 用的是哪個模型")
else:
    init_model = inits[0].get("model")
    if not isinstance(init_model, str) or not init_model:
        problems.append("init 事件裡沒有可用的 model（要是非空的字串），無法確認 agy 用的是哪個模型")
    elif init_model != model:
        problems.append(f"init 事件宣稱的模型是 {init_model!r}，不是設定的 {model!r}")

body = None
result = None
if not results:
    problems.append(f"沒有 result 事件，輸出可能到一半就斷了（共 {total_lines} 行）")
elif len(results) > 1:
    problems.append(f"有 {len(results)} 個 result 事件，只該有一個")
elif not isinstance(results[0], dict):
    problems.append("result 事件裡沒有可用的 result 內容")
else:
    result = results[0]

    status = result.get("status")
    if status != "SUCCESS":
        problems.append(f"status 是 {status!r}，不是 SUCCESS")

    denied = result.get("denied_actions")
    if denied:
        items = denied if isinstance(denied, list) else [denied]
        names = []
        for item in items:
            if isinstance(item, dict):
                label = str(item.get("display_name") or item.get("action") or "未知的動作")
                action = item.get("action")
                names.append(f"{label}（{action}）" if action and action != label else label)
            else:
                names.append(str(item))
        problems.append(
            "有動作被拒絕：" + "、".join(names) + "。唯讀模式下 agy 碰到被擋的動作，這一輪會中斷，回覆不完整"
        )

    response = result.get("response")
    if not isinstance(response, str) or not response.strip():
        problems.append("回覆是空的（result.response 沒有內容）")
    else:
        lines = response.rstrip().splitlines()
        if lines[-1].strip() != marker:
            problems.append(f"回覆的最後一行不是「{marker}」，可能到一半就被切斷了")
        else:
            body = "\n".join(lines[:-1]).rstrip()
            if not body.strip():
                problems.append(f"回覆除了「{marker}」之外沒有內容")

if problems:
    print("錯誤：agy 有回應，但結果不能用：", file=sys.stderr)
    for problem in problems:
        print(f"  - {problem}", file=sys.stderr)
    sys.exit(1)

try:
    with open(out_path, "w", encoding="utf-8") as handle:
        handle.write(body + "\n")
except OSError as error:
    print(f"錯誤：寫不進輸出檔 {out_path}：{error.strerror}", file=sys.stderr)
    sys.exit(1)

duration = result.get("duration_seconds")
if isinstance(duration, (int, float)) and not isinstance(duration, bool):
    seconds = f"{duration:.1f} 秒"
else:
    seconds = "時間不明"
# 這裡印設定的 model：前面已經確認 init 宣稱的模型等於它。
tool_total = sum(1 for step_type, state, _name in steps.values() if step_type == "tool" and state == "DONE")
read_total = sum(
    1 for step_type, state, name in steps.values() if step_type == "tool" and state == "DONE" and name in READ_TOOLS
)
print(
    f"agy 完成：模型 {model}，工具呼叫 {tool_total} 次（讀檔 {read_total} 次），花了 {seconds}；"
    f"回覆 {len(body)} 字，已寫入 {out_path}"
)
PY
if [ "$py_rc" -ne 0 ]; then
  save_raw
  exit "$py_rc"
fi
