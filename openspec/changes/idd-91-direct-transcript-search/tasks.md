Every Example of the specs has one test that carries the marker `spectra-scenario: <capability> / <Scenario> / <Example>`. Tests are written first and seen to fail.

## 1. Search module (LTMSearch)

- [x] 1.1 The byte finder returns the first occurrence of a term in a buffer, ignoring the case of ASCII letters and never reading outside the buffer; verified by randomized comparison with a byte-by-byte search in `ByteFinderTests`.
- [x] 1.2 Query text becomes at most eight literal terms with quotes, duplicates, Han variants and JSON encoding handled, and a query without a term or with nine is refused by name; verified by `SearchQueryTests`. Covers "A query is a set of at most eight literal terms".
- [x] 1.3 The turn reader extracts exactly the text named in "Only conversation text and tool-call metadata can match", with the surviving cases of the old scanner tests ported; verified by `TurnReaderTests`. Covers "Only conversation text and tool-call metadata can match".
- [x] 1.4 The file walk lists the transcripts of the scope with size and modification time, separates subagent transcripts, counts other projects, and reports unreadable directories; verified by `TranscriptSearchTests`. Covers "The report states what was searched and what was not".
- [x] 1.5 The bounded selection keeps the k newest turns per term combination, merges copies and repeated text, and equals the exhaustive ranking on 200 seeded random corpora with one and four workers; verified by `SearchOracleTests`. Implements "Order by terms matched, rarity and recency". Covers "The bounded selection returns what ranking every match would return"; "The relevance band is the number of query terms a turn lacks"; "Copies and repeated text take one result slot".
- [x] 1.6 The parallel scan splits large files at line boundaries, skips lines that cannot enter the result, stops at a deadline or on cancellation, and reports coverage; verified by `TranscriptSearchTests`. Covers "A search stops at its deadline and says how far it got".
- [x] 1.7 A passage is a verbatim substring of at most 600 characters that covers as many matched terms as fit and marks its cuts; verified by `PassageTests`. Covers "Returned text is a verbatim passage whose cuts are marked".
- [x] 1.8 The turns that recorded anchors point to are read back from the transcripts of their projects in one pass; verified by `AnchoredTurnsTests`.

## 2. Facade and command line

- [x] 2.1 `LTMService.query` and `compare` answer from `TranscriptSearch`, record events with the generation `direct-search-1`, and read history only for strategies that use it; verified by `LTMServiceTests` and `ComparisonModeTests`. Covers "A query reads the transcripts directly and stores nothing"; "The corpus is opened for reading only"; "Every result carries the four-field pointer"; "Strategy application goes through the MemoryStrategy seam with archival as default"; "Query scope defaults to one project and widens only explicitly"; "Event records carry pointers and statistics only"; "Presentation records carry a query class label and no query text".
- [x] 2.2 `ltm query` prints the fields and options of the ltm-cli spec, with coverage on standard error; verified by `CLICommandTests`. Covers "ltm query can widen to subagents and limit its time"; "ltm query prints pointered hits in human and JSON forms"; "ltm query can exclude the caller's own session"; "Roots are containment-checked before anything is created".
- [x] 2.3 `ltm build` exits with status 2 and explains that building is not needed, and a leftover index is named and left unchanged; verified by `CLICommandTests`. Covers "ltm build is retired with an explanation"; "A leftover derived index is pointed out and never deleted".

## 3. MCP tool

- [x] 3.1 `ltm_query` checks its arguments, searches the default scope, and lists every part it left out with the argument that includes it; verified by `RetrievalToolTests`. Covers "The tool searches narrowly first and says how to widen"; "Arguments are checked before the search".
- [x] 3.2 The calling conversation is found by the tool-use identifier, then by the environment, and is named in the answer; verified by `CallingSessionTests`. Covers "The calling conversation is left out unless asked for".
- [x] 3.3 Transcript lines carry the passage prefix and 50 maximal results stay below 50,000 characters; verified by `RetrievalToolTests`. Covers "The answer is data, bounded, and cannot imitate its frame".
- [x] 3.4 A cancelled call gets no response and later calls are served; calls received before end of input are answered; verified by `MCPServerTests` and `MCPStdoutTests`. Covers "A call ends within its time limit or when it is cancelled".
- [x] 3.5 The server answers without a Keychain and without writing a file; verified by `MCPStdoutTests`. Covers "The tool needs no secret and leaves no trace".

## 4. Hook

- [x] 4.1 The prompt hook prints the one-line reminder for a cue and nothing otherwise, in every mode of the spec, and records only the four labels; verified by `RecallHookShellTests`. Covers "A prompt that refers to the past makes the hook remind the model"; "The hook records only closed-set outcome labels"; "The cue file is a plain-text enumeration that documents its own miss cost"; "Session start reminds Claude that recall exists".

## 5. Retirement of the index

- [x] 5.1 The module `LTMIndex`, the known-item harness, the measuring tools that used them and their tests are gone, and nothing in `Sources/` imports SQLite or NaturalLanguage; verified by `PackageDependencyTests` and a clean `swift build`.
- [x] 5.2 `scripts/measure-baseline.sh` runs against the new command with a whitelist that matches the environment variables the sources read; verified by `BaselineQueryFileTests`.

- [x] 5.3 `ltm memory` (requirement "A command exists to inspect and repair the event store") inspects without writing, and every command that uses the memory root refuses one inside the corpus; verified by the memory tests of `CLICommandTests`.

## 6. Documents and measurement

- [x] 6.1 `CLAUDE.md`, the rules, `README.md`, the plugin documents and `docs/latency-budget.md` describe direct reading, contain no instruction to build an index, and tell users to raise `cleanupPeriodDays`; verified by content review and a search for `ltm build`, `vectors.bin` and `index.sqlite3`.
- [x] 6.2 `docs/measurements/2026-12-25-direct-transcript-search.md` records wall time, CPU time and peak footprint for the default scope and for all projects, the load of the machine, and the check for escaped non-ASCII text, produced by a committed tool that prints counts only; verified by running the tool and reviewing the record.
- [x] 6.3 `CHANGELOG.md` lists the breaking changes under an unreleased heading; verified by content review.

## 7. Whole-change checks

- [x] 7.1 `swift test` passes from a clean build directory.
- [x] 7.2 A review by readers who did not write the code finds no unresolved blocking defect, and each fixed one has a test that failed before the fix.
