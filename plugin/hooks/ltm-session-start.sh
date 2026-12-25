#!/bin/bash
# SessionStart hook：一句說明，任何 source（startup / resume / clear / compact）都印；不跑查詢。
cat > /dev/null   # 讀掉 stdin 的 JSON，避免寫端收到 SIGPIPE
LINE="ltm：這台機器上過去的 Claude Code 對話可以用 ltm_query 搜尋，給幾個短的關鍵詞；預設只搜目前專案，回應會說怎麼擴大。"
# 提醒關掉時不能說會再提醒：沒看到提醒會被當成「這句話沒提到過去」。
[ "${LTM_RECALL_MODE:-cued}" = off ] || LINE="${LINE}使用者提到「之前／上次／earlier」這類說法時，會再提醒一次。"
echo "$LINE"
exit 0
