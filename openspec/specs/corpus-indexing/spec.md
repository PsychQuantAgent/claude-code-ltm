# corpus-indexing Specification

## Purpose

TBD - created by archiving change 'retrieval-engine-and-cli'. Update Purpose after archive.

## Requirements

### Requirement: The corpus is read and never written

Index construction SHALL open files under the corpus root (`~/.claude/projects/`) for reading only. No code path in indexing, retrieval, or the CLI SHALL create, modify, or delete any file under the corpus root. Path containment SHALL be decided by the inode-identity guard already provided by `CorpusLocation` (symlink- and firmlink-resistant), not by string comparison.

#### Scenario: A build leaves the corpus untouched

- **WHEN** `ltm build` runs over a fixture corpus and completes
- **THEN** the corpus tree's file contents, metadata set, and directory structure are byte-identical to before the build, and all build products reside under `~/.claude-ltm/derived`

#### Scenario: A write attempt inside the corpus is refused

- **WHEN** any component asks the index layer to place an output file at a path that resolves into the corpus root
- **THEN** the operation fails with an error before any byte is written

---
### Requirement: The derived index is a pure derivative of the corpus

Deleting the entire derived directory and rebuilding SHALL produce an index that returns identical results for identical queries. Nothing SHALL live only in the index: any datum needed to answer queries MUST be recomputable from the corpus and the build configuration.

#### Scenario: Delete-and-rebuild equivalence

- **WHEN** queries Q1..Qn are executed and their results recorded, then `~/.claude-ltm/derived` is deleted entirely and `ltm build` runs again
- **THEN** re-executing Q1..Qn returns results identical to the recorded ones

---
### Requirement: Incremental builds resume from a verified prefix

For each source file, the build SHALL record a prefix hash and processed byte count. On a subsequent build, a file whose stored prefix hash matches SHALL be read only from the recorded offset; a file whose prefix hash does not match SHALL be re-parsed from the beginning. An incremental build SHALL be result-equivalent to a full rebuild over the same corpus state.

#### Scenario: Appended-only file is read from the tail

- **WHEN** bytes are appended to a jsonl file after a build and an incremental build runs
- **THEN** only the appended region of that file is parsed, and subsequent queries return the same results a full rebuild would return

#### Scenario: A rewritten file is fully re-parsed

- **WHEN** a jsonl file's existing bytes change (prefix hash mismatch) and an incremental build runs
- **THEN** that file is re-parsed from offset zero and stale chunks derived from its former content are no longer retrievable

---
### Requirement: The index declares its layout version and embedding revision

The derived index SHALL record the index layout version and the `NLContextualEmbedding` revision it was built with. A layout version different from the running binary's SHALL cause the next build to start from nothing. Vectors from different embedding revisions SHALL NOT coexist in one index.

#### Scenario: Layout version mismatch triggers a from-scratch build

- **WHEN** the derived index carries a layout version other than the one the binary expects and `ltm build` runs
- **THEN** the build discards the existing derivative and rebuilds from nothing, exiting 0

---
### Requirement: Chunk granularity is one conversation turn with full pointer metadata

Indexing SHALL create exactly one chunk per jsonl conversation turn, except the turns enumerated in "Turns with no text or only tool results produce no chunk", which produce none. A conversation turn is identified by its project and `uuid`; it is carried by one or more records whose top-level `type` is `user` or `assistant`, whose pointer fields are present and valid, and that carry a `message` object (several records when session resume has copied the turn, below). Records that do not have that shape produce no chunk; they are skipped and counted in the scan's skip tally. Each chunk SHALL be addressable by the pointer tuple `(project, sessions, uuid, timestamp)` alongside its text and vector, and the tuple SHALL be returned with any retrieval hit derived from that chunk. The `sessions` component is a set held in `chunk_sources`, one entry per source file holding the chunk; the other three are scalar columns on the chunk row.

**A chunk is routinely held by more than one source file.** Session resume copies the same turn into a new file, so one turn commonly exists in several session files; deduplication is by the turn's identity — its project fingerprint and `uuid` — and the copies' content is identical, so those copies produce exactly one chunk. The chunk SHALL therefore additionally carry the set of session identifiers of every source file that holds it — one entry per holding source, each entry being that source's own session identifier. **This capability owns the definition of that set**; the `retrieval` and `ltm-cli` capabilities reference it and specify only how their own layer surfaces it.

**There is no privileged single source.** A chunk SHALL NOT carry a scalar "the" session identifier, and no consumer SHALL treat any element of the source set as a representative. The set MAY be ordered by source key for display determinism, but that order carries no meaning and element zero is not special.

This replaces an earlier rule that stored one chosen session identifier per chunk ("the most recently observed one"). That rule never held: resume copies preserve the original message timestamp, so the timestamp comparison it relied on always tied, and the outcome was decided by source-key ordering — that is, by file *path*, which is position rather than content. It was also unstable: measurement showed the chosen value changing for a turn whose content never changed, simply because another resume copy appeared and moved the extremum of the set. The `chunks.session_id` column was therefore removed in index layout 5; `chunk_sources` is the only place session identity lives. (Measured in `docs/measurements/2026-08-18-resume-duplication.md`: 12,488 turns across 8,324 files with identical content, 98.9% of them under differing session identifiers.)

`timestamp` SHALL remain a single value. Every source holding a given turn carries that turn's original message timestamp, so the set would have exactly one distinct member — measured at 0.00% divergence across the 2,736 cross-file turns that actually become chunks (8,744 files scanned) (`docs/measurements/2026-08-18-resume-duplication.md`, "補量" section). That measurement describes the corpus as it stands, not a guarantee from the writer of these files: were resume copies ever to rewrite the timestamp, this scalar would acquire exactly the instability that removed the session scalar, and SHALL then be revisited the same way.

#### Scenario: Every chunk is pointered

- **WHEN** a fixture corpus of 3 projects and 50 turns is indexed
- **THEN** the index contains 50 chunks and each carries a non-empty `project`, `uuid` and `timestamp` plus a `sessions` set with at least one entry

#### Scenario: A turn held by two sources carries both session identifiers

- **GIVEN** two session files holding the same turn with identical content and identical message timestamps, as session resume produces
- **WHEN** the corpus is indexed and that turn's chunk is examined
- **THEN** the chunk carries a source set of two entries, one per holding file, each with that file's own session identifier

##### Example: resume copy under differing session identifiers

- **GIVEN** file `s-B.jsonl` holds turn `t-1` under session `s-B`, and file `s-A.jsonl` holds the identical turn `t-1` under session `s-A`, both with the same message timestamp
- **WHEN** the corpus is indexed
- **THEN** exactly one chunk exists for `t-1` and its source set is `{s-A, s-B}` — neither is designated as the chunk's session

#### Scenario: A turn held by one source carries a single-entry set

- **GIVEN** a turn appearing in exactly one session file
- **WHEN** the corpus is indexed and that turn's chunk is examined
- **THEN** the chunk's source set has exactly one entry, holding that file's session identifier

---
### Requirement: Hook-injected context never becomes a turn

Claude Code stores the text a hook injects (`UserPromptSubmit` / `SessionStart` stdout or `additionalContext`) in the session transcript as records whose top-level `type` is `attachment` (`attachment.type` = `hook_additional_context`, `attachment.hookEvent` naming the hook), not as `user` or `assistant` records. The indexer SHALL derive chunks only from records whose top-level `type` is `user` or `assistant`; every other record SHALL be counted under the `notATurn` skip tally and SHALL contribute no chunk, no trigram, no token, and no vector, regardless of its content. The indexer SHALL NOT inspect turn text for recall markers. Verification on this machine's corpus (2026-09-04; check: scan `~/.claude/projects/**/*.jsonl` for lines containing `hook_additional_context`, decode each and tally the **top-level `type`** — the hook-injected records are all `type: "attachment"`, which `chunk(from:)` skips). Note the discriminating predicate: a naive `"hook_additional_context" in line` count also picks up a handful of real `user`/`assistant` turns (6 + 5 on this machine at a later scan) that merely **quote** the string while discussing this feature — which is precisely why a marker-based exclusion would corrupt real conversation. The counts drift with the live corpus, so the durable claim is qualitative: injected recall lands in `attachment` records, never in turns.

#### Scenario: An injected recall block is an attachment and yields no chunk

- **WHEN** a session file contains a `user` turn, an `attachment` record with `hookEvent` `UserPromptSubmit` whose content is a full `<!-- ltm:recall v1 -->` … `<!-- /ltm:recall -->` block containing the token `ZQXJTOKENA`, an `attachment` record with `hookEvent` `UserPromptSubmit` whose content is unmarked text, and an `attachment` record with `hookEvent` `SessionStart`
- **THEN** the scan produces exactly one chunk, whose text is the user turn, no chunk text contains `ZQXJTOKEN`, and `skipped.notATurn` equals 3

#### Scenario: Turn text that mentions the marker is indexed verbatim

- **WHEN** a `user` turn's text quotes the literal string `<!-- ltm:recall v1 -->` while discussing this feature
- **THEN** the chunk text equals the turn text unchanged. This holds because `indexableText` is the identity on strings and only concatenates a turn's `text` blocks — there is no marker-dependent branch; `unmarkedInputIsIndexedExactlyAsBefore` pins the digest of four representative inputs against regression

---
### Requirement: Chunk-source counts are engine-maintained derived data

The derived index SHALL record, for every chunk, how many `chunk_sources` rows reference it (`chunks.source_count`), and, for every source key that holds at least one `chunk_sources` row, how many rows it holds (`source_chunk_counts`). A source key holding no rows SHALL have no `source_chunk_counts` row. Both SHALL be written only by SQLite triggers on `chunk_sources`, inside the transaction of the statement that changes `chunk_sources`; application SQL SHALL NOT assign `source_count` nor write `source_chunk_counts`. The key columns of a `chunk_sources` row (`chunk_id`, `source_key`) SHALL be immutable: an update to either SHALL abort. No SQL statement in the indexing code SHALL write `chunk_sources` with REPLACE conflict resolution, because a REPLACE deletion does not fire DELETE triggers under SQLite's default `recursive_triggers = OFF`. Both counts are part of the pure derivative: after any sequence of incremental builds they SHALL equal a recomputation from `chunk_sources`, and an incremental build SHALL leave them equal to what a full rebuild over the same corpus produces.

#### Scenario: Counts follow inserts, re-observation and deletion

- **WHEN** a build inserts turns, re-observes an existing turn in the same source, observes the same turn in a second source, and later deletes one of the two sources
- **THEN** every chunk's `source_count` and every source's count equal a recomputation from `chunk_sources`, and the deleted source has no `source_chunk_counts` row

##### Example: one turn held by two sources, then one source deleted

| Step | `chunk_sources` rows | `source_count` of T | `source_chunk_counts` |
| ---- | -------------------- | ------------------- | --------------------- |
| insert T from s1 | (T,s1) | 1 | s1→1 |
| re-observe T in s1 (upsert updates) | (T,s1) | 1 | s1→1 |
| observe T in s2 | (T,s1),(T,s2) | 2 | s1→1, s2→1 |
| delete source s1 | (T,s2) | 1 | s2→1 |

#### Scenario: Changing a link's key is refused by the engine

- **WHEN** any statement updates `chunk_id` or `source_key` of an existing `chunk_sources` row
- **THEN** the statement aborts and neither count changes

#### Scenario: Removing a trigger is detected

- **WHEN** the INSERT or the DELETE trigger on `chunk_sources` is dropped and the write paths are exercised
- **THEN** the equivalence assertion between the stored counts and the recomputation fails

---
### Requirement: The cursor-coverage gate reads structural counts

Before an incremental build scans the corpus, unless it runs the whole-index audit in this check's place (`ltm build --audit`, or `ltm build` on an index that owes an audit), it SHALL refuse to proceed when the derived counts show a chunk whose `source_count` is 0, or a source key present in `source_chunk_counts` that has no `scan_state` row. The check SHALL read the chunks whose `source_count` is 0 through a partial index restricted to that condition, and SHALL compare the source keys of `source_chunk_counts` against those of `scan_state`; it SHALL NOT walk `chunk_sources`. The refusal SHALL state, when there are any, the number of chunks whose `source_count` is 0, and, when there are any, the number of source keys in `source_chunk_counts` without a `scan_state` row, naming at most the first three of those keys in sorted order; it SHALL say that these are readings of the maintained counts, because when a count has drifted a chunk that has links can read as having none (#61 R10); it SHALL NOT count the orphan-chunk entry (which travels in the same list as the keys) as a source or name it among them (#61 R9), and SHALL direct the user to `ltm build --full`, or, when the index owes an audit, to `ltm build`. **The check is sound only while the derived counts agree with `chunk_sources`**: for every such index that owes no audit, its decisions SHALL equal those of the whole-index formulation, and its refusal SHALL list the same findings (orphan chunks by `NOT IN` over `chunk_sources`; source keys of `chunk_sources` `EXCEPT` those of `scan_state`). When the counts have drifted — `chunk_sources` or the counts changed other than through the triggers, for example by a write with the triggers disabled or dropped, a direct write to a count, or dropping and recreating `chunk_sources` — the two formulations can disagree in either direction, and only the whole-index audit (`ltm build --audit`, the audit an owed index runs, and the audit at the end of a from-scratch build) detects it. Deleting a chunk row from outside ltm is a different inconsistency: it leaves the chunk's `chunk_sources` rows dangling while the counts still agree, neither formulation sees it, and only the audit's dangling-link check finds it. Within the threat model of #44 — a rolled-back transaction, an index from an older binary, a deleted cursor row — the counts change in the same transactions as `chunk_sources`, so they agree and the refusal semantics are kept; the per-build check trusts the trigger bodies. The equivalence tests check the shipped definitions; the audit checks the counts the triggers have written so far, not the definitions stored in a given index file, so a trigger replaced under the same name passes the audit until a write goes through it (#61 R9). A from-scratch build SHALL NOT run this check.

#### Scenario: A chunk that lost its last source is refused

- **WHEN** the last `chunk_sources` row of a chunk is deleted and an incremental build runs
- **THEN** the build refuses, naming one chunk whose `source_count` is 0 as a reading of the maintained counts, and merges nothing

#### Scenario: A source without a cursor is refused

- **WHEN** a source key holds chunks and its `scan_state` row is deleted, and an incremental build runs
- **THEN** the build refuses, naming that source key, and merges nothing

#### Scenario: The orphan check uses the partial index

- **WHEN** the query plan of the orphan-count statement is inspected on an index at layout 6 or later (the layout that introduced the partial index)
- **THEN** every step of the plan that reads `chunks` goes through the partial index over `source_count = 0`

---
### Requirement: A source file that disappears has its chunks invalidated

When a source file present in the previous scan state is absent from the current scan, indexing SHALL remove the chunks derived from it. A source that cannot be read SHALL NOT be treated as absent: the two conditions SHALL be distinguished, and an unreadable source SHALL be reported rather than causing deletion.

Without this, an incremental index retains chunks that a full rebuild would not produce, which violates the pure-derivative invariant while leaving retrievable text that points at a turn no longer in the corpus.

#### Scenario: Deleted source is invalidated

- **GIVEN** an index built over a corpus containing `s-A.jsonl`
- **WHEN** `s-A.jsonl` is deleted and an incremental build runs
- **THEN** chunks derived from `s-A.jsonl` are no longer retrievable, and the incremental result matches a full rebuild

#### Scenario: Unreadable source is reported, not silently invalidated

- **WHEN** a source file exists but cannot be opened during a scan
- **THEN** the build reports the unreadable source and does not delete that source's chunks

---
### Requirement: An incomplete trailing record is re-read on the next scan

When the tail of a source file contains a partial record — as happens when the file is appended to while being scanned — the recorded resume offset SHALL NOT advance past the last complete record. The verified prefix SHALL cover only the bytes whose records were fully parsed.

The count of records skipped because they were incomplete SHALL be reported separately from the count skipped because they were malformed. Conflating them reports ordinary concurrent writing as corpus corruption.

#### Scenario: A partially written record is indexed on the following scan

- **GIVEN** a scan that reads a source file while its final record is only partially written
- **WHEN** the record is completed and a subsequent incremental scan runs
- **THEN** that record is indexed, and it is not reported as malformed

---
### Requirement: Turns with no text or only tool results produce no chunk

This requirement covers records whose top-level `type` is `user` or `assistant`, whose pointer fields are present and valid, and that carry a `message` object. Among those records, indexing SHALL produce no chunk in exactly the following two cases, and in no other case on account of the turn's content. This is a closed enumeration: a further case SHALL NOT be added by analogy to these two.

1. **No indexable text**: the turn's indexable text is empty, or empty after normalization. The scan SHALL count it under `noIndexableText`.
2. **Tool results only**: the turn's `message.content` is a block array that contains at least one `tool_result` block, and every block that is not a `tool_result` block yields no indexable text: it is not a `tool_use` block (a `tool_use` block always yields a `⟨tool NAME…⟩` marker, whether or not it has metadata fields), and if it is a `text` block its text is empty after normalization. Blocks of types other than `tool_result`, `tool_use` and `text`, and blocks without a `type`, yield no indexable text. The scan SHALL count such a turn under `toolResultOnly`.

The two cases are mutually exclusive: a turn under case 2 always has the non-empty indexable text `⟨tool_result ok⟩` or `⟨tool_result error⟩`, so it never falls under case 1. No turn SHALL be counted under both.

A turn whose content is a plain string SHALL NOT fall under case 2, whatever the string says: the decision is made from the block structure, never by matching the text against a marker. Every turn covered by this requirement and falling under neither case SHALL be indexed with exactly the text, span and anchor it would have had without this requirement — in particular a turn that holds a `tool_use` block, with or without metadata fields.

Both counters SHALL be part of the scan's skip tally, included in its total and summed when tallies are combined, so that a change in either count is visible on its own.

#### Scenario: A record holding only a tool result produces no chunk

- **WHEN** a corpus whose only conversation turn is a `type: user` record with one `tool_result` block is scanned
- **THEN** the scan produces no chunk, `skipped.toolResultOnly` equals 1, and `skipped.noIndexableText` equals 0

#### Scenario: A tool call without metadata fields is still indexed

- **WHEN** a `type: assistant` record holds one `tool_use` block named `TodoWrite` whose `input` has none of the metadata fields
- **THEN** the record produces one chunk whose text is `⟨tool TodoWrite⟩`, and nothing is counted under `toolResultOnly`

#### Scenario: A tool call with a metadata field is still indexed

- **WHEN** a `type: assistant` record holds one `tool_use` block named `Bash` whose `input.command` is `ls`
- **THEN** the record produces one chunk whose text is `⟨tool Bash command=ls⟩`

#### Scenario: A block that yields no text does not keep a tool result

- **WHEN** a `type: assistant` record holds a `thinking` block followed by a `tool_result` block
- **THEN** the record produces no chunk and is counted under `toolResultOnly`

#### Scenario: A mixed turn keeps its text and anchor

- **WHEN** a `type: assistant` record holds a `text` block `checking the build` followed by a `tool_result` block
- **THEN** the record produces one chunk whose text (`checking the build`, a newline, `⟨tool_result ok⟩`), span and anchor equal those produced before this requirement existed

##### Example: which records produce a chunk

| Content of the record | Chunk | Counted under |
| --- | --- | --- |
| block array: one `tool_result` | none | `toolResultOnly` |
| block array: two `tool_result` blocks | none | `toolResultOnly` |
| block array: whitespace-only `text` block and one `tool_result` | none | `toolResultOnly` |
| block array: `thinking` block and one `tool_result` | none | `toolResultOnly` |
| block array: `image` block and one `tool_result` | none | `toolResultOnly` |
| block array: a block without `type` and one `tool_result` | none | `toolResultOnly` |
| block array: `tool_use` named `TodoWrite` with no metadata field | `⟨tool TodoWrite⟩` | — |
| block array: `tool_use` with no metadata field and one `tool_result` | `⟨tool TodoWrite⟩` and the marker, on two lines | — |
| block array: `tool_use` named `Read` with `file_path` set | `⟨tool Read file_path=…⟩` | — |
| block array: `text` block and `tool_result` | text and marker, unchanged | — |
| plain string equal to `⟨tool_result ok⟩` | the string, unchanged | — |
| block array: whitespace-only `text` block only | none | `noIndexableText` |

#### Scenario: A plain-string prompt that looks like a marker is kept

- **WHEN** a `type: user` record's `message.content` is the plain string `⟨tool_result ok⟩`
- **THEN** the record produces one chunk with that text and nothing is counted under `toolResultOnly`
