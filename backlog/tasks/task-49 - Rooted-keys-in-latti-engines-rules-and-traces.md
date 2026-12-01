---
id: TASK-49
title: Rooted keys in latti-engine's rules and traces
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-01T14:33:06Z'
labels:
  - graph-constructor
  - engine
milestone: m-5
dependencies: []
type: enhancement
ordinal: 117000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine`'s rules and traces key absolute paths: the producer of every output, the inputs and outputs of every trace and the file-digest cache are keyed by `Latti.Engine.Path`, a normalised absolute `OsPath`. A trace therefore names the directory of the checkout that made it, and stands nowhere else. Rooted keys, a root and a path below it (`DESIGN.md` §8, *paths are rooted*), make a trace stand wherever the project and the build directory are, which a second clone sharing a store needs: its build runs no action only if the first clone's traces are about its own files (TASK-12).

A trace also holds the digest of its action's command, and that names the checkout too: `latti`'s `edgeCommandDigest` (`latti/src/Latti/Build.hs`) digests the text of each path as the edge holds it, absolute. Rooting the keys alone leaves every action of a second clone with another digest. The digest is to be the action's logical identity, computed from its arguments with their paths as typed rooted paths, never by normalising the text of a command line rendered for a process: a rendering is for the process and may change (a response file, a path made relative to a working directory) without the action changing. The opposite failure is worse than a rebuild: two actions that are not the same sharing one digest share a trace and, through the store, an output.

`DESIGN.md` §11 does not say that the engine's keys are rooted, nor whether the engine, generic in the action type, takes the root type as a parameter or is handed keys already made of a root and a relative path. This task decides it and writes it there. The store-relocatability spike (TASK-9) is about outputs that embed their own location across store roots, and does not decide this.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A rule and a trace key a rooted path: for a path under the project or the build directory, no trace and no file-digest entry of the database holds where that directory is
- [ ] #2 `latti-engine`'s suite shows a trace that stands after the project and the build directory have moved: the second run runs no action
- [ ] #3 `DESIGN.md` §11 says that the engine's keys are rooted, and whether the engine takes the root type as a parameter
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [ ] #5 The command digest of an edge is computed from the action's logical form, its arguments with typed rooted paths, not from a rendered command line: the same edge of a `latti-projects` fixture copied to two paths has one digest
- [ ] #6 Edges that differ in an argument, in the root of a path or in a path below its root have different digests, and a test pins each case
- [ ] #7 A root whose place does not identify what is in it, the compiler's installation, enters the digest through the toolchain's fingerprint (`DESIGN.md` §9): one compiler at two paths gives one digest, and two compilers at one path give two
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
