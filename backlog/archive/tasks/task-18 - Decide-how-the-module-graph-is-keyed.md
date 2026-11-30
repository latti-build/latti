---
id: TASK-18
title: Decide how the module graph is keyed
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:13:29Z'
labels:
  - engine
  - module-graph
milestone: m-5
dependencies: []
type: spike
ordinal: 104000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Whether the module graph fits as one key whose value is the graph, or needs special treatment. A question M0 must answer; the per-module split (TASK-15) is where it shows.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §11 says how the module graph is keyed: one key whose value is the graph, or what else, with the reason
- [ ] #2 Actionable feature tasks are created for what the answer changes in the engine and in the per-module build
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Not done. Archived: `DESIGN.md` answers it. The module graph of a unit is a discovery edge whose output is the file of edges every compile of the unit names (§8, "Build graph and its discipline"), it is recorded as a value the build depends on, and reading that file is the engine's one monadic fetch (§11; `ruleDiscovery` in `Latti.Engine.Rules`).
<!-- SECTION:NOTES:END -->
