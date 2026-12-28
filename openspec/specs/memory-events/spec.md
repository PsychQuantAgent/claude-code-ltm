# memory-events Specification

## Purpose

Append-only canonical record of retrieval interactions, addressed by stable anchors, storing pointers and statistics only.

## Requirements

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

---
### Requirement: A canonical line is exactly the canonical encoding of its value

Reading a line from the canonical store SHALL decode it, re-encode the decoded value with the same encoder the writer uses, and reject the line unless the result is byte-for-byte identical to the bytes read. Rejection SHALL name the line number so the record can be located and repaired.

This is the operative form of "the store contains nothing the schema does not define". Field-level shape constraints are a second layer, not the criterion: they cannot see what the decoder discards. Four successive attempts to state the constraint as a list of field shapes each missed a case found later — nested unknown keys, extra array elements, duplicated keys — and two of those are unreachable by any field-level check, one because the decoder involved belongs to the standard library and one because the offending key is in the declared set.

A line consisting of zero bytes SHALL be skipped without being treated as a record or as corruption; it carries nothing.

#### Scenario: A line carrying anything the encoder would not produce is rejected

- **WHEN** a stored line differs from the canonical encoding of the value it decodes to — by an unknown key at any object node, an extra element at any array node, a duplicated key, an escape form, key ordering, or whitespace
- **THEN** reading rejects that line and names its line number

#### Scenario: The salvage path survives one rejected line

- **GIVEN** a store whose second line is not canonical
- **WHEN** the store is read in salvage mode
- **THEN** the first line is returned and the second is listed as corrupt

---
### Requirement: Identifiers, hashes and spans have type-level shape constraints

Every value that reaches a canonical record SHALL be constrained in its own type, at construction and at decoding: opaque identifiers to a fixed ASCII character set with a length ceiling; note and presentation references to a random-identifier storage type that admits no free text; content hashes to lowercase hexadecimal of fixed length, excluding the digest of the empty string; spans to a non-empty, non-negative, non-inverted pair of integers validated before the range is constructed.

This layer cannot be the criterion — it sees only what the decoder kept — but without it the byte-level check is the sole line of defence and every malformed value reaches business logic before being noticed.

#### Scenario: A free-text value is rejected at every string-valued field

- **WHEN** each string leaf of an encoded event is replaced in turn with free text
- **THEN** decoding fails for every one of them

#### Scenario: An anchor cannot bind to nothing

- **WHEN** a content hash equal to the digest of the empty string would be stored
- **THEN** it is rejected, because such an anchor resolves against any text

#### Scenario: Dereferencing text that normalizes to nothing reports an orphan

- **GIVEN** a stored anchor whose corpus text has since been edited to whitespace only
- **WHEN** the anchor is dereferenced
- **THEN** the result is an orphan, not a crash

---
### Requirement: The event store refuses to write inside the read-only corpus

Constructing a store SHALL fail when its path resolves inside the read-only corpus, where "inside" is decided by filesystem identity of the containing directories rather than by path spelling, so that an alternate absolute path to the same directory is recognised. Construction SHALL also fail when the containing directory is group- or world-writable without the sticky bit. Appending SHALL create the file owner-readable only, SHALL refuse a target that is not a regular file, and no read or write operation SHALL block indefinitely.

#### Scenario: An alternate path to the corpus is refused

- **GIVEN** a second absolute path that resolves to the same directory as the corpus root
- **WHEN** a store is constructed under it
- **THEN** construction fails

#### Scenario: A non-regular file is refused without hanging

- **GIVEN** a path naming a FIFO
- **WHEN** an append is attempted, and separately when a read is attempted
- **THEN** each fails promptly rather than blocking

---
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

---
### Requirement: The event kind set is closed

The event kind SHALL be one of exactly five values: `shown`, `opened`, `cited`, `pinned`, `dismissed`. Recording an event whose kind is outside this set SHALL fail rather than being stored.

#### Scenario: Unknown event kind is rejected

- **WHEN** a caller attempts to record an event whose kind is not one of the five defined values
- **THEN** the append fails and no record is added to the store

---
### Requirement: The event store is append-only

The event store SHALL expose append and range-read operations. It SHALL NOT expose an operation that updates or deletes an individual event. An append that cannot be persisted SHALL surface the failure to the caller rather than being dropped.

The store MAY expose exactly one removal operation, and only this one: dropping the records that cannot be read back — those that fail canonical decoding, and those whose anchor was written under a superseded source-fingerprint rule. That operation SHALL NOT accept a caller-supplied list of records to remove; the selection rule lives in the store, so no caller can use it to delete a chosen event. It SHALL perform its own read, its selection, and its write within a single exclusive lock on the same file descriptor, and SHALL NOT replace the file's inode, because the lock other writers take is bound to that inode and replacing it makes their in-flight appends vanish without error.

This exception exists because the refusal it repairs is otherwise terminal. The event log is the only data in this project that cannot be rebuilt from the corpus, and a single unreadable record makes every read of it fail. Without a way out, "refuse rather than reinterpret" would mean "history is locked shut", which is a worse outcome than dropping the records that could not be read in the first place.

#### Scenario: Failed append is surfaced

- **WHEN** an append cannot be persisted
- **THEN** the caller receives an error rather than a silent success

#### Scenario: Range read returns events in recorded order

- **WHEN** five events are appended and then read back over a range covering all of them
- **THEN** the returned sequence preserves the order in which the events were appended

#### Scenario: Unreadable records can be dropped, chosen records cannot

- **WHEN** the store contains one record that fails canonical decoding and one whose anchor uses a superseded rule, alongside readable records
- **THEN** the removal operation drops exactly those two, reports their file line numbers, keeps every readable record, and offers no way to name a different record for removal

#### Scenario: Removal does not replace the file

- **GIVEN** another writer holds the store's exclusive lock
- **WHEN** the removal operation runs
- **THEN** it waits for that lock rather than proceeding, and the file it writes back has the same inode it read

---
### Requirement: Projection derives per-anchor statistics without persisting them

Per-anchor statistics SHALL be computed by a projection function from **three** inputs: the event sequence, an evaluation instant, and a corpus reader. The resulting statistics SHALL NOT be written back into the event store as canonical records. Changing the projection formula SHALL change subsequent results without requiring modification of any stored event.

The corpus reader is not optional. Orphan filtering happens inside projection, and deciding whether an anchor still resolves requires dereferencing it. An earlier wording named only the first two inputs, which made the purity scenario below false of the shipped function: the same events at the same instant yield different statistics against two corpus snapshots that differ in one edited message. Reproducing a projection therefore requires pinning the corpus, not only the events.

#### Scenario: Projection is a pure function of its three inputs

- **WHEN** the same event sequence is projected twice at the same evaluation instant against the same corpus
- **THEN** the two results are equal

#### Scenario: A changed corpus changes the projection

- **GIVEN** an event sequence and an evaluation instant
- **WHEN** the same projection is run against a corpus in which the addressed message has been edited
- **THEN** the affected anchor is reported as orphaned and contributes no strength

#### Scenario: Events for anchors absent from the current index are inert

- **WHEN** the event sequence contains events whose anchors dereference as orphaned
- **THEN** projection completes without error and those anchors contribute nothing to the resulting statistics

---
### Requirement: Only deliberate interactions reinforce

Projection SHALL treat `opened`, `cited`, and `pinned` as reinforcing signals and `dismissed` as a suppressing signal. Projection SHALL NOT treat `shown` as a reinforcing signal. The `shown` kind SHALL remain recordable so that comparison can compute per-presentation rates.

This requirement describes an anchor considered in isolation from its presentation group. Spreading activation (see the `human-like` tier's spec in `memory-strategy`) is an explicit, documented exception at the group level, not a violation of this requirement, and applies only when projection runs with `spreadingActivationFactor > 0`. When it applies: an anchor's own `shown` events never produce reinforcement, but that anchor SHALL receive nonzero reinforcement derived from a *different* anchor's `opened`/`cited`/`pinned` event — provided that source event's own (decay-adjusted) contribution is positive — when both were shown together in the same presentation group, subject to the two exclusions below. Each individual spreading contribution, when its source contribution is positive, SHALL be strictly less than that specific direct-interaction contribution — `spreadingActivationFactor` SHALL be constrained to a value in `[0, 1)`, which guarantees this per-contribution. Neither guarantee holds when the source event's own weight (`openedWeight`/`citedWeight`/`pinnedWeight`) is configured to `0`: the direct contribution itself is then `0`, and there is no positive amount to derive a nonzero, strictly-smaller contribution from — this is an expected consequence of a `0` weight, not a violation. **The per-contribution guarantee, where it applies, is not a bound on an anchor's total accumulated reinforcement**: an anchor co-presented in multiple presentation groups may receive multiple spreading contributions from different source events, and their sum is not bounded by any single direct-interaction contribution. A `dismissed` event SHALL NOT act as a spreading *source*: suppression does not spread to co-presented anchors, and no spreading contribution is derived from a `dismissed` event. Separately and in the other direction, an anchor that was itself the subject of a `dismissed` event SHALL NOT *receive* spreading reinforcement from a co-presented anchor's deliberate event. (These two are distinct rules — source-side and target-side — and an earlier fix round lost the source-side one by treating them as the same rule.) Spreading SHALL NOT apply within a presentation group whose live member count exceeds an implementation-defined cap; such groups are treated as anomalous rather than a source of unbounded amplification.

Projection SHALL record, for each anchor, how much of its reinforcement was received through spreading, separately from the total. The total includes that share. An anchor with no deliberate event of its own holds no other reinforcement, so for it the two SHALL be equal. Without the separate record, an anchor that received spreading would carry strength while naming no event, which is indistinguishable from a statistic that lost its source.

#### Scenario: The share received through spreading is recorded apart from the anchor's own

- **GIVEN** the default projection parameters, and anchors A, B and C shown together in several presentation groups, where A and B each have a `cited` event in every group and C has only `shown` events
- **WHEN** the sequence is projected
- **THEN** A's recorded spread share is greater than zero and less than A's total reinforcement, and C's recorded spread share equals C's total reinforcement

#### Scenario: Impressions alone produce no reinforcement, for an anchor untouched by spreading

- **GIVEN** an anchor with twenty `shown` events, no other events, and no anchor in any presentation group it belongs to has a deliberate (`opened`/`cited`/`pinned`) event
- **WHEN** the sequence is projected
- **THEN** the anchor's reinforcing statistics are equal to those of an anchor with no events at all

#### Scenario: A co-presented anchor with only `shown` events of its own gains reinforcement from the group

- **GIVEN** two anchors A and B shown together in the same presentation group, where A has an `opened` event whose (decay-adjusted) contribution is positive (i.e. `openedWeight > 0`), and B has only a `shown` event and no other events
- **WHEN** the sequence is projected
- **THEN** B's reinforcement is nonzero, and B's reinforcement is strictly less than A's reinforcement

##### Example: spreading factor scales the derived contribution

- **GIVEN** A's `opened` event contributes reinforcement of 1.0 (decay-adjusted) and the configured `spreadingActivationFactor` is 0.3
- **WHEN** B (co-presented with A, no direct interaction of its own) is projected
- **THEN** B's reinforcement is 0.3

#### Scenario: A dismissed anchor does not receive spreading reinforcement from a co-presented opened anchor

- **GIVEN** a presentation group of two anchors, where anchor A is deliberately opened and anchor B has a `dismissed` event of its own
- **WHEN** the sequence is projected
- **THEN** B's reinforcement remains zero despite being co-presented with A

#### Scenario: An oversized presentation group does not spread

- **GIVEN** a presentation group whose live member count exceeds the implementation-defined cap, where one member has an `opened` event and another member has only a `shown` event
- **WHEN** the sequence is projected
- **THEN** the member with only a `shown` event shows zero reinforcement

---
### Requirement: Anchors recorded under a superseded source-fingerprint form are refused, not reinterpreted

When the canonical store contains anchors whose source fingerprint was produced by a superseded rule, reading SHALL refuse them rather than attempt to reinterpret them against the current rule. Refusal SHALL name the affected records.

Reinterpretation is forbidden because a fingerprint carries no marker of which rule produced it: silently matching an old value against a new rule either resolves to the wrong turn or reports an orphan, and neither outcome is distinguishable from correct behavior by the reader.

#### Scenario: A store written under the previous rule is refused

- **WHEN** the event store contains records whose source fingerprint is a session identifier rather than a project fingerprint
- **THEN** reading refuses those records and names them, and does not resolve them against the current rule
