import LTMCore
import LTMEval
import LTMQuery

/// 服務層的錯誤。**訊息住在這裡，不住在呼叫端**（#44）：CLI 與 MCP 都直接印 `\(error)`，所以同一個錯誤在兩邊說的
/// 是同一句話。
public enum ServiceError: Error, Sendable, Equatable, CustomStringConvertible {
    /// `mark` 需要事件存放，而這個 service 沒有。
    case markRequiresEventStore
    /// `mark` 需要呈現紀錄存放，而這個 service 沒有。
    case markRequiresRecordStore
    /// `shown` 是曝光不是 deliberate 訊號——它由呈現當下自動寫入。
    case markRequiresDeliberateKind
    case presentationNotFound(PresentationID)
    case rankOutOfRange(rank: Int, presented: Int)
    /// 無法決定查詢範圍，而且沒有明示要跨 project。
    case ambiguousScope(workingDirectory: String)
    /// 記憶層的根落在語料裡。
    case rootInsideCorpus(path: String)
    /// 指名了一個不存在的策略。**不退回預設值**：靜默改用 archival 會讓一個打錯的名字看起來像執行了使用者要的策略。
    case unknownStrategy(name: String)
    /// 要求比較模式，但沒有地方可以記錄它。
    ///
    /// **不能記錄的比較不執行。** 計分要的是「這次呈現的哪一個位置由誰貢獻」；紀錄掉了，使用者看到的交錯結果與
    /// 記錄成功的那一種完全無法分辨。
    case comparisonRequiresStores
    /// 這一對策略無法共用同一份 projection。
    ///
    /// 交錯器收**一份** projection，而它的形狀由 `appliesSpreadingActivation` 決定（擴散激發只授權給 `human-like`，
    /// #15）。兩個都消費歷史、卻對擴散有不同要求的策略，共用一份必然讓其中一邊看到沒授權它看的統計。
    /// 不消費任何訊號的策略（`archival`）不構成要求。
    case incompatibleComparisonPair(a: String, b: String)
    /// 排序回傳了不在候選裡的東西。seam 的排列性檢查應該早就擋掉，所以出現就是 bug；沒有指標的結果不能回傳。
    case unattributableResult

    public var description: String {
        switch self {
        case .markRequiresEventStore, .markRequiresRecordStore:
            return """
                這條路徑沒有事件／呈現紀錄存放。
                `ltm mark` 要記的是互動，而互動要記在某個地方——請確認 memory root 可用。
                """
        case .markRequiresDeliberateKind:
            return """
                `shown` 是曝光不是 deliberate 訊號，它由呈現當下自動寫入。
                可記的是：--opened / --cited / --pinned / --dismissed。
                """
        case .presentationNotFound(let id):
            return """
                找不到呈現紀錄：\(id)
                只有 `--compare` 的查詢會寫呈現紀錄，而 id 印在它的 footer 上。
                （`--record` 只寫 shown 事件、不寫紀錄——名次要翻回 anchor 需要那份紀錄。）
                """
        case .rankOutOfRange(let rank, let presented):
            return "名次 \(rank) 超出範圍——那次呈現有 \(presented) 筆（名次由 1 起算）。"
        case .ambiguousScope(let directory):
            return """
                工作目錄（\(ResultText.singleLine(directory))）沒有對應的對話紀錄，無法決定要搜哪個專案。
                CLI 請用 `--project <名稱>` 指定，或 `--all-projects` 搜全部；MCP 請帶 `all_projects: true`。
                """
        case .rootInsideCorpus(let path):
            return """
                這個路徑落在唯讀語料裡：\(path)
                語料是 source of truth，任何寫入都是 bug。請把 LTM_MEMORY_ROOT 指到語料之外的位置。
                """
        case .unknownStrategy(let name):
            return "未知策略：\(name)（可用：\(StrategyRegistry.known.joined(separator: "、"))）"
        case .comparisonRequiresStores:
            return """
                比較模式需要事件與呈現紀錄的存放，但取不到
                不能記錄的比較不會執行——一份記不下來的交錯結果與一份記下來的
                在畫面上完全一樣，照做只會讓這次呈現的證據值安靜歸零。
                請確認 LTM_MEMORY_ROOT 指到可寫、且不在語料內的位置。
                """
        case .incompatibleComparisonPair(let a, let b):
            return """
                \(a) 與 \(b) 無法交錯比較：兩者對擴散激發的要求不同
                交錯器收單一 projection，而擴散的授權是逐策略的——共用一份必然
                讓其中一邊看到 spec 沒授權它看的統計。這裡拒絕而不是挑一邊。
                """
        case .unattributableResult:
            return "排序回傳了不在候選裡的結果，而沒有指標的結果不能回傳。這是 bug。"
        }
    }
}
