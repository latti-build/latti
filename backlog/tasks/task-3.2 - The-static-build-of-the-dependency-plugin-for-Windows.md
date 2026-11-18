---
id: TASK-3.2
title: The static build of the dependency plugin, for Windows
status: Scoping
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:02:00Z'
labels:
  - module-graph
  - windows
dependencies: []
parent_task_id: TASK-3
priority: high
ordinal: 22000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The plugin runs on a dynamic GHC only, and the usual GHC on Windows is static, so a workspace component there gets `ghc -M`. The per-module split (TASK-15) reads the plugin's JSON, and M0's done-when holds on Windows (TASK-20).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The dependency plugin builds against a static GHC 9.12 and runs in it
- [ ] #2 On Windows the discovery edge of a workspace component runs the plugin, not `ghc -M`
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
