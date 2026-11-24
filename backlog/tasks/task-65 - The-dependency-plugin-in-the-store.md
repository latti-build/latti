---
id: TASK-65
title: The dependency plugin in the store
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:45Z'
labels:
  - plugin
  - module-graph
  - toolchain
dependencies:
  - TASK-12
type: enhancement
ordinal: 133000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti/` builds the plugin under the project's build directory, in `.latti/helpers/latti-make-deps/`, once per project. It belongs in the store (TASK-12), built by the toolchain layer's mechanism for a GHC-side helper built against the project's GHC (TASK-21); the plugin and the worker are the first two helpers.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The plugin is a store output, built once per compiler and shared by every project on it
- [ ] #2 `.latti/helpers/latti-make-deps/` is gone
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
