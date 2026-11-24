---
id: TASK-21
title: The toolchain layer
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:14:21Z'
labels:
  - toolchain
milestone: m-1
dependencies:
  - TASK-12
type: enhancement
ordinal: 70000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Lattice's own toolchain layer, designed for more than one compiler and implemented for GHC (`DESIGN.md` §10): GHC discovery and fingerprinting via `ghc --info`; one-shot compile and link invocations through response files; package database writing; and the mechanism that builds a GHC-side helper against the project's GHC into the store. The dependency plugin and the worker are the first two helpers; `latti/` builds the plugin under the project's build directory (TASK-65). What `latti/` does in its place, with the Cabal build code it carries as source, is in `latti/README.md`.

M0 takes the least of it, the one-shot compile (TASK-15). M1 needs a library compiled, its package database entry written and an executable linked. Its package is where TASK-19 puts it. Coarse: split it when it is picked up.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 GHC is discovered and fingerprinted via `ghc --info`
- [ ] #2 Compile and link invocations are one-shot, through response files
- [ ] #3 A library's package database entry is written by Lattice's own code
- [ ] #4 A GHC-side helper is built against the project's GHC into the store
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
