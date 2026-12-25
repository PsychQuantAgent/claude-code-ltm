## MODIFIED Requirements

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

