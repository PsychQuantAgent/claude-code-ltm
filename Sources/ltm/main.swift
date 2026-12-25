import Foundation

// 這個檔案只負責把 argv 交出去並把結束碼交回 kernel；子命令在 `CommandLine.swift`。

// **SIGPIPE 忽略掉，讓寫入失敗變成 errno 而不是死亡。**
//
// 預設下，往一個沒有讀端的 pipe 寫會收到 SIGPIPE 而終止行程——`write()` 根本不會回傳，所以「把寫入包在 `try?` 裡」
// 對這個情況無效（exit 141 = 128 + 13）。診斷訊息不該有能力殺掉主工作，MCP server 也要能具名說出 stdout 關閉了。
//
// 代價：往已關閉的 stdout 寫會安靜失敗，`ltm query | head` 不會立刻結束。輸出本來就被截斷，讀端也走了。
signal(SIGPIPE, SIG_IGN)

let arguments = Array(CommandLine.arguments.dropFirst())
exit(LTMCommandLine.run(arguments: arguments))
