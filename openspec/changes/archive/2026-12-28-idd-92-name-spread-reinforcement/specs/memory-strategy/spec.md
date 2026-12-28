## MODIFIED Requirements

### Requirement: MemoryStrategy is the sole seam between retrieval and memory

The system SHALL expose exactly one abstraction through which usage history influences result ordering. That abstraction SHALL take an ordered candidate list carrying base scores and relevance bands, together with a projection of per-anchor statistics, and SHALL return a reordered result list. Retrieval SHALL NOT read the event store directly, and no strategy SHALL read the corpus directly.

**Those two prohibitions bind implementations, not the compiler, and this specification SHALL NOT be read as claiming otherwise.** A dependency graph controls which types a module can name; it does not control what a module can do. Any module that can open a file can read the event file or the corpus using the standard library alone, against a line-delimited JSON format that is not secret. Two directions have been proposed for making the prohibitions type-level facts — moving the event type's coded representation out of the shared core module, and making the corpus-reading protocol and the anchor dereference method internal — and neither achieves it. The reason is not that the refuting counter-examples avoided those types: one of the two used the corpus-reading protocol and would stop compiling if it were made internal. The reason is that either counter-example can be rewritten against the standard library and pass again, so hiding the type removes a particular piece of code rather than the capability it exercised. The prohibitions are stated because the design intends them, and the paragraphs below name what is enforced instead.

**Ordering correctness is enforced at the seam, by fourteen checks.** Twelve of them run on every invocation. Two are conditional, and each states its own gate where it is listed: item 7 runs only for a strategy that declares it consumes history, and item 11 runs only for a strategy whose effective placement constraints are non-empty. Neither gate is a weakness — each exists because the check would otherwise reject correct behaviour — but a reader who assumes every listed check fires on every call will mis-diagnose the two that did not. "Conditional" here means gated on something the strategy declares about itself, and nothing else: on an empty candidate list most of these checks inspect nothing, but that is ordinary vacuity, it applies to items 5, 6, 9 and 12 alike, and it is not what items 7 and 11 are being distinguished by. They are enumerated here rather than summarised, because a summarising criterion acquires cases the enumeration never agreed to. They are listed in the order the entry point performs them: twelve numbered items, of which item 12 states that it is three checks rather than one, giving fourteen — one name each, which is why the count of names below is the same number. (An earlier revision said twelve checks and ten unconditional. That was off by one in both: it counted item 12 as two checks, from before the history check was added to it. The arithmetic is stated here so the next reader can redo it rather than trust it.)

1. The strategy's reported identifier has an entry in the authority table; a strategy whose identifier has none is refused before any reordering occurs. Violation: `unauthorizedStrategy`.
2. The reported displacement bound is non-negative. Violation: `negativeDisplacementBound`.
3. The reported displacement bound does not exceed the ceiling the authority table grants that identifier. Violation: `unauthorizedDisplacementBound`. The table cannot carry the bound's *value* — the specification requires it to be configurable at construction, so one identifier has many instances with different bounds — but it can carry an upper limit. Composition is therefore by minimum, where placement constraints compose by union: a strategy may tighten its bound and may not loosen it, just as it may add a constraint and may not drop one. Both guarantees come from the direction of the composition rather than from remembering what a strategy declared on some earlier call. **Exceeding the ceiling is refused, not silently clamped**: a caller that asked for one bound and received another has no signal, and would believe its strategy is doing something it is not.
4. A strategy reporting a shipped strategy's identifier is in fact that strategy's type. Violation: `impersonatedShippedStrategy`. The authority resolved by items 1 and 3 is keyed by the identifier, and the identifier is itself a per-call self-report of exactly the shape those items were introduced to constrain; this check is what ties the two together. It applies only to identifiers the registry can construct, so the package-internal test identifiers — which name no shipped strategy and therefore impersonate nothing — pass through it. See the authority-table Requirement for what this establishes and what it leaves open.
5. Every candidate's base score is finite. Violation: `nonFiniteBaseScore`. This is a precondition rather than a formatting preference: a non-finite score makes equality comparison false against itself, and both the equal-segment split and the guard's permutation comparison are built on equality — an earlier revision hung in an infinite loop instead of failing.
6. Relevance bands are non-decreasing across the input order. Violation: `bandsOutOfOrder`. This is what makes the band fence meaningful: the guard verifies bands positionally, and positional comparison is equivalent to "no cross-band movement" only when each band occupies a single contiguous run of the input.
7. Every statistic in the projection is well-formed. Violation: `malformedStatistics`. Well-formed means all of the following, and nothing else: every numeric field is finite and non-negative; no impression is counted as a deliberate signal; the reinforcement recorded as received from co-presented anchors does not exceed the total reinforcement; and a nonzero net strength is accounted for, either by at least one deliberate signal of the anchor's own with a count above zero, or — when the anchor has none — by co-presented reinforcement that equals its entire reinforcement, with no suppression. This is the first conditional check — it runs only when the strategy declares a non-empty set of consumed signals. It validates the whole projection rather than only the anchors in play, so that a malformed statistic surfaces here rather than at an unrelated query later.
8. The returned list is a permutation of the input candidates, compared as a multiset so that a duplicate cannot mask an omission. Violation: `candidateSetChanged`.
9. Each position's relevance band equals the band at that position in the input order. Violation: `crossedRelevanceBand`.
10. No candidate moves further than the displacement bound permits. Violation: `displacementBoundExceeded`.
11. Every placement constraint in the union of the authority table's entry and the strategy's own declaration holds. Violation: `movedAcrossTieRuns` for the tie-run constraint. This is the second conditional check: the union is empty for a strategy the authority table grants no constraints and which declares none, and an empty union means the check performs nothing. Of the three shipped strategies only one carries a tie-run constraint; for the other two this check is structurally inert, each for a stated reason recorded at its authority-table entry.
12. Each result's reported displacement, and separately its reported movement, equal the position change that actually occurred; and a reported history that claims counted signals, or claims the anchor is orphaned, matches what the projection actually supports. Violations: `misreportedDisplacement`, `misreportedMovement` and `misreportedHistory` — three checks rather than one, because a strategy can report an honest displacement beside a fabricated movement, and an honest movement beside a fabricated history.

    The history check is deliberately asymmetric: **a strategy may under-report, and may not fabricate.** A reported history of "none" is always accepted, because declining to consume usage history is a legitimate strategy contract — the archival strategy's contract is to produce the same output for any projection, so reporting none is what it *should* do. A history reported as counted must equal the projection's in all three of its parts: the anchor's own signals, the co-presented reinforcement and the net strength. This asymmetry was established empirically: a first implementation required strict equality and turned sixteen tests red, all of them correctly.

    This is not a third conditional check in the sense of items 7 and 11. Those are gated on what the **strategy** declares about itself. This one is decided by the **result being examined**, which is the same shape as every other check in this list.

Each violation named above is raised by a `throw` reachable from the entry point that performs the checks — not from the checked method, which raises none of them, and which is itself public. That distinction is the whole of the gap named further below, so the enumeration's scope must be stated as the entry point that checks, never as "the public entry point": the protocol has two. Every such `throw` appears in this list. The correspondence is mechanically checkable and the check is stated so a reader need not reconstruct it: the fourteen names above SHALL match, one for one, both the cases of the `StrategyViolation` enumeration and the distinct violations thrown at the `throw StrategyViolation.` sites reachable from the public entry point.

**This list was wrong when it was first written, and the way it was wrong is the reason the check is now stated rather than asserted.** It named eight violations and claimed every reachable `throw` appeared in it. Three did not: the precondition checks now listed as items 3 through 5 run inside the public entry point, before the checked method is reached, and were verified only from the checked method inward. An enumeration nobody can check against the implementation is a summary wearing a list's clothes — but an enumeration that asserts its own completeness without stating how to test it is worse, because the assertion is indistinguishable from a completed check.

A strategy that reads the corpus still cannot return an ordering these checks accept unless that ordering was already a legal reordering — at which point what it read did not change the legality of what it returned.

**The privacy boundary is enforced at the bytes that land, not at the seam.** The memory layer's canonical stores compare each line's decoded-then-re-encoded form against the original bytes, so a value that is not exactly what the schema produces is rejected. That check is indifferent to what any component read: reading corpus text is not the hazard the privacy boundary addresses; corpus text reaching the memory layer's files is, and that is where it is caught.

**The checked method cannot be used to obtain seam-validated candidates outside a seam call.** The checked method is itself a public protocol requirement, and it takes a validated-candidates value whose initialiser is package-internal — so no outside caller can manufacture one. That alone was not enough: a conforming strategy is handed one on every call, so storing that one and invoking the checked method later skipped every check enumerated above. A review demonstrated this rather than arguing it — a strategy returning three results for five candidates raised nothing.

The value now expires when the seam call that created it returns. A stored copy carries no candidates: reading them traps and names the reason. The route therefore leads to a dead token rather than to validated candidates, which was the only thing that made taking it worthwhile.

**What that does not close, stated so nobody has to rediscover it.** A strategy may copy the candidate array during the call — that is data, not authority, and it carries no force of having passed the checks, because that force comes from the results being re-checked on the way back out. A concrete type may also declare its own method of the same name, which a caller holding that concrete type selects statically; and anyone may construct results without touching this seam at all. Neither is a bypass in the sense that matters: they do not skip a check in order to obtain something that claims to have passed it, and nothing anywhere asserts that their output was checked.

What the package-internal initialiser buys is narrower than unbypassability and is worth stating exactly, because the wider claim was made here once and was false: an outside caller cannot fabricate a candidate list out of nothing and present it as validated, and inside the package the value can be constructed, which is what makes the seam's own violation tests writable. That is a deliberate trust boundary rather than an omission. It is not a guarantee that the checks cannot be skipped.

One question remains open rather than answered by this requirement: whether a strategy's reported identifier and displacement bound require an authority of their own. It is tracked; it is not discharged here.

#### Scenario: Retrieval is unchanged when the strategy is swapped

- **WHEN** the same candidate list is passed to two different strategies
- **THEN** both invocations produce results over exactly the same set of candidates, differing only in order and in reported displacement

#### Scenario: A strategy cannot introduce candidates

- **WHEN** a strategy returns its result list
- **THEN** the returned list is a permutation of the input candidates, with no candidate added and none removed

#### Scenario: A strategy that reads the corpus gains nothing the seam will accept

- **GIVEN** a strategy that reconstructs candidate text by reading the corpus itself
- **WHEN** it returns an ordering that violates any of the checks enumerated above
- **THEN** the invocation fails with the named violation for that check, exactly as it would for a strategy that read nothing

#### Scenario: The prohibitions are not compile-time facts

- **GIVEN** a module that does not depend on the memory layer
- **WHEN** it reads the event file using only the standard library
- **THEN** it succeeds, and this specification's prohibition is not thereby satisfied by the type system

##### Example: What removing the convenience types would and would not change

- **GIVEN** the two refuting tests written during the review that produced this requirement — one writing and reading an event file without importing the memory layer, one reconstructing corpus text through the public corpus-reading protocol — neither of which was committed, so this example records what they did rather than pointing at code a reader can run
- **WHEN** the event type's coded representation is moved out of the shared core module and the corpus-reading protocol is made internal
- **THEN** the second test stops compiling, the first still passes, and a rewrite of either against the standard library passes again — so the prohibition remains an implementation obligation either way

#### Scenario: A conformer that was never handed a token cannot reach the checked method

- **GIVEN** a strategy conformer defined in another module, which has never been handed a validated-candidates value
- **WHEN** a caller in that module attempts to invoke the checked method directly
- **THEN** it cannot, because it has no way to obtain the value the method requires: that value's initialiser is not visible outside the defining package

#### Scenario: A token that was handed out is dead once the call returns

- **GIVEN** a strategy conformer that retains the validated-candidates value it is handed during a normal invocation
- **WHEN** any code holding that retained value reads its candidates after that invocation has returned
- **THEN** it traps, naming the reason — the retained value carries no candidates once the seam call that created it has finished

---
### Requirement: Every result carries displacement and a reason with two independent axes

Each returned result SHALL carry its position displacement relative to the input candidate order, and a reason composed of **two independent fields**:

- **history** — the state of *this candidate's own* recorded history: none (including a history whose net strength is zero), counted (naming the candidate's own deliberate signals and, separately, how much of its reinforcement was received from anchors shown in the same presentation), or orphaned. A candidate with no deliberate event of its own that received reinforcement from co-presented anchors is counted with an empty set of own signals: it was influenced, and it was not itself used.
- **movement** — whether the candidate is unmoved, advanced, or receded relative to pure retrieval order, and by how many positions.

The two SHALL NOT be collapsed into a single value. Three successive review rounds found a defect of the same class in a single-value encoding — a result that had moved reporting "no adjustment"; a candidate promoted by a sinking peer reporting a negative displacement; a candidate with positive history that was pushed down reporting that its history had promoted it; an orphan that moved reporting only that its history was ignored. Each round added a case; the defect was that one value cannot state two independent facts.

The reason SHALL NOT assert a *cause* for the movement. A candidate can advance because its own history is strong, because a neighbour was suppressed, or both, and a bounded reordering does not retain enough information to distinguish them. Naming the signals and stating the direction is what the implementation can support; attributing the cause is not.

The `archival` strategy is the exception to consulting history at all: its reason SHALL report history as none regardless of the projection, because its contract is to produce identical output for every projection.

#### Scenario: Reason names the contributing events

- **GIVEN** an anchor whose projection includes three `cited` events
- **WHEN** a strategy moves that anchor upward
- **THEN** the result's history field names the citation signal and its movement field reports the advance

#### Scenario: Strength received only from co-presented anchors names that source

- **GIVEN** two anchors shown in the same presentation, one of which has an `opened` event while the other has only `shown` events
- **WHEN** `human-like` reranks a list containing both
- **THEN** the second candidate's history is counted, names no signal of its own, and reports a co-presented reinforcement equal to its net strength

#### Scenario: A candidate with its own history that is pushed down says it receded

- **GIVEN** a band of two where both candidates have positive history and the second is stronger
- **WHEN** `human-like` reorders the band
- **THEN** the first candidate's history reports its own counted signals and its movement reports a recession

#### Scenario: An orphan that moved reports both facts

- **GIVEN** a band of two where the first anchor is orphaned and the second has recorded history
- **WHEN** `human-like` reorders the band
- **THEN** the first candidate's history reports orphaned and its movement reports a recession

---
### Requirement: The human-like tier spreads reinforcement to co-presented anchors, one hop only

`human-like` SHALL treat anchors that were presented together in the same presentation group as connected: when a deliberate reinforcing event (`opened`, `cited`, or `pinned`) occurs on an anchor, every other live anchor presented in the same group SHALL receive a fraction of that event's decayed reinforcement, in addition to any reinforcement that anchor accrues from its own event history. **Every condition, exclusion and guarantee governing when spreading applies and how much it contributes is owned by `memory-events`'s "Only deliberate interactions reinforce" Requirement, and is deliberately NOT enumerated here.** This Requirement's scope is *which strategy* the mechanism applies to; the mechanism's own conditions live in exactly one place. Do not restate them here even partially: fix rounds 2 through 5 of #15 each restated some subset, and each subset was missing at least one condition — the enumeration is the defect, not any particular omission from it. A spread contribution received by an anchor SHALL NOT itself be further spread to other anchors (this one-hop bound is a property of the strategy's wiring, not of the projection conditions, which is why it stays here).

Spreading is a property of the `human-like` tier only. When a strategy is projected through `LTMService`'s single-strategy query path (`LTMService.makeProjection`), no other shipped strategy SHALL receive spreading-derived reinforcement, regardless of which event kinds it otherwise consumes. In particular, `conservative` consumes the same four event kinds as `human-like` (see "Strategies are distinguished by mechanism, never by magnitude") but SHALL NOT receive spreading contributions on that path — sharing a signal set does not imply sharing every mechanism gated on that signal set.

The comparison path gives the same guarantee by refusal rather than by a second projection. The interleaving harness hands one projection to both arms, so a pair whose history-consuming members disagree about spreading is refused before anything is retrieved (see `strategy-comparison`, "A pair whose members disagree about spreading activation is refused").

**The spread share SHALL survive the seam.** With the default projection parameters, a query under `human-like`, and a comparison in which it is one arm of a pair that is not refused, SHALL return results after any recorded `opened`, `cited` or `pinned` event, including when the only strength some anchors hold is spread reinforcement. Until this was stated, no requirement connected the spreading mechanism to the seam's check that strength names its source: each held on its own, the tests for spreading inspected the projection without passing it to a strategy, and the first recorded interaction made every later `human-like` query fail.

#### Scenario: A co-presented anchor with no direct interaction of its own gains reinforcement

- **GIVEN** a presentation group of three anchors, one of which is deliberately opened (with a positive, i.e. nonzero, `openedWeight`) and the other two of which are never directly interacted with
- **WHEN** the event sequence is projected
- **THEN** the two anchors that were never directly interacted with each show nonzero reinforcement, scaled down from the opened anchor's own reinforcement by the configured spreading factor

#### Scenario: A recorded interaction does not make later queries fail

- **GIVEN** the default projection parameters and a recorded presentation of three results, one of which is then marked `opened`, `cited` or `pinned`
- **WHEN** the same query is run again under `human-like`, and again in comparison mode
- **THEN** both return results

#### Scenario: Spreading does not recurse past one hop

- **GIVEN** anchor A is deliberately opened and anchor B receives spread reinforcement from A because they were co-presented
- **WHEN** anchor B's spread reinforcement is examined for its effect on a third anchor C, co-presented with B in a different presentation group but never co-presented with A
- **THEN** anchor C receives no reinforcement from A's original event

#### Scenario: Dismissal does not spread

- **GIVEN** a presentation group where one anchor is deliberately dismissed and another anchor in the same group has no direct interaction
- **WHEN** the event sequence is projected
- **THEN** the anchor with no direct interaction shows no suppression contributed by the dismissed anchor's event

#### Scenario: Conservative does not receive spreading reinforcement despite sharing human-like's signal set

- **GIVEN** a presentation group of two anchors, queried under `conservative` through `LTMService`'s single-strategy query path (the comparison path refuses such a pair instead), where one anchor is deliberately opened and the other has only a `shown` event and no other events
- **WHEN** `conservative`'s projection is used to rank the group
- **THEN** the anchor with only a `shown` event shows zero reinforcement, unlike the same scenario projected for `human-like`
