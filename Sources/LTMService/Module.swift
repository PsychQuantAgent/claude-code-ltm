// LTMService — 唯一同時看得到搜尋、策略與事件儲存的地方。
//
// CLI 與 MCP server 都是它的薄 adapter：adapter 只翻譯輸入輸出，契約住在這裡。判準是刪除測試——刪掉 facade，
// 每個介面都斷；刪掉一個 adapter，只少一個介面。邏輯若寫進 adapter，兩個介面的行為會漂移，而不變式測試只蓋得到
// 其中一邊。
//
// facade 擁有四件事：把搜尋結果配上 anchor、經 seam 套用策略、寫事件，以及「搜了哪裡、哪裡沒搜」的說法。
