## MODIFIED Requirements

### Requirement: Interleaved presentations are produced on the live query path

The capability's purpose is evaluation over live usage, and until now nothing produced that usage. A query SHALL be able to run in a comparison mode that ranks one candidate list with two strategies, interleaves the two orderings, and persists a presentation record describing which strategy contributed each position, together with the shown events for that presentation.

The candidate list SHALL be retrieved once and ranked twice. Retrieving separately for each strategy would let the two sides differ for reasons that have nothing to do with the strategies, and the resulting report would measure retrieval variance while claiming to measure strategy preference.

Comparison mode SHALL be opt-in and SHALL NOT alter the default query path. Requesting it SHALL enable event persistence for that invocation: a comparison that is not recorded produces nothing and changes what the user sees for no benefit, so the incoherent combination is not offered.

When no event store is available, a request for comparison mode SHALL fail rather than proceed without persisting. Proceeding would present interleaved results whose record is lost, which is indistinguishable to the user from a comparison that was recorded.

**Identical orderings are expected, not a defect.** With no recorded reinforcement or suppression every anchor's net strength is zero, no strategy reorders, and both sides produce the same ordering — a null comparison, which this capability already excludes from scoring. Implementations SHALL NOT treat that as an error.

**Running more comparisons does not end that phase.** Net strength is moved only by the deliberate event kinds (`opened`, `cited`, `pinned`, `dismissed`), and the only shipped way to record those is to mark a presented result. The `shown` events that the query path writes never move it by themselves. So a history without marks yields a null comparison for any number of invocations.

Artifacts describing this capability SHALL state that a scorable comparison requires recorded interactions, rather than attributing its absence to elapsed time or the number of queries. Predicting when enough interactions will have accumulated for a conclusion is forbidden.

#### Scenario: A recorded comparison reaches the scorer

- **GIVEN** a query run in comparison mode with an event store available
- **WHEN** the resulting presentation record and events are supplied to the comparison scorer
- **THEN** the events are attributed through that record rather than being skipped as belonging to an untracked presentation

#### Scenario: A marked result makes a later comparison scorable

- **GIVEN** the default projection parameters and a recorded comparison with no earlier interactions, whose results number at least two and all share one relevance band, and whose lowest-ranked result is then marked `cited`
- **WHEN** the same query is run again in comparison mode
- **THEN** the invocation succeeds, the two orderings differ, and the new record attributes positions to both strategies

#### Scenario: The default path is unchanged

- **WHEN** a query is run without requesting comparison mode
- **THEN** no presentation record is written and the output is what the same query produced before comparison mode existed

#### Scenario: Comparison without a place to record it fails

- **GIVEN** no event store is available
- **WHEN** a query requests comparison mode
- **THEN** the query fails naming that condition, and no results are presented

#### Scenario: Identical orderings during bootstrap are recorded, not rejected

- **GIVEN** a projection in which no anchor carries any history
- **WHEN** a query is run in comparison mode
- **THEN** a null-comparison record is written and the invocation succeeds
