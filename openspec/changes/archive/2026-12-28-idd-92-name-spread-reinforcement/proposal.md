## Problem

After one `ltm mark --opened` (or `--cited`, `--pinned`), every later `ltm query --strategy human-like` and `ltm query --compare` fails with exit code 3 (`malformedStatistics … countedWithoutSignals`). Usage history can be written and then never read. Tracked as #92.

## Root Cause

Spreading adds reinforcement to the other anchors shown in the same presentation, and records only the new total. The seam rejects any statistic whose net strength is nonzero while it names no deliberate signal. An anchor whose only strength is spread reinforcement therefore always fails the check, and the check covers the whole projection.

Each rule is correct alone. The tests for spreading inspected the projection and never handed it to a strategy.

## Proposed Solution

- `AnchorStatistics` records how much of the reinforcement was received from co-presented anchors.
- The well-formedness check accepts strength without own signals only when that share accounts for all of it. The share must be finite, non-negative and no larger than the total.
- `RankingReason.History.counted` reports the share separately from the anchor's own signals, and the seam compares it like the other two fields.

## Non-Goals

- Removing or weakening the check. It exists so that strength always names its source.
- Changing the spreading factor, the decay or the displacement bound.
- Any claim that `human-like` orders results better. Nothing has measured that.

## Success Criteria

- After marking a result with each of the three kinds, a `human-like` query and a comparison both return results.
- The reason of a result that was never marked says its strength came from the same presentation.
- A statistic with strength from no source is still refused.

## Impact

- Affected specs: `memory-events`, `memory-strategy`, `strategy-comparison`
- Affected code:
  - Modified: Sources/LTMCore/Projection.swift, Sources/LTMMemory/Projection.swift, Sources/LTMQuery/MemoryStrategy.swift, Tests/LTMMemoryTests/ProjectionTests.swift, Tests/LTMQueryTests/MemoryStrategyTests.swift, Tests/LTMQueryTests/OrphanReasonTests.swift, Tests/LTMQueryTests/StrategyTests.swift, Tests/LTMServiceTests/LTMServiceTests.swift, Tests/LTMServiceTests/CLICommandTests.swift, CHANGELOG.md
  - New: (none)
  - Removed: (none)
