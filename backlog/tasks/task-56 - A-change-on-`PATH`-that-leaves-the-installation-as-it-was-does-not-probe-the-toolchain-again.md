---
id: TASK-56
title: >-
  A change on `PATH` that leaves the installation as it was does not probe the
  toolchain again
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-01T11:42:17Z'
labels:
  - planning
  - toolchain
dependencies:
  - TASK-55
priority: medium
type: enhancement
ordinal: 124000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The toolchain's probe (the compiler's properties, every known program's version, the global package db, what `pkg-config` knows) is kept in a memo of its own, `.latti/cache/toolchain`, under a fingerprint that stamps every directory on the search path (`Latti.Toolchain`, `watched`). So anything that touches a directory on `PATH` probes again, although nothing the probe found moved: a no-op `latti build` after such a change rewrote the memo and opened about 5,400 files where a no-op opens about 290. The memo cannot say which stamp changed, nor stop when the answer is the same.

`DESIGN.md` §8 rejects a memo beside the engine for that reason, and §11 has the probe be an input of planning, digested by the installation's fingerprint: a trace names the input that changed, and a probe that finds the same installation stops its dependents.

Resolution reads the toolchain as a register (`Latti.Resolution`: the target platform, the compiler and the installed packages), which planning gives its session after probing, outside the engine, and which is digested in its serialised form. The probe as an input is what that register is then read from. The configuration register is resolution's too; the registers the configured graph reads come with it (TASK-58).

Depends on TASK-55: `latti` keeps a planning session between runs, and has the oracle to which this adds a change of compiler.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 After a change to a directory on `PATH` that leaves every program the probe found as it was, `latti build` runs none of the probe's queries of the compiler and the programs
- [ ] #2 The toolchain's probe is an input of planning, digested by the installation's fingerprint; `Latti.Toolchain`'s memo and `.latti/cache/toolchain` are gone
- [ ] #3 A change of the compiler the command line or the project file names probes again, and the oracle in `latti-projects` covers it
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
