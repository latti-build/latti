---
id: TASK-175
title: An action's command digest does not name the checkout
status: To Do
assignee: []
created_date: '2026-12-02T04:01:28Z'
updated_date: '2026-12-02T05:46:46Z'
labels:
  - graph-constructor
  - engine
milestone: m-9
dependencies:
  - TASK-130
  - TASK-45
type: enhancement
ordinal: 117100
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A trace holds the digest of its action's command, and the digest names the checkout: `latti`'s `edgeCommandDigest` (`latti/src/Latti/Build.hs`) digests the text of each path as the edge holds it, absolute. With rooted keys alone (TASK-49) every action of a second clone still has another digest, and nothing the first clone built is found (TASK-12).

The digest is to be the action's logical identity, computed from its arguments with their paths as typed rooted paths, never by normalising the text of a command line rendered for a process: a rendering is for the process and may change (a response file, a path made relative to a working directory) without the action changing. A hit has to mean that the stored output is right for the action that asks, so the digest goes on covering everything that decides the result, as `edgeCommandDigest` does: each command's working directory and environment, the bytes of a file an edge writes (a response file), its outputs and its discovery files. Where one of these cannot be made independent of the checkout, the checkout stays in the digest. The opposite failure is worse than a rebuild: two actions that are not the same sharing one digest share a trace and, through the store, an output.

Two things go with it. A stamp is a file an action writes and others read, and it holds the absolute path of each of its inputs (`Latti.Build`), so its bytes, and the input digest of every action that reads it, differ between two checkouts; a stamp over rooted paths is the same in both. And an action that is told absolute paths by contract, a Setup phase or a configure script, whose arguments are text (`DESIGN.md` §8, *commands are values*), makes outputs that hold them: its digest keeps the place of its checkout, so that it is never shared between two.

Depends on TASK-130: where the digest is computed an edge holds absolute `OsPath`s, converted from the `FilePath`s the analysis spelled, and no rooted path; it has them once the build takes the analysis's graph as it is.
Depends on TASK-45: a preprocessor's arguments are text with absolute paths in them until its invocation is a command.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The command digest of an edge is computed from the action's logical form, its arguments with typed rooted paths, not from a rendered command line: a compile, a link and a preprocessor's edge of a `latti-projects` fixture copied to two paths each have one digest
- [ ] #2 Edges that differ in an argument, in the root of a path or in a path below its root have different digests, and a test pins each case
- [ ] #3 A root whose place does not identify what is in it, the compiler's installation, enters the digest through the toolchain's fingerprint (`DESIGN.md` §9): one compiler at two paths gives one digest, and two compilers at one path give two
- [ ] #4 A stamp names its inputs by rooted path: the stamps of a fixture copied to two paths are byte-identical
- [ ] #5 An edge that is told absolute paths by contract, a Setup phase or a configure script, has the place of its checkout in its digest: the same edge at two paths has two digests
- [ ] #6 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #7 A change to a command's working directory, to a variable of its environment or to the bytes of a response file changes the edge's digest, and a test pins each; a path among them is digested rooted, or the checkout is in the digest
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
