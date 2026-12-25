## Context

`ltm query` and the MCP tool answer from `~/.claude-ltm/derived/`: `index.sqlite3` holds the text of every turn, `vectors.bin` its embeddings. Before each query an incremental build brings the copy up to date, and that build reads every transcript from the first byte to verify a prefix hash. The full read is therefore already paid; the copy adds the cost of building it, the memory that build needs (#87), and answers that lag behind when the build is bounded (#71).

The user fixed the direction in #91: no loss, no second copy, usable at once, all in Swift, exposed over MCP, and two-stage. The recall hook only reminds. This design settles what the user left open. Decisions D2, D3 and D6, the use of `pread` in D1 and the Keychain rule in D9 were made by Claude on the user's instruction to converge without another round.

Exploratory probes (disposable, not a `docs/measurements/` record) found the byte search and the parsing of matching lines to be of the same order of cost, memory below 100 MB, and no CJK text stored as `\uXXXX` in a 3 GB sample. The same query ran more than ten times slower while the machine was saturated by compilers, which is why the time limit covers the scan itself.

## Goals / Non-Goals

**Goals:**

- The first query after installation answers from the complete transcripts in scope.
- Deleting everything under `~/.claude-ltm/` except `memory/` changes no answer.
- Memory use does not grow with the size of the corpus or the number of matches.
- The caller always learns which part of the transcripts was not searched.

**Non-Goals:**

- Semantic retrieval, synonym tables, stemming, or any stored statistics. A vector or a term list derived from conversations is conversation content.
- Case folding beyond ASCII letters. `É` and `é` are different terms.
- Searching tool output or the bodies of written files. The boundary #6 set (tool name and seven metadata fields, 200 characters each) stays.
- Recovering transcripts that were deleted. The setup instructions raise `cleanupPeriodDays` instead.
- Deleting the old index. It is the user's data to delete.
- Ranking quality claims. There is no evaluation set (#33); the order below is a rule, not a measured optimum.

## Decisions

### D1. Search bytes first, parse only lines that contain a term

Each file is read in blocks of 1 MiB with `pread` into a buffer owned by the worker. A vectorized finder looks for each term in the raw JSON bytes; a line without any term is never parsed. A line with one is decoded with `JSONSerialization`, turned into a turn, and the terms are checked again in the decoded text, so a match in an attachment, a tool result or a file path field outside the seven metadata fields does not count.

- `pread` instead of `mmap`: a transcript that is truncated while it is mapped kills the process with `SIGBUS`, and an MCP server must survive that.
- The buffer grows only when one line is longer than the block. The memory bound is workers × max(1 MiB, longest line).
- Most lines that contain a term are not matches: the term is in tool output, in the body of a file, or in a field name. Before a line is decoded, `SearchableSpans` walks its brackets and strings, without decoding, and asks whether a term lies in `message.content` text or in a tool call. It may only skip a line, never confirm one; a line whose structure it cannot follow is decoded.
- Alternative rejected: decode everything and search the decoded text. It is simpler and is kept as the oracle in tests, but decodes the whole corpus for every query.

### D2. Terms are literal, split on white space, at most 8

`query` is split on white space. Double quotes keep a phrase together. ASCII letters match in either case. A term with Han characters also matches its traditional and simplified forms (`QueryExpansion`, offline). More than 8 terms is an error that names the limit, because dropping terms silently would answer a different question. The needle is encoded the way `JSON.stringify` writes it (`"`, `\` and control characters escaped, everything else raw).

### D3. Order by terms matched, rarity and recency

- Band = number of query terms − number of terms the turn contains. It needs no calibration and expresses property 3 of the LTM analogy: several cues pointing at one memory.
- Base score = Σ ln(M / dfᵢ) over the matched terms, where dfᵢ is the number of lines whose raw text contains term i in this scan and M the number of lines that contain any term. Counting raw lines instead of decoded turns keeps the count exact when a line is not parsed (D4). Within a band every candidate matches the same number of terms, so M cancels and no corpus statistic is needed.
- Ties are ordered by time, newest first, then by turn identifier, project and place in the files so the order is total. The identifier comes first because copies of one turn can lie under two projects; the other way round, which copies are kept would depend on the order the files are read.

Turns that match the same terms have the same base score. `conservative` may therefore reorder them by usage history, and `human-like` may move them within the band, exactly as the seam already allows.

### D4. Bounded selection by term combination

The rarity of a term is known only when the scan ends, so a single top-k cannot be kept while scanning. Turns with the same set of matched terms have the same score, whatever the rarities turn out to be. The scan therefore keeps the k newest turns for each of the at most 255 combinations and merges them at the end. Every turn of the exact answer is among them, so the result equals ranking all matches, and memory is bounded by 255 × k small records (file, offset, length, identifiers), not texts. Only the k winners are read again to produce passages.

A line whose raw bytes contain c terms can match at most c terms after decoding. Once enough groups with more than c matched terms are known, such a line cannot enter the result and is not parsed. The scan keeps k + 1 groups instead of k, so the report can say whether there were more. A line that is structurally broken, or that lacks a pointer field, is parsed regardless and counted. Other damage, such as a misspelled literal or an unreadable timestamp, shows only when a line is parsed, so the two numbers are lower bounds and the report words them as "at least".

### D5. Copies and repeated text take one slot

- The same turn (`uuid` and text) in several files, which resuming a session produces, is one hit whose `sessions` holds every searched file that contains it.
- Different turns that match the same terms and have the same text apart from white space, such as skill bodies and templates (#77), collapse into the newest one, with a count of the others. Tool calls of which only an excerpt is searchable are never collapsed: two commands may share their first 200 characters. The count is a lower bound: turns that fell out of the bounded selection are not counted, and the response words it as "at least".
- A `tool_use` block that calls `ltm_query` contributes no text (#62). Its query string is a question, not a memory.

### D6. The calling conversation is left out by default and named

The user's question is in the newest transcript, contains the query terms, and would rank first every time. Claude Code passes the identifier of the call in `_meta["claudecode/toolUseId"]`. The tool looks for that identifier in the last 4 MiB of the project's 100 most recently changed conversations and its 100 most recently changed subagent transcripts, newest first, without a limit on their age, and gives up after half of the call's time, because a call can wait a long time for the user's permission; the file that contains it is the calling conversation. When there is no match it falls back to `CLAUDE_CODE_SESSION_ID`, which goes stale after `/clear` because a stdio server keeps the value it was started with. The response names the excluded session and says how to include it, so a wrong guess is visible and one call away from being corrected. This matters after compaction, when the model may need the start of its own conversation.

### D7. Newest files first; a deadline returns what was found

Work units are segments of files, ordered by modification time, newest first, and by descending offset inside a file. Workers check the deadline before each block. At the deadline the result contains the turns found so far, and the report gives the number and size of files not finished and the modification time after which every file was searched. The MCP default is 20 seconds, leaving 10 of the 30-second budget in `docs/latency-budget.md` for start-up and rendering; `LTM_MCP_SEARCH_SECONDS` changes it. The CLI has no limit unless `--max-seconds` is given.

### D8. The coverage report is part of the answer

The directory walk already lists every transcript of the projects in scope, so the report can name their subagent files with count and size at no extra cost. Other projects are counted by directory only: sizing them would stat tens of thousands of files for a query about one project.

### D9. Anchors without the index

An anchor needs the project name, the turn and the key, all available at query time. The stored history is resolved by reading the files of the projects its anchors point to, looking for the turn identifiers in one pass, only when a strategy reads history, and under the same deadline as the search. The Keychain key is loaded only when events are read or written; every other query uses a random key for the lifetime of the process, so the MCP server never opens a Keychain dialog.

The generation identifier becomes the version of the retrieval rule (`direct-search-1`). It changes when the extraction, band or score rule changes, which is what makes two result lists incomparable.

### D10. The hook is a grep and one line

The hook keeps the two-stage cue match and prints one sentence. It starts no `ltm` process, needs no guard, and falls back to the raw match when `python3` is missing, because an extra reminder costs one line. The mode `always` is removed: reminding on every prompt repeats what the session-start hook says.

### D11. Cancellation

Requests are read on one thread and tool calls run one at a time on another. `notifications/cancelled` with the identifier of the running or a waiting call sets its flag; workers check it together with the deadline, and no response is sent for a cancelled call. When standard input closes, calls already received are finished before the process exits.

## Implementation Contract

- **Behavior.** `ltm query flock inode` in a project directory, on a machine where ltm has never run, prints turns of that project that contain `flock` or `inode`, those with both first, and creates no file. The same query over MCP adds what was not searched and how to include it.
- **Interfaces.**
  - `TranscriptSearch(corpusRoot:).run(SearchRequest) throws -> SearchOutcome`. `SearchRequest`: `query`, `scope`, `includeSubagents`, `excludedSessions`, `limit`, `timeLimit`, `isCancelled`. `SearchOutcome`: ordered `[ScoredTurn]` and a `CoverageReport`.
  - `ltm_query` input: `query` (string, required), `limit` (integer 1–50, default 10), `all_projects`, `include_subagents`, `include_current_session` (booleans, default false). Any other name or type is a tool error.
  - `ltm query` keeps its JSON array; `snippet` is a verbatim passage, `snippetTruncated` says whether it was cut, `sources` lists the transcript paths relative to the corpus root, `matchedTerms` replaces `channels`.
- **Failure modes.** Unreadable directories and files are reported and never treated as empty. A line that contains a term but is not valid JSON is counted and reported. No default project, too many terms and an empty query are errors. The corpus root itself being unreadable is an error.
- **Acceptance.** The tests named in tasks.md; `swift test` passes; a query run against a synthetic corpus leaves the file tree unchanged; the bounded selection equals an oracle that decodes and ranks everything on randomized corpora with a fixed seed; a `docs/measurements/` record gives wall time and peak footprint for the default scope and for all projects.
- **In scope.** Everything listed in the proposal. **Out of scope.** Releasing a new version, deleting `~/.claude-ltm/derived/`, marking MCP results as opened or cited (#66), and any claim about ranking quality.

## Risks / Trade-offs

- [A turn that used other words is not found] → the tool description tells the model to try other words, and an empty result repeats it.
- [A common term matches most lines, so parsing dominates] → the pruning in D4, the deadline in D7.
- [A writer that escapes non-ASCII text as `\uXXXX` would be invisible to the byte search] → the measurement record checks the corpus for such escapes; the test corpus contains one so the limit stays documented.
- [Modification times that do not reflect content, for example after a restore] → they only order the scan and word the deadline report; without a deadline the result does not depend on them.
- [Deleting most of `LTMIndex` removes tests of behavior that survives] → the surviving extraction tests are ported before the module is deleted.

## Migration Plan

1. The new module and its tests land beside the index.
2. The facade, the CLI, the MCP tool and the hook switch over; the index module is deleted in the same change.
3. Users need no action. `ltm build` explains itself, and queries point at the leftover directory.

Rollback is a revert: the old binary still finds its index because nothing deletes it.

## Open Questions

None that block the implementation. Whether the order in D3 serves real questions is a question for an evaluation set (#33).
