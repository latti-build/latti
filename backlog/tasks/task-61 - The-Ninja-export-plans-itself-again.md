---
id: TASK-61
title: The Ninja export plans itself again
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:43Z'
labels:
  - planning
  - cli
dependencies: []
type: feature
ordinal: 129000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An export follows its project only by the fixpoint check of `mise run bootstrap-check`: nothing in `build.ninja` knows that the plan it was made from has changed. `build.ninja` gets a generator rule that runs `latti plan --format ninja`, with a dependency file of planning's inputs. Once the stages are tasks (TASK-59), the inputs are the ones they name.

This is the one subtask of planning in the engine that changes the export.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `build.ninja` has a generator rule that runs `latti plan --format ninja`, with a dependency file of planning's inputs
- [ ] #2 After an edit to a `.cabal` file of the project, `ninja` writes the export again before it builds
- [ ] #3 The committed exports are rewritten in the same commit, and `mise run bootstrap-check` passes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
