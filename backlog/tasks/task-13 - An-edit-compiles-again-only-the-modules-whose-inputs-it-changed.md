---
id: TASK-13
title: An edit compiles again only the modules whose inputs it changed
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-12-02T03:59:09Z'
labels:
  - engine
milestone: m-8
dependencies:
  - TASK-15
type: enhancement
ordinal: 62000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The engine digests every file by its bytes (`latti-engine/src/Latti/Engine/Digest.hs`), and says of itself that it does not know an interface file should hash otherwise (`latti-engine/README.md`). An interface file holds more than the module's interface: GHC records the hash of the module's source in it, so its bytes change on an edit that leaves the interface alone. With a compile per module, every importer of the edited module then runs again, each to have GHC find that nothing changed.

`DESIGN.md` §11 has values hash by kind: an interface by GHC's own ABI hash, stored in the `.hi` file, so that early cutoff agrees with GHC's recompilation check, and an object by content. Who benefits: anyone editing a workspace package, since the cost of an edit then follows what the edit changed.

That the ABI hash is enough is what the criteria test, not what they assume. Three kinds of edit have to be told apart: one that changes no output a reader takes (a comment), one that changes a module's object and not its interface (a function's body at `-O0`), and one that changes its interface. Compile-time execution is where an interface is not enough: a splice runs code, so a module that runs splices reads the objects of the home modules its splices load, and that is transitive. Where A's splice uses B and B calls C, an edit to C's body changes C's object and neither B's interface nor B's object, and A has to be compiled again. Where the ABI hash cuts off a compile that must run (orphan instances, Template Haskell, unfoldings exposed by optimisation), §11 is changed.

Ninja's cutoff is `restat` on modification times, and GHC rewrites an interface whose source hash changed, so the Ninja export recompiles importers that the engine cuts off. That is not a disagreement about the graph: each build is checked against its own clean build.

Depends on TASK-15: the cutoff between modules shows only where each module is an action of its own.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A comment-only edit to a module of a workspace package runs that module's compile and no other compile
- [ ] #2 An edit that changes the type of an exported function runs the compiles of the modules that import it, and of their importers only where their own interfaces changed
- [ ] #3 An edit to a function's body that leaves its module's interface unchanged (at `-O0`) runs that module's compile and the archives and links that read its object, and no compile of a module that imports it without running splices
- [ ] #4 A module whose splice runs code of a home module it imports is compiled again when that module's object changes and its interface does not
- [ ] #5 Where module A's splice uses module B and B calls module C, an edit to C's body that changes neither C's interface nor B's interface or object compiles A again
- [ ] #6 In `latti-engine`'s suite, over a toy graph, a kind of file digested by a part of its contents stops the rebuild where that part is unchanged
- [ ] #7 Each case above is checked with interfaces digested by their ABI hash and objects by their content, and the notes say whether the ABI hash gives the cutoff in each; where it cuts off a compile that must run, that input is digested otherwise and `DESIGN.md` §11 records the case
- [ ] #8 After each of these edits, the Ninja export's build leaves the outputs its own clean build leaves, byte for byte where GHC's outputs are deterministic; the compiles its `restat` does not cut off are listed in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
