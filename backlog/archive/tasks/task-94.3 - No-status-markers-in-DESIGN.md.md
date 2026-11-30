---
id: TASK-94.3
title: No status markers in DESIGN.md
status: Done
assignee:
  - '@claude'
created_date: '2026-11-24T07:59:29Z'
updated_date: '2026-11-24T08:33:29Z'
labels: []
dependencies: []
parent_task_id: TASK-94
type: docs
ordinal: 165000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
§1 to §15 mark each item as implemented, partial, planned or open, and a partial item says what is missing. A marker is sometimes the only record that something is not built or not decided.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 No item of `DESIGN.md` is marked implemented, partial, planned or open, and no sentence says what is or is not built
- [x] #2 Whatever a marker was the only record of, that it is not built or not decided, is a task, a spike or a draft
- [x] #3 The introduction of `DESIGN.md` says what the document is: the design, with the backlog for progress
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
151 markers removed: 78 implemented, 33 planned, 18 partial, 22 open. The "built" and "missing" halves of each partial item are gone, with the sentences that pointed at §17, cited a task for work that remains, named a milestone or said what a fixture checks. An open item reads "undecided" and names its spike; a passage after such a line is a sketch.

What only a marker recorded, and where it is now: the commands with no design, TASK-106; stack projects and hpack, TASK-107; build profiles, TASK-110; `-jsem` for a `--make` node, TASK-111; cross-compilation, DRAFT-2; cross-process execution, DRAFT-3; three items whose state in the code is not checked, DRAFT-4. Three notes on what no test covers moved to `latti/README.md`, "What has been checked".

Kept, as evidence for a decision and not as progress: the measurements, and the "Checked on" and "Not checked" lines beside them.

§5 states that Lattice honours preferred versions, with ignoring them rejected, and that how is undecided (TASK-44).
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
No item of `DESIGN.md` carries a status, and no sentence says what is or is not built. The introduction says what the document is: the design, with the backlog for progress and `latti/README.md` for what `latti` does today. Whatever a marker was the only record of is a task, a spike or a draft. Verified: `cabal build all`; `cabal test all` (14 suites pass); `sh bootstrap/check.sh` (the export is the fixpoint, unchanged); `cabal run latti-projects` (8 projects ok); `backlog doctor` and the model check clean.
<!-- SECTION:FINAL_SUMMARY:END -->
