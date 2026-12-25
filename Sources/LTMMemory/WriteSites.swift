/// # 會改變檔案系統的站點
///
/// 語料唯讀，而且除了記憶層以外什麼都不寫（`.claude/rules/read-originals-directly.md`）。所以這張表很短，也應該一直
/// 很短：每個站點為什麼安全，一列一列說清楚。
///
/// 由 `WriteSiteTableSyncTests` 守著：新增寫入而沒掛標記、或標記與這張表對不上，都會變紅。那條檢查買得到什麼、買不到
/// 什麼寫在測試檔裡，這裡不複述。它不證明清單完整。
///
/// | `WRITE-SITE` 標記 | 動作 | 判定 |
/// |---|---|---|
/// | `memory-append-open` | `open(O_NOFOLLOW)` + `ExclusiveFile.verify` | ✅ |
/// | `memory-append-write` | `write(2)` | ✅ 在 `memory-append-open` 的檢查之後 |
/// | `memory-append-seal` | `write(2)` | 同上（殘行封口）|
/// | `memory-prune-open` | `open(O_NOFOLLOW)` + `ExclusiveFile.verify` | ✅ |
/// | `memory-prune-truncate` | `ftruncate` | ✅ 檢查在它之前 |
/// | `memory-prune-write` | `write(2)` | ✅ 在 `memory-prune-open` 的檢查之後 |
/// | `memory-backup-create` | `open(O_CREAT\|O_EXCL)` | 最後一段擋住（`O_EXCL` 對 symlink 回 `EEXIST`）；**父目錄不擋**（TOCTOU 類，#40 既決限度）|
/// | `memory-backup-write` | `write(2)` | ✅ 在上一列建立的 fd 上 |
/// | `memory-backup-cleanup-a` | `try? removeItem` | 只動我們自己剛建的備份檔 |
/// | `memory-backup-cleanup-b` | 同上 | 同上 |
/// | `cli-memory-root-mkdir` | `createDirectory` | **只有一層**：`CommandSupport.validatedMemoryRoot` 的 containment。`CanonicalStore.validatedPath` 跑在這個 mkdir **之後**，擋不住它 |
enum WriteSites {}
