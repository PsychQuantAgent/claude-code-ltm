## MODIFIED Requirements

### Requirement: Anchor addresses corpus text by content, not by index identity

An anchor SHALL identify a region of the read-only corpus by the tuple (source fingerprint, turn identifier, normalized content hash, span offsets). The normalized content hash SHALL cover the normalized text of the addressed span only, and SHALL NOT incorporate the author role or the message timestamp. An anchor SHALL NOT reference anything that only a retrieval run or the layout of the files defines, such as a rank, the way a text was cut, a line number, or a file path.

The source fingerprint SHALL be derived from a property of the corpus that does not change when the same turn is observed again through a different session file. It SHALL NOT be the session identifier: a resumed or forked session copies a turn into a new file under a new session identifier, and an anchor built on that identifier stops resolving the moment a user resumes. The session identifier remains available as navigation metadata on the retrieval result; it is not part of what makes a turn that turn.

The criterion for every component of the tuple is the same and is stated as a property rather than as a list of forbidden identifiers: **a component MUST NOT be a value that changes while the addressed text stays the same**. An earlier form of this requirement named the identifiers an index produces; that phrasing admitted the session identifier, which no index produces and which changes anyway.

#### Scenario: Anchor does not depend on how the text was cut

- **WHEN** a later version cuts texts into passages differently
- **THEN** every previously recorded anchor dereferences to the same text as before

##### Example: Two ways to cut one text

- **GIVEN** an anchor recorded for one of the 400-character pieces of a text, cut with 40 characters of overlap
- **WHEN** the text is cut into 250-character pieces without overlap
- **THEN** dereferencing that anchor returns the identical span text and reports a matching content hash

#### Scenario: Anchor survives a session resume

- **GIVEN** a turn recorded in one session file, with usage events anchored to it
- **WHEN** the session is resumed and the same turn appears in a second session file under a different session identifier
- **THEN** the previously recorded anchor still dereferences to that turn, and the projection counts its events

##### Example: One turn observed through two session files

- **GIVEN** a turn whose identifier is `t-1` with text `"the tokenizer decision"`, first observed in session `s-A` and later copied into session `s-B` by a resume
- **WHEN** an event recorded while only `s-A` existed is projected after `s-B` exists
- **THEN** the anchor resolves and the event contributes to that turn's statistics, rather than being reported as an orphan whose turn is missing

#### Scenario: Altered source text dereferences as orphaned

- **WHEN** an anchor is dereferenced and the normalized text at the addressed location hashes to a value other than the stored hash
- **THEN** the dereference returns an orphaned result naming the mismatch, and does not return the text found at that location

### Requirement: Event records carry pointers and statistics only

An event SHALL consist of an event kind, an anchor, a timestamp, a generation identifier naming the version of the retrieval rule that produced the result, a ranking policy identifier naming the strategy in force (or the reserved value described below when no single strategy was in force), and an optional presentation identifier naming the presentation the interaction originated in. A pin event SHALL additionally carry an opaque note reference generated as a random identifier. No event field SHALL contain corpus text, query text, or pin note text. A note reference SHALL NOT be derived from note content by hashing or by any other content-dependent function, and neither SHALL a presentation identifier.

**The ranking policy identifier has one reserved value, `interleaved`, and it names the absence of a single strategy rather than a strategy.** An interleaved comparison presents one ordering drawn from two strategies, so no single strategy was in force for it; the per-position attribution lives in the presentation record, not in the event. Writing either strategy's identifier onto those events would be a false statement about provenance, and writing nothing would make the events indistinguishable from single-strategy ones. The reserved value SHALL NOT appear among the identifiers a strategy can be constructed from — a reader who takes it for a strategy name and asks the registry for it gets nothing back, and the point of reserving it is that this mistake is refused rather than answered with silence (#36).

The presentation identifier SHALL be absent for interactions that did not originate in a presented result list. It exists because attribution is otherwise ambiguous: one anchor appears across many presentations, so the anchor and generation together cannot determine which presentation an interaction belongs to, and therefore cannot determine which strategy earns the credit.

#### Scenario: Presentation identifier is content-independent

- **WHEN** two presentations are recorded for the same query and the same candidate list
- **THEN** the two presentations carry different identifiers, and neither identifier is derived from the query or from any candidate text

#### Scenario: Serialized event store contains no verbatim content

- **WHEN** an event store populated from a fixture session is serialized in full
- **THEN** the serialized output contains none of the fixture corpus strings, and every byte is ASCII

  (The fixture query string and note string are deliberately not asserted against. No parameter of the store accepts them, so searching the output for a string that was never supplied is a vacuous assertion. Their absence is established by the type-level constraints and the canonical-bytes requirement above.)

#### Scenario: Pin note reference is content-independent

- **WHEN** two pin events are recorded for the same anchor with identical note text
- **THEN** the two events carry different note references

#### Scenario: Events and their presentation agree on the generation

- **WHEN** a query with recording enabled writes events
- **THEN** each event carries the generation identifier of the retrieval rule in force

##### Example: The generation of a recorded query

- **GIVEN** a corpus with one matching turn
- **WHEN** the query runs with recording enabled
- **THEN** the event's generation is `direct-search-1`

