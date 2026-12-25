## MODIFIED Requirements

### Requirement: Presentation records carry a query class label and no query text

A presentation record SHALL carry an opaque random presentation identifier, a query class label drawn from a closed set, the pair of strategy identifiers being compared, the generation identifier, the per-anchor attribution, and the interleaving's starting side. The generation identifier SHALL name the version of the retrieval rule (turn extraction, band and base score) that produced the candidates; it SHALL change when that rule changes and SHALL NOT depend on the time of the query. Interactions SHALL reference that presentation identifier so that scoring resolves credit exactly rather than by inference. The query class label SHALL be computed from the query at presentation time and the query text SHALL NOT be persisted. The closed set SHALL be: `cjk-2char`, `cjk-3char`, `cjk-4plus`, `latin-alnum`, `mixed`.

#### Scenario: Serialized presentation records contain no query text

- **WHEN** a store of presentation records is serialized in full
- **THEN** the serialized output contains none of the fixture query strings

#### Scenario: The generation does not depend on the time of the query

- **WHEN** two comparisons run at different times under the same retrieval rule
- **THEN** their records carry the same generation identifier

##### Example: Two comparisons a day apart

- **GIVEN** a comparison run with the clock at day 1 and another at day 2
- **WHEN** their records are read back
- **THEN** both carry the generation `direct-search-1`

#### Scenario: The starting side is recorded

- **WHEN** a presentation is produced with a given starting side
- **THEN** the record reports that same side

#### Scenario: Class label is assigned from a closed set

- **WHEN** a query is presented for comparison
- **THEN** the recorded class label is one of the five defined values

##### Example: Class assignment

| Query form                          | Class label   |
| ----------------------------------- | ------------- |
| Two-character CJK term              | `cjk-2char`   |
| Three-character CJK term            | `cjk-3char`   |
| Four-or-more-character CJK term     | `cjk-4plus`   |
| ASCII word or identifier            | `latin-alnum` |
| CJK and Latin runs in one query     | `mixed`       |

## REMOVED Requirements

### Requirement: Retrieval quality is reported per channel as well as fused

**Reason**: There is one result list; the lexical, vector and fused channels no longer exist.
**Migration**: The two-stage metric stays and applies to that list.

### Requirement: Retrieval quality is evaluated against extracted known items

**Reason**: A query extracted from a turn is a literal part of it, and literal search finds every literal part, so the evaluation could only restate the matching rule.
**Migration**: An evaluation needs questions people asked, which is #33.
