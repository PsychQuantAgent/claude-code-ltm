## Why

Every query depends on a copy of the conversations: a SQLite index and a vector file under `~/.claude-ltm/derived/`. Keeping that copy current already reads every transcript in full before each query, and rebuilding it once exhausted the machine's memory (#87). The user decided on 2026-12-25 (#91) that the original transcripts are the only source of truth, that no other copy is stored, and that the first query after installation works without any preparation.

## What Changes

- A query reads `~/.claude/projects/**/*.jsonl` directly: it looks for the query's terms in the raw bytes, parses only the lines that contain one, ranks them and returns verbatim passages with their pointers. Nothing is written outside `~/.claude-ltm/memory/`.
- **BREAKING** A query is a set of literal terms (at most 8), not a sentence matched by meaning. Semantic (vector) retrieval is gone; the caller tries other words.
- The search is two-stage. The first call covers the current project without subagent transcripts and without the calling conversation, and the response lists what was not searched. The model decides whether to widen; the program never widens by itself.
- **BREAKING** The MCP tool `ltm_query` gains `include_subagents` and `include_current_session`, rejects unknown or mistyped arguments, and returns a bounded passage instead of the whole turn.
- The relevance band of a hit becomes the number of query terms it lacks, replacing the number of matched retrieval channels.
- Turns with identical text take one result slot, and calls to `ltm_query` itself never match (#77, #62).
- A search has a time limit in the MCP tool and stops when the client cancels the call (#78).
- **BREAKING** `ltm build`, `--max-refresh-seconds` and `--format recall` are retired. `ltm build` exits with a message that says building is no longer needed.
- The recall hook no longer runs a query. When the prompt refers to the past it adds one line that tells the model it can call `ltm_query`.
- A leftover `~/.claude-ltm/derived/` is reported with a hint that it holds conversation text and can be deleted. The program does not delete it.

## Capabilities

### New Capabilities

- `mcp-query-tool`: the `ltm_query` tool: its arguments, its default scope, the calling conversation, the shape and size of the response, and cancellation.

### Modified Capabilities

- `retrieval`: retrieval reads the transcripts directly; terms, turn extraction, band, order, passages, time limit and coverage replace channels, fusion and embeddings.
- `corpus-indexing`: every requirement is removed. What outlives the index (the corpus is read-only, one result per turn, hook text is not a turn, turns with only tool results do not count) moves to `retrieval`.
- `ltm-cli`: the build, audit, bounded-merge and recall-format requirements are removed; the query output, session exclusion and root checks change; widening, the time limit, the retired command and the leftover-index hint are added.
- `proactive-recall-hook`: the hook reminds instead of querying.
- `strategy-comparison`: the generation identifier names the retrieval rule instead of an index build; the per-channel and known-item requirements are removed with the channels they describe.
- `memory-events`: the generation identifier of an event names the retrieval rule.

## Impact

- Affected specs: `retrieval`, `corpus-indexing`, `ltm-cli`, `mcp-query-tool`, `proactive-recall-hook`, `strategy-comparison`, `memory-events`
- Affected code:
  - New: Sources/LTMSearch/ByteFinder.swift, Sources/LTMSearch/SearchQuery.swift, Sources/LTMSearch/TranscriptFiles.swift, Sources/LTMSearch/TurnReader.swift, Sources/LTMSearch/TurnSelection.swift, Sources/LTMSearch/TranscriptSearch.swift, Sources/LTMSearch/Passage.swift, Sources/LTMSearch/AnchoredTurns.swift, Sources/LTMMCP/MCPServer.swift, Sources/LTMSearch/CallingSession.swift, Sources/LTMSearch/LineScanner.swift, Sources/LTMSearch/ProjectDirectory.swift, Sources/LTMSearch/SearchableSpans.swift, Sources/LTMService/ResultText.swift, Sources/LTMService/RetrievalBanner.swift, Sources/LTMService/ServiceError.swift, Sources/ltm/CommandSupport.swift, Sources/ltm/QueryCommand.swift, scripts/measure-search/main.swift, plugin/hooks/ltm-recall-reminder.sh, docs/measurements/2026-12-25-direct-transcript-search.md
  - Modified: Package.swift, Sources/LTMService/LTMService.swift, Sources/LTMMCP/RetrievalTool.swift, Sources/LTMMCP/MCPProtocol.swift, Sources/ltm/MarkCommand.swift, Sources/ltm/MemoryCommand.swift, Sources/ltm/MCPCommand.swift, Sources/ltm/CommandLine.swift, plugin/hooks/hooks.json, scripts/measure-baseline.sh, CLAUDE.md, README.md, .claude/rules/ltm-analogy.md, .claude/rules/read-originals-directly.md, .claude/rules/anchor-key-in-probes.md, docs/latency-budget.md, docs/measurements/README.md, plugin/README.md, plugin/skills/ltm-recall/SKILL.md, plugin/skills/ltm-setup/SKILL.md, CHANGELOG.md
  - Removed: Sources/LTMIndex/IndexBuilder.swift, Sources/LTMIndex/IndexDatabase.swift, Sources/LTMIndex/RetrievalEngine.swift, Sources/LTMIndex/Embedding.swift, Sources/LTMIndex/Segmentation.swift, Sources/LTMIndex/BuildTuning.swift, Sources/LTMIndex/DerivedLocation.swift, Sources/LTMIndex/RecallMarker.swift, Sources/LTMIndex/CorpusScanner.swift, Sources/LTMService/AuditMessage.swift, Sources/LTMService/ShortfallMessage.swift, Sources/LTMService/RecallBlock.swift, Sources/ltm/Commands.swift, Sources/LTMEval/KnownItemHarness.swift, scripts/measure-retrieval/main.swift, scripts/gate-harness/main.swift, plugin/hooks/ltm-recall-gate.sh
