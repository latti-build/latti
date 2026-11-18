---
id: TASK-3
title: The dependency plugin in latti
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - module-graph
dependencies: []
type: task
ordinal: 20000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The discovery edge runs the bundled dependency plugin in place of `ghc -M` where the compiler can run it: GHC 9.12, dynamic (`DESIGN.md` §10; the departures are in §17). The plugin's code is `../ghc-make-deps`, merged into one module.

Reading the plugin's JSON is the per-module split's (TASK-15). The split needs TASK-3.1 for a component with dependencies, and TASK-3.2 on Windows, where the usual GHC is static; done late, the split is done over on what they change. The other two subtasks hold nothing up.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §10 marks the dependency plugin implemented, and §17 lists no departure from it
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 Every subtask is done or archived
<!-- DOD:END -->
