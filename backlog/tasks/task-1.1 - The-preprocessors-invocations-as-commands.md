---
id: TASK-1.1
title: The preprocessors' invocations as commands
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies: []
parent_task_id: TASK-1
type: enhancement
ordinal: 2000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A preprocessor's invocation is text (`Latti.Invocation`), built in the vendored `Distribution.Simple.PreProcess`, so the Ninja export searches its arguments for the root to find a path in them. As a command (`Latti.Cmd`), it lets the renderer stop: it then searches only the Setup and configure arguments, which are absolute by contract (`DESIGN.md` §8, *commands are values*; the departure is in §17).

The oracle is that nothing moves. The coarse wiring, in which every compile reads every preprocessed and generated module of its component, is reproduced exactly; it is tightened only by the per-module split (TASK-15). A difference in the export is a finding to explain, not to accept.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A preprocessor's invocation is a `Latti.Cmd` command, and the Ninja renderer no longer searches a preprocessor's arguments for the root
- [ ] #2 `latti plan --format json` and the Ninja export are byte-identical on the `latti-projects` fixtures and on this repository (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
