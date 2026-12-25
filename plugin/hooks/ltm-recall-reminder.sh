#!/bin/bash
# UserPromptSubmit hook：使用者的話提到過去時，印一行提醒模型可以用 ltm_query。
#
# 只提醒，不查詢、不碰 ltm：要查什麼詞、查不查，由模型決定（#91）。規格：openspec/specs/proactive-recall-hook。
# 任何情況都 exit 0——exit 2 會擋掉使用者的 prompt。
# 注意：變數後接全形標點要寫 ${VAR}——非 UTF-8 locale 下 bash 會把高位元組併進變數名。
set -u
INPUT=$(cat)

# 只記封閉集合的類別標籤與時間戳，不記任何 prompt 文字。
finish() {
    [ -z "${LTM_RECALL_STATS_FILE:-}" ] || printf '%s %s\n' "$(date +%s)" "$1" >> "$LTM_RECALL_STATS_FILE" 2>/dev/null
    exit 0
}

case "${LTM_RECALL_MODE:-cued}" in
    off) finish off ;;
    cued) ;;
    *)  # 不認得的值（含以前的 always）當作 cued，每個 session 說一次。mkdir 是原子的，而且不跟隨 symlink。
        SESSION=$(printf '%s' "$INPUT" | LC_ALL=C sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9._-]\{1,128\}\)".*/\1/p' | sed -n 1p)
        if mkdir "${TMPDIR:-/tmp}/ltm-recall-mode-${SESSION:-nosession}" 2>/dev/null; then
            echo "ltm: LTM_RECALL_MODE=\"${LTM_RECALL_MODE}\" 不認得，當作 cued（可用的是 cued 與 off）" >&2
        fi ;;
esac

# 必須是一般檔案：讀 fifo 會卡住使用者的 prompt。
CUE_FILE="${LTM_RECALL_CUES:-${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}/hooks/recall-cues.txt}"
if [ ! -f "$CUE_FILE" ] || [ ! -r "$CUE_FILE" ]; then
    echo "ltm: 線索表不是可讀的一般檔案：${CUE_FILE}（本輪不提醒）" >&2
    finish miss
fi
CUES=$(grep -vE '^[[:space:]]*(#|$)' "$CUE_FILE")
[ -n "$CUES" ] || finish miss
# 英文不分大小寫：線索常在句首。
has_cue() { printf '%s' "$1" | LC_ALL=C grep -Eiq -e "$CUES"; }

# 先對整份輸入比對：大多數 prompt 到這裡就結束，不必啟動 python。
has_cue "$INPUT" || finish miss

# 再確認線索是使用者打的字，不是別的 hook 注入的 <system-reminder>，也不是 Claude Code 自己產生的 prompt
# （封閉列舉，會漏）。沒有 python3 或解析失敗時，由第一段決定：多一行提醒的代價很小。
# `-I`：hook 在使用者的專案目錄裡跑，不能載入那裡的 json.py。
if PROMPT=$(printf '%s' "$INPUT" | python3 -I -c '
import json, re, sys
prompt = json.load(sys.stdin.buffer).get("prompt") or ""
prompt = re.sub(r"<system-reminder>.*?</system-reminder>", "", prompt, flags=re.S).lstrip()
generated = ("<", "Base directory for this skill", "This session is being continued", "(Re-invocation of", "Stop hook feedback:")
sys.stdout.buffer.write((("generated" if prompt.startswith(generated) else "typed") + "\n" + prompt).encode("utf-8", "replace"))
' 2>/dev/null); then
    case "$PROMPT" in generated*) finish synthetic ;; esac
    has_cue "${PROMPT#typed}" || finish miss
fi

echo "ltm：這句話提到過去的事。ltm_query 可以搜尋先前的對話：給幾個短的關鍵詞，不要給整句話；找不到就換個說法再查。"
finish hit
