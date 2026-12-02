---
id: TASK-118
title: An output that is gone is restored from the store, not rebuilt
status: To Do
assignee: []
created_date: '2026-11-30T09:05:01Z'
updated_date: '2026-12-02T05:46:47Z'
labels:
  - engine
milestone: m-9
dependencies: []
type: enhancement
ordinal: 60500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine` has no store: outputs live where the actions write them, and a trace whose outputs are gone or changed is rebuilt, not restored (`latti-engine/README.md`, "What it is not"). So deleting a build directory, or switching to another branch and back, runs again what was already built, although the engine keeps several traces per key for exactly this.

`DESIGN.md` §11 ("The executor") has the engine reach outputs through an interface: §9's store, content-addressed with materialisation a separate step, is one instance, and an output path under a build directory is another. This is that interface and the content-addressed area behind it, with outputs still materialised at the paths the graph names, so the layout of a project's build directory does not change.

Who benefits: anyone who cleans a build directory or moves between branches; and every later use of the store, which reads outputs through the same interface.

A Setup-mode unit is outside this. Its phases declare what Lattice reads of them, the `setup-config` file, a stamp and the registration record (`setupGraph` in `latti/src/Latti/Export.hs`), and not the libraries, interfaces and executables its Setup wrote, so restoring a phase's declared outputs would bring back a stamp without what it stands for. `DESIGN.md` §9 has a Setup-mode unit's output as a whole installed component; until the store holds one, a Setup-mode unit whose outputs are gone is built again.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 In `latti-engine`'s suite, over a toy graph, an output deleted after a build is materialised from the store by the next build, and no action runs
- [ ] #2 In the same suite, an input changed and then changed back brings the earlier outputs back from the store, and no action runs
- [ ] #3 After the outputs under `.latti/build` are deleted, `latti build` of a project whose units all build in-library, this repository among them, runs no action and the outputs are back
- [ ] #4 Materialising uses no symbolic link and no Unix-only feature (`DESIGN.md` §14), and the suite passes on Windows
- [ ] #5 A Setup-mode unit is not restored: when its outputs are gone its phases run again, and a `latti-projects` case deletes the build directory of the `custom` fixture and builds it again
- [ ] #6 An output is in the store whole or not at all: a build killed while it stores one leaves nothing that a later build restores, and a test covers it
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
