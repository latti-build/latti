---
id: TASK-13
title: A comment-only edit to a module recompiles nothing downstream
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:11:40Z'
labels:
  - engine
milestone: m-5
dependencies:
  - TASK-15
type: enhancement
ordinal: 62000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The engine digests every file by its bytes (`latti-engine/src/Latti/Engine/Digest.hs`), and says of itself that it does not know an interface file should hash otherwise (`latti-engine/README.md`). An interface file holds more than the module's interface: GHC records the hash of the module's source in it, so its bytes change on an edit that leaves the interface alone. With a compile per module, every importer of the edited module then runs again, each to have GHC find that nothing changed.

`DESIGN.md` §11 has values hash by kind: an interface by GHC's own ABI hash, stored in the `.hi` file, so that early cutoff agrees with GHC's recompilation check, and an object by content. Who benefits: anyone editing a workspace package, since the cost of an edit then follows what the edit changed.

Whether the ABI hash gives the cutoff on real modules (orphan instances, Template Haskell, unfoldings exposed by optimisation) is what the criteria check; §11 is changed where it does not.

Depends on TASK-15: the cutoff between modules shows only where each module is an action of its own.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A comment-only edit to a module of a workspace package runs that module's compile and no other compile
- [ ] #2 An edit that changes the type of an exported function runs the compiles of the modules that import it, and of their importers only where their own interfaces changed
- [ ] #3 In `latti-engine`'s suite, over a toy graph, a kind of file digested by a part of its contents stops the rebuild where that part is unchanged
- [ ] #4 An interface is digested by the ABI hash in the `.hi` file and an object by its content; a case where the ABI hash does not give the cutoff is recorded in `DESIGN.md` §11
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
