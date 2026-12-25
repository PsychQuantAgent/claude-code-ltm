# retrieval Specification

## Purpose

TBD - created by archiving change 'retrieval-engine-and-cli'. Update Purpose after archive.

## Requirements

### Requirement: Every result carries the four-field pointer

Every retrieval result surfaced to any consumer SHALL carry `(project, sessions, uuid, timestamp)`, where `sessions` is the **set** of session identifiers of every searched file that contains the turn. A result that cannot be attributed to a pointer tuple SHALL be dropped, not emitted partially.

The session component is a set rather than a single value because resuming a session copies its turns into a new file, so one turn is routinely held by several files, and no principled rule picks one of them. No consumer SHALL treat any element of the set as a representative; the order of its elements is for display only.

The set SHALL be present on every result, including results held by exactly one file. Each result SHALL also carry the paths of those files relative to the corpus root, because the transcript of a subagent is not named after its session.

#### Scenario: Pointer fields are present on all hits

- **WHEN** any query returns k results through the facade
- **THEN** each of the k results exposes a non-empty `project`, `uuid` and `timestamp`, a `sessions` set with at least one non-empty entry, and at least one file path

##### Example: A subagent turn points at its own file

- **GIVEN** a turn in `P/S1/subagents/agent-1.jsonl` whose records carry the session `S1`
- **WHEN** a query that includes subagents returns it
- **THEN** its `sessions` is `{S1}` and its file path is `P/S1/subagents/agent-1.jsonl`

#### Scenario: A hit for a resume-duplicated turn reports every holding source

- **GIVEN** a corpus where one turn is held by two session files with identical content and identical message timestamps
- **WHEN** a query retrieves that turn
- **THEN** the returned result's set contains both session identifiers

##### Example: One turn, two sessions

- **GIVEN** turn `t-1` in `s-A.jsonl` under session `s-A` and in `s-B.jsonl` under session `s-B`
- **WHEN** a query matches it
- **THEN** one result is returned and its `sessions` is `{s-A, s-B}`

---
### Requirement: Strategy application goes through the MemoryStrategy seam with archival as default

Retrieval SHALL hand its candidates to a `MemoryStrategy` for final ordering and SHALL NOT reorder outside that seam. When no strategy is named, the archival strategy (no reordering) SHALL be applied. Strategy outputs SHALL preserve the seam's contract: results carry displacement and reason as defined by the memory-strategy capability.

The order retrieval hands to the seam SHALL be band-major, and the selection of the top k SHALL follow the same order as presentation. That ordering is what retrieval produces, not a reordering applied to it: the seam requires candidates to arrive with bands in non-decreasing order.

#### Scenario: Default query order is pure retrieval order

- **WHEN** a query runs without a named strategy
- **THEN** the emitted order equals the order retrieval produced, candidate for candidate, and every result reports zero displacement

##### Example: Three bands stay in order

- **GIVEN** turns that contain three, two and one of the query's three terms
- **WHEN** the query runs without a named strategy
- **THEN** their bands are 0, 1 and 2 in that order and every displacement is 0

#### Scenario: Presentation and truncation use one order

- **GIVEN** a corpus with more matching turns than k
- **WHEN** a query runs
- **THEN** the returned k are the first k of the band-major order

##### Example: A limit of one keeps the best band

- **GIVEN** an old turn with both terms and a new turn with one term
- **WHEN** the query runs with a limit of 1
- **THEN** the old turn is returned

---
### Requirement: Query scope defaults to one project and widens only explicitly

A query SHALL be scoped to the conversation transcripts of a single project by default. Transcripts of subagents, which Claude Code stores in a directory named `subagents`, SHALL be searched only when the caller asks for them, and other projects only when the caller asks for all projects. When no default project can be determined, the query SHALL fail asking for an explicit scope rather than silently widening. Claude Code cuts a long directory name and appends a hash; the project of such a directory SHALL be identified by the working directory recorded in its transcripts, never by the shared beginning of the name alone. A query that finds little SHALL NOT widen by itself.

#### Scenario: Ambiguous scope refuses instead of widening

- **WHEN** a query arrives with no project argument and no unambiguous default project
- **THEN** the query fails instructing the caller to name a project or explicitly request all projects, and no cross-project results are returned

##### Example: A directory without transcripts

- **GIVEN** a working directory that maps to no project
- **WHEN** a query arrives without a scope
- **THEN** it fails and the message names the option for all projects

#### Scenario: Subagent transcripts are a separate choice

- **WHEN** the only match is in a subagent transcript and the caller did not ask for subagents
- **THEN** the query returns no result and the report names the subagent transcripts it left out

##### Example: The same query with and without subagents

- **GIVEN** a term that occurs only in `P/S1/subagents/agent-1.jsonl`
- **WHEN** the query runs in the default scope and again including subagents
- **THEN** the first returns nothing and the second returns the turn

---
### Requirement: A reordering strategy produces a different order from a non-reordering one when history exists

Given a candidate list with more than one candidate in some band, and a projection containing recorded events for at least one of those candidates, invoking a reordering strategy SHALL produce an ordering that differs from the archival strategy's ordering, and SHALL report a non-zero displacement for at least one result.

This requirement exists because the previous implementation satisfied every strategy-seam requirement individually while making the seam incapable of any effect. It SHALL be verified end to end through the query facade, not against the strategy type in isolation: the defect it guards against lived in how candidates were constructed, which a test of the strategy alone cannot see.

#### Scenario: A used candidate is promoted within its band

- **GIVEN** two candidates in the same band, one with recorded `cited` events and one with none
- **WHEN** the query runs with a reordering strategy and again with the archival strategy
- **THEN** the two orderings differ, and the candidate with citations reports non-zero displacement in the reordering run

---
### Requirement: A query reads the transcripts directly and stores nothing

A query SHALL answer from the transcript files under the corpus root as they are when it runs. It SHALL NOT require a prior build and SHALL NOT read or write any index, cache, or other copy of conversation content. Apart from the event and presentation stores under the memory root, which a query writes only when recording is requested, a query SHALL create or modify no file. That includes a query whose strategy reads the usage history: while no history exists it SHALL create neither the directory nor a key for it.

#### Scenario: The first query needs no preparation

- **WHEN** a query runs on a machine where no ltm directory exists
- **THEN** it returns the matching turns, and no ltm directory exists afterwards

##### Example: Nothing is left behind

- **GIVEN** a corpus with one turn whose text is `the flock decision`, and an empty home for ltm
- **WHEN** the query `flock` runs twice
- **THEN** both runs return that turn, and the corpus and the ltm home contain exactly the files they contained before

---
### Requirement: The corpus is opened for reading only

Retrieval SHALL open files under the corpus root for reading only, and no code path in retrieval, the CLI, or the MCP tool SHALL create, modify, or delete a file under it. Whether a path lies inside the corpus SHALL be decided by the inode-identity guard of `CorpusLocation`, not by comparing strings.

#### Scenario: A query leaves the corpus untouched

- **WHEN** a query with recording enabled runs over a fixture corpus
- **THEN** every file and directory of the corpus has the same content and the same modification time as before

##### Example: Recording writes only under the memory root

- **GIVEN** a corpus with two matching turns and a memory root outside it
- **WHEN** a query with recording enabled returns both turns
- **THEN** two `shown` events exist under the memory root and the corpus tree is byte-identical

---
### Requirement: A query is a set of at most eight literal terms

The query text SHALL be split into terms on white space; text inside a pair of double quotes SHALL form one term including its white space. A term SHALL match by literal occurrence. ASCII letters SHALL match regardless of case. A term that contains Han characters SHALL also match its traditional and its simplified form, as the conversion tables of the operating system give them. Other variants of a character are different terms: `台灣` does not match `臺灣`, and the tool description SHALL say so. A term SHALL count as a repeat only when every form it matches is a form another term matches as well; two terms that merely share one form SHALL both be searched. A query with no term, with more than eight, or with a term longer than 200 characters SHALL be refused with a message that names the reason; terms SHALL NOT be dropped silently.

#### Scenario: Terms are literal and independent

- **WHEN** a query holds several terms
- **THEN** a turn matches when it contains at least one of them, wherever it occurs in the text

##### Example: How a query is read

| Query | Terms |
| ----- | ----- |
| `flock inode` | `flock`, `inode` |
| `"write lock" flock` | `write lock`, `flock` |
| `Flock flock` | `Flock` |
| `檢索` | `檢索`, which also matches `检索` |

#### Scenario: Two spellings that share one form are both searched

- **WHEN** a query holds two terms whose simplified forms are the same but whose traditional forms differ
- **THEN** turns written in either traditional form are found

##### Example: Two ways to write Taiwan

- **GIVEN** the turns `臺灣的資料`, `台灣的資料庫` and `台湾`
- **WHEN** the query `台灣 臺灣` runs, and then `臺灣 台灣`
- **THEN** each returns all three turns

#### Scenario: Too many terms are refused

- **WHEN** a query holds nine different terms
- **THEN** the query fails with a message that names the limit of eight and the number received

##### Example: Nine terms

- **GIVEN** the query `a1 a2 a3 a4 a5 a6 a7 a8 a9`
- **WHEN** it runs
- **THEN** it fails, the message contains `8` and `9`, and no result is returned

---
### Requirement: Only conversation text and tool-call metadata can match

A result SHALL come only from a record whose top-level `type` is `user` or `assistant` and which carries a `uuid`, a `sessionId` and a `timestamp`. Its searchable text SHALL be the message string, or the `text` blocks plus, for each `tool_use` block, the tool name and the fields `command`, `file_path`, `path`, `pattern`, `query`, `url` and `description`, each cut at 200 characters. Attachments, which include all text injected by hooks, thinking blocks, tool results and the bodies of written files SHALL NOT match. A turn whose only content is tool results SHALL NOT be a result. A `tool_use` block that calls `ltm_query` SHALL contribute no searchable text. The labels ltm adds when it renders tool metadata SHALL NOT match. A record whose text holds half of a UTF-16 surrogate pair as an escape sequence, which JavaScript writes when it cuts a string inside an emoji, SHALL be read with U+FFFD in its place.

#### Scenario: Text outside the conversation does not match

- **WHEN** a term occurs only in a hook attachment, in a tool result, in the body of a written file, or in the arguments of an earlier `ltm_query` call
- **THEN** the query returns no result for it

##### Example: Which records match the term zebra

| Record | Matches |
| ------ | ------- |
| user message string `about zebra` | yes |
| assistant `text` block `the Zebra rule` | yes |
| assistant `tool_use` Bash with `command` `grep zebra` | yes |
| assistant `tool_use` Write with `content` `zebra` | no |
| user record holding only a `tool_result` `zebra` | no |
| `attachment` record with hook text `zebra` | no |
| assistant `tool_use` `mcp__ltm__ltm_query` with `query` `zebra` | no |

#### Scenario: A half-written last line is ignored

- **WHEN** a transcript ends in an incomplete line because its session is still writing
- **THEN** the complete lines are searched and the incomplete one is neither a result nor reported as damage

##### Example: An unterminated record

- **GIVEN** a transcript with one complete turn containing `zebra` followed by the bytes `{"type":"user","message":{"content":"zebra`
- **WHEN** the query `zebra` runs
- **THEN** exactly one result is returned and the report counts no damaged line

---
### Requirement: The relevance band is the number of query terms a turn lacks

The band of a result SHALL be the number of query terms minus the number of distinct terms its text contains, so band 0 holds the turns that contain every term. Its base score SHALL be the sum of `ln(M / df)` over the terms it contains, where `df` is the number of lines in the searched files whose raw text contains the term and `M` the number of lines that contain at least one term. Results SHALL be ordered by band, then by base score, highest first, then by timestamp, newest first, then by turn identifier, project, and place in the files. Neither rule takes a configured parameter.

#### Scenario: More terms outrank rarer terms, and rarer terms outrank newer turns

- **WHEN** results differ in the number of terms, the rarity of the terms, and the time
- **THEN** the number of terms decides first, rarity second, and time last

##### Example: Order for the query flock inode

| Turn | Text contains | Timestamp | Position |
| ---- | ------------- | --------- | -------- |
| A | `flock`, `inode` | day 1 | 1 |
| B | `inode` (1 other line has it) | day 2 | 2 |
| C | `flock` (3 other lines have it) | day 9 | 3 |
| D | `flock` | day 8 | 4 |
| E | `flock` | day 7 | 5 |

---
### Requirement: The bounded selection returns what ranking every match would return

The memory a search uses to choose its results SHALL NOT grow with the number of matching turns or with the size of the corpus, apart from the buffer that holds the longest line. The results SHALL be the same as if every matching turn had been collected and ranked, for any number of worker threads.

#### Scenario: Selection agrees with an exhaustive ranking

- **WHEN** the same query runs over the same corpus with the bounded selection and with an implementation that decodes and ranks every record
- **THEN** both return the same turns in the same order with the same bands and scores

##### Example: Randomized corpora

- **GIVEN** 200 corpora generated from a fixed seed, with resumed copies, repeated texts, equal timestamps and between one and four terms
- **WHEN** each is searched with limits 1, 3 and 10 and with one and four workers
- **THEN** every result list equals the exhaustive one

---
### Requirement: Returned text is a verbatim passage whose cuts are marked

The text returned with a result SHALL be one contiguous passage of the searchable text of its turn, character for character, chosen so that it contains as many different matched terms as fit. It SHALL be at most 600 characters. The result SHALL say whether text before or after the passage was left out, and SHALL list the terms its turn matched. The name of a tool is not text left out of a passage taken from a field of the same call; next to any other passage it is. Text output MAY show every kind of line break as one kind, because it has to start each line with its own prefix; the JSON output SHALL keep the characters of the transcript.

#### Scenario: A long turn is cut around its matches

- **WHEN** a matching turn is longer than the passage limit
- **THEN** the passage contains a matched term, occurs verbatim in the turn, and is marked as cut on each side where text was left out

##### Example: A term in the middle

- **GIVEN** a turn of 5,000 characters `x` with `flock` at character 2,500
- **WHEN** the query `flock` runs
- **THEN** the passage has at most 600 characters, contains `flock`, is a substring of the turn, and is marked as cut on both sides

---
### Requirement: Copies and repeated text take one result slot

A turn that several searched files contain SHALL be one result carrying the session identifiers and the paths of all of them, also when the files lie under different projects; its `project` is then the first of them by name. A file that is reached through more than one path SHALL be searched and counted once. Turns of any project in scope that match the same terms and whose text is identical apart from white space SHALL be one result, the newest of them, with the number of others found; the number SHALL be presented as a lower bound, and MAY differ between runs of the same query. A turn whose searchable text does not show all of a tool call, because a field was cut or a field outside the seven exists, SHALL NOT be merged with another turn: equal excerpts do not make equal calls.

#### Scenario: A template does not fill the result list

- **WHEN** a skill body containing the term occurs once in each of many sessions and one other turn contains the term
- **THEN** the skill body takes one slot and the other turn is in the results

##### Example: Thirty copies and one decision

- **GIVEN** 30 turns with the identical text `Base directory zebra` and one older turn `we chose zebra`
- **WHEN** the query `zebra` runs with a limit of 2
- **THEN** the results are the newest copy, reported with at least 29 others, and `we chose zebra`

---
### Requirement: A search stops at its deadline and says how far it got

When a deadline is given, the search SHALL stop reading soon after it passes and SHALL return the results found so far. Files SHALL be searched in order of modification time, newest first. The report SHALL then state that the search is incomplete, how many files were not finished and their size, and a time after which every file changed in scope was searched. An answer without results from such a search SHALL NOT say that nothing matches. Without a deadline the search SHALL read every file in scope. The same deadline SHALL bound the reading of the transcripts that the usage history points at, and an answer whose history was not read to the end SHALL say so.

#### Scenario: An expired deadline yields a partial answer

- **WHEN** the deadline passes while files remain
- **THEN** the results found so far are returned, and the report names the files that remain

##### Example: Time for the newest file only

- **GIVEN** three transcripts modified on day 1, day 2 and day 3, each with a turn containing `zebra`, and a clock that expires after the first block
- **WHEN** the query `zebra` runs with one worker
- **THEN** the result is the turn of day 3, and the report says 2 files remain and that everything modified after day 2 was searched

---
### Requirement: The report states what was searched and what was not

Every search SHALL report the number and size of the files it searched and the parts of the corpus it left out: subagent transcripts of the projects in scope with their number and size, other projects with their number, sessions excluded by the caller, and files or directories that could not be read. A file that could not be read SHALL NOT be counted as searched, and an excluded session that has no transcript in scope SHALL NOT be reported as excluded. When a match cannot be returned because its file was deleted or rewritten during the search, the file SHALL be reported as unreadable and the next match SHALL take its place. When more turns match than the limit allows, the report SHALL say that there are more. The report SHALL name the corpus root, because the file paths of the results are relative to it.

A line that contains a term but whose brackets or strings are broken, and a record with a term in its conversation text but without the pointer fields, SHALL be counted in the report whatever the limit. Other damage is seen only when a line is parsed, so the report SHALL present both numbers as lower bounds. A search SHALL NOT treat an unreadable directory as an empty one. A project directory that is a symbolic link SHALL be searched like any other, and reported as unreadable when its target cannot be reached. Inside a project a link to a directory SHALL NOT be followed; the project SHALL then be reported as not completely read, as it SHALL when a link leads nowhere. The one exception is a link named `memory`, where Claude Code keeps notes and no transcripts.

#### Scenario: Left-out parts are named

- **WHEN** a query runs in its default scope
- **THEN** the report names the subagent transcripts of the project and the number of other projects

##### Example: One project out of three

- **GIVEN** three projects, the current one with 2 conversation files and 3 subagent files
- **WHEN** a default query runs
- **THEN** the report says 2 files searched, 3 subagent files not searched, and 2 other projects not searched

#### Scenario: More matches than the limit

- **WHEN** more turns match than the limit allows
- **THEN** the report says that others were left out and names the option that raises the limit

##### Example: Four matches

- **GIVEN** four turns that contain `zebra`
- **WHEN** the query runs with a limit of 3, and then with a limit of 4
- **THEN** the first report says that there are more matches and the second does not

#### Scenario: A file disappears during the search

- **WHEN** the file of the best match is deleted after it was scanned and before its text is read back
- **THEN** the next match is returned and the report names the deleted file

##### Example: The newest of two files

- **GIVEN** a match in `P/S9.jsonl` from day 9 and one in `P/S1.jsonl` from day 1, and a limit of 1
- **WHEN** `P/S9.jsonl` is deleted while `P/S1.jsonl` is being read
- **THEN** the result is the turn of `P/S1.jsonl` and the report lists `P/S9.jsonl` as unreadable

#### Scenario: An unreadable directory is reported

- **WHEN** a directory of the project in scope cannot be listed
- **THEN** the search answers from the other files and the report names the project as unreadable

##### Example: A directory without permission

- **GIVEN** a project with one readable transcript and a subdirectory with permissions 000
- **WHEN** a query runs
- **THEN** the turn of the readable transcript is returned and the report lists the project as unreadable
