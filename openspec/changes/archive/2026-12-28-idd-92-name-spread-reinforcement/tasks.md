## 1. Reproduce

- [x] 1.1 A `human-like` query and a comparison return results after a mark of each reinforcing kind; the test fails before the change (`marksAreUsable` in CLICommandTests)
- [x] 1.2 The known-issue wrapper is removed from the service test, which then asserts the reason names the co-presented source (`spreadingIsForHumanLikeOnly`); covers "The human-like tier spreads reinforcement to co-presented anchors, one hop only"
- [x] 1.3 A comparison run after a real mark is not a null comparison and credits both strategies (`aMarkedResultMakesTheNextComparisonScorable`); covers "Interleaved presentations are produced on the live query path"

## 2. Record the source

- [x] 2.1 Projection records the share received from co-presented anchors apart from the total (`coPresentedShareIsRecordedApartFromOwnReinforcement`); covers "Only deliberate interactions reinforce"
- [x] 2.2 Strength without own signals is accepted only when that share is all of it; a larger, negative or non-finite share is refused (`netStrengthWithoutNamedSignalsIsMalformed`, `everyNumericStatisticFieldIsChecked`); covers "MemoryStrategy is the sole seam between retrieval and memory"

## 3. Report the source

- [x] 3.1 The reason reports the share, and a strategy that hides it is refused (`omittingTheCoPresentedShareIsRejected`); covers "Every result carries displacement and a reason with two independent axes"

## 4. Verify

- [x] 4.1 Breaking each new line makes a named test fail
- [x] 4.2 The full test suite passes, and the command-line reproduction on a synthetic corpus succeeds for all four mark kinds
- [x] 4.3 CHANGELOG describes the change
