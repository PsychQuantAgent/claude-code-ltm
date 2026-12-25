## ADDED Requirements

### Requirement: ltm query can widen to subagents and limit its time

`ltm query` SHALL accept `--include-subagents`, which adds the transcripts stored under `subagents` directories of the projects in scope, and `--max-seconds <N>` with N an integer of at least 1, which gives the search a deadline. Without `--max-seconds` the search SHALL run to completion. What was searched, what was left out, and whether the deadline cut the search short SHALL be printed on standard error in every output mode, so that `--json` standard output remains a bare array. `--max-seconds` SHALL be refused together with `--compare`, because an interleaved record of a partial search would not say what it is a record of.

#### Scenario: Coverage goes to standard error

- **WHEN** `ltm query <text> --json` runs in a project with subagent transcripts
- **THEN** standard output is a JSON array and standard error names the subagent transcripts that were not searched and the option that adds them

##### Example: A term that only a subagent used

- **GIVEN** a project whose only turn containing `zebra` is in a subagent transcript
- **WHEN** `ltm query zebra --json` runs, and then `ltm query zebra --json --include-subagents`
- **THEN** the first prints an empty array and names `--include-subagents` on standard error, and the second prints one hit

#### Scenario: An invalid time limit is refused

- **WHEN** `--max-seconds 0` or `--max-seconds abc` is given
- **THEN** the command exits non-zero naming the option, and runs no search

##### Example: Zero seconds

- **GIVEN** the command `ltm query zebra --all-projects --max-seconds 0`
- **WHEN** it runs
- **THEN** it exits with status 2 and standard error contains `--max-seconds`

### Requirement: ltm build is retired with an explanation

`ltm build`, with any arguments, SHALL do nothing except print on standard error that building is no longer needed and that `ltm query` reads the transcripts directly, and SHALL exit with the usage-error status so that a script that still calls it notices.

#### Scenario: An old script calls ltm build

- **WHEN** `ltm build --full` runs
- **THEN** it exits with status 2, names `ltm query`, and creates no file

##### Example: Build with an old option

- **GIVEN** an empty ltm home
- **WHEN** `ltm build --full` runs
- **THEN** the exit status is 2, standard error contains `ltm query`, and the ltm home is still empty

### Requirement: A leftover derived index is pointed out and never deleted

When the directory of the former index exists and contains `index.sqlite3` or `vectors.bin`, `ltm query` SHALL print one line on standard error, and the MCP server SHALL add one line to the first answer of its process, saying that the directory is no longer used, that it holds conversation text, and that it can be deleted. ltm SHALL NOT delete it, open it, or read its content.

#### Scenario: The leftover is named once and left alone

- **WHEN** a query runs while the former index exists
- **THEN** the line names the directory, and the directory is unchanged afterwards

##### Example: An index from version 0.6

- **GIVEN** an ltm home with `derived/index.sqlite3`
- **WHEN** `ltm query zebra` runs
- **THEN** standard error names the `derived` directory, and `derived/index.sqlite3` still exists with the same bytes

## MODIFIED Requirements

### Requirement: ltm query prints pointered hits in human and JSON forms

`ltm query <text>` SHALL print up to k (default 20) hits. Human-readable output SHALL show rank, project, timestamp, matched terms, passage, and the pointer. With `--json`, output SHALL be a JSON array whose objects each carry `project`, `sessions`, `sources`, `uuid`, `timestamp`, `role`, `snippet`, `snippetTruncated`, `matchedTerms`, `repeats`, `score`, and `band`; when a reordering strategy is active each object SHALL additionally carry the seam's displacement and reason fields; when event recording produced a presentation identifier for that hit, the object SHALL additionally carry a `presentation` field containing that identifier.

`snippet` SHALL be the verbatim passage defined by the `retrieval` capability, `snippetTruncated` SHALL say whether text was left out before or after it, `sources` SHALL hold the paths of the transcripts that contain the turn relative to the corpus root, and `repeats` SHALL be the number of other turns found with the same text. When the passage comes from a tool call, the object SHALL also carry `snippetSource`, the tool name and the field.

When standard output is a terminal, characters that a terminal acts on (C0 and C1 controls other than tab and line feed, and bidirectional controls) SHALL be shown as `<U+XXXX>` and standard error SHALL say so; output to a pipe or a file SHALL keep them.

Both forms SHALL surface the hit's full session set as defined by the `retrieval` capability. When the hit has exactly one holding session, the pointer line SHALL use the singular label; when it has more than one, the line SHALL name every holding session under a plural label. The `sessions` array SHALL be present unconditionally with at least one element.

#### Scenario: JSON output is machine-complete

- **WHEN** `ltm query "fixture phrase" --json` returns 3 hits
- **THEN** the output parses as a JSON array of 3 objects and every object contains non-empty `project`, `uuid`, `timestamp` fields, non-empty `sessions` and `sources` arrays, and `snippet`, `score`, `band` — and no object carries a singular `sessionId` field

##### Example: Fields of one hit

- **GIVEN** a turn `the zebra decision` in `P/S1.jsonl`
- **WHEN** `ltm query zebra --json` returns it
- **THEN** its object has `snippet` `the zebra decision`, `snippetTruncated` false, `matchedTerms` `["zebra"]`, `sources` `["P/S1.jsonl"]`, `sessions` `["S1"]`, `repeats` 0 and `band` 0

#### Scenario: JSON output exposes the presentation identifier when events were recorded

- **WHEN** `ltm query "fixture phrase" --json --record` returns hits and successfully writes events
- **THEN** every object in the output array carries a `presentation` field, and running the same query without `--record` produces objects with no `presentation` field

#### Scenario: Human-readable output names every source only when there is more than one

- **GIVEN** a corpus where one turn is held by two session files and another turn is held by exactly one
- **WHEN** `ltm query` prints both hits in human-readable form
- **THEN** the single-source hit's pointer line uses the singular label, and the multi-source hit's pointer line names both session identifiers under a plural label

### Requirement: ltm query can exclude the caller's own session

`ltm query` SHALL accept `--exclude-session <id>`. The transcripts of that session, including those of its subagents, SHALL NOT be searched, and a record that carries that session identifier in another file SHALL NOT count as an occurrence. A turn that another session also contains SHALL still be found there, with the sessions of the files that were searched. An excluded turn SHALL NOT consume a result slot: with `--k`, up to k results come from the remaining turns.

#### Scenario: A turn held only by the excluded session is dropped

- **WHEN** a turn's only session is `S` and `--exclude-session S` is given
- **THEN** the turn does not appear in the output

##### Example: Exclusion leaves the slots to others

- **GIVEN** the two best turns only in session `S` and three further turns in other sessions
- **WHEN** `ltm query zebra --k 2 --exclude-session S` runs
- **THEN** the output contains two hits, both from the further turns, in their ranked order

#### Scenario: A resume copy in another session keeps the turn

- **WHEN** a turn is held by the sessions `S` and `T` and `--exclude-session S` is given
- **THEN** the turn appears with `sessions` `{T}`

##### Example: The copy that remains

- **GIVEN** turn `t-1` in `S.jsonl` and in `T.jsonl`
- **WHEN** `ltm query zebra --json --exclude-session S` runs
- **THEN** one hit is printed and its `sessions` is `["T"]`

### Requirement: Roots are containment-checked before anything is created

The memory root the CLI resolves SHALL be checked for containment against every corpus root in use **before** any directory or file is created under it. A root that resolves inside a corpus root SHALL be refused with a non-zero exit naming the offending path.

The check SHALL be bound to the corpus root actually in use, not to a fixed default. The CLI and its tests SHALL construct the service through the same code path, parameterised by roots.

#### Scenario: Memory root inside the corpus is refused before creation

- **WHEN** the memory root resolves inside a corpus root and `ltm query --record` runs
- **THEN** the command exits non-zero naming the path, and no directory has been created under the corpus root

##### Example: A memory root inside an overridden corpus

- **GIVEN** a corpus root overridden to a directory `D` and the memory root set to `D/memory`
- **WHEN** `ltm query zebra --record --all-projects` runs
- **THEN** it exits non-zero naming the path, and `D/memory` does not exist

### Requirement: A command exists to inspect and repair the event store

`ltm memory` SHALL report, per event store file, how many records are readable and the file line numbers of those that are not, separating records that failed canonical decoding from records written under a superseded anchor rule. It SHALL print no record content — line numbers and counts only — because the store's privacy constraint is that nothing outside it ever carries record text.

With `--prune` it SHALL copy the file to a backup before changing it, then drop exactly the unreadable records and report how many were kept and how many dropped. Without `--prune` it SHALL NOT write.

The command's root SHALL be validated against the read-only corpus before any write, the same way the service validates it. A repair command that can write inside the corpus violates the corpus's read-only invariant with the one operation the invariant exists to prevent.

This command exists because the refusal of an outdated anchor rule needs a way out: it fires for every user who recorded events before the rule changed, and a refusal without a remedy would lock the history for good.

#### Scenario: Inspection does not write

- **WHEN** `ltm memory` runs without `--prune` on a store containing unreadable records
- **THEN** it reports their line numbers and the file is unchanged

#### Scenario: Repair backs up first

- **WHEN** `ltm memory --prune` runs on a store containing unreadable records
- **THEN** a backup copy exists before the store is modified, and the command reports the kept and dropped counts

#### Scenario: The repair command refuses a root inside the corpus

- **GIVEN** the memory root resolves inside the read-only corpus
- **WHEN** `ltm memory --prune` runs
- **THEN** it exits non-zero naming the path, and writes nothing

## REMOVED Requirements

### Requirement: ltm build constructs the derivative and writes nowhere else

**Reason**: There is nothing to build.
**Migration**: Remove `ltm build` from scripts. The command explains itself.

### Requirement: Failure messages name their remediation

**Reason**: It covered failures caused by the state of the index.
**Migration**: None.

### Requirement: ltm query can bound the pre-query merge and reports the shortfall

**Reason**: No merge runs before a query.
**Migration**: `--max-seconds` limits the search itself.

### Requirement: ltm query offers a marker-wrapped recall format sized for hook injection

**Reason**: Its only caller was the recall hook, which no longer queries.
**Migration**: `ltm query --json` for programs, `ltm_query` for models.

### Requirement: ltm build can audit the index against its derived counts

**Reason**: There is no index to audit.
**Migration**: None.

### Requirement: An index built under a superseded anchor format is refused

**Reason**: Anchors are computed from the transcripts at query time.
**Migration**: None. The event store still refuses records written under a superseded rule.

### Requirement: The MCP ltm_query call bounds its pre-query merge by default and reports the shortfall

**Reason**: No merge runs before a query.
**Migration**: `mcp-query-tool`, "A call ends within its time limit or when it is cancelled". `LTM_MCP_SEARCH_SECONDS` replaces `LTM_MCP_REFRESH_SECONDS`.
