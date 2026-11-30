---
id: TASK-65
title: The dependency plugin is built once per compiler, in the store
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:12:25Z'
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
`latti` builds the dependency plugin once per project, under the project's build directory (`.latti/helpers/latti-make-deps/`; `Latti.Export`). Every project on one compiler compiles the same source against the same boot packages again, and so does a project whose build directory was deleted.

`DESIGN.md` §10 has a GHC-side helper built against the project's GHC into the store on first use: the plugin's digest is its source's and the toolchain fingerprint's, so it changes when the file does, not with every release of `latti`, and every project on that compiler shares it. The plugin is the first such helper. In the Ninja export it stays an edge of the export, built from the bundled source (`DESIGN.md` §13).

Depends on TASK-12: a store output needs the store.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 With `latti build`, the plugin is a store output built once per compiler: a second project on the same compiler runs no action to build it
- [ ] #2 `latti build` writes nothing under `.latti/helpers/latti-make-deps/`
- [ ] #3 The plugin is built again when its source or the toolchain's fingerprint changes, and not by a new `latti` that carries the same source
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
