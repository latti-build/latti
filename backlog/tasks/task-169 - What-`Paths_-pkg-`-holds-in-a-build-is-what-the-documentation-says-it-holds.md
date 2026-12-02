---
id: TASK-169
title: What `Paths_<pkg>` holds in a build is what the documentation says it holds
status: To Do
assignee: []
created_date: '2026-12-02T03:16:03Z'
labels:
  - graph-constructor
dependencies: []
priority: low
type: bug
ordinal: 196500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Observed, read from the code and not yet run: a unit built by `latti build` gets a `Paths_<pkg>` module whose directories are relative to the project root. `Latti.Export.inLibraryGraph` passes `pathsDirs = fmap (relativeToRoot ctxRoot) (unitInstallDirs unit)` to `generatedFiles`, and the build takes the same graph as the export (`planGraph` is `unitsGraph` with its paths converted). The comment above that line says "The build's bakes them absolute", `latti/README.md` lists "the absolute directories `Paths_<pkg>` bakes" among the exclusions from relocatable records, and `DESIGN.md` §9 ("Known limit") says `Paths_<pkg>` bakes absolute directories.

So a built program started from a directory other than the project root, without `<pkg>_datadir` in its environment, would look for its data files under a relative path that is not there. `latti run` and `latti test` set the variable, which hides it.

Expected: one answer, in the code and in the documentation. Either the build bakes absolute directories, as documented, or root-relative directories are what a build has, and the comment and `latti/README.md` say so, with what a program run outside `latti run` finds. Relative directories are what a store shared between clones wants (TASK-12), so the answer is a choice, made here.

To reproduce: in a workspace package with `data-files`, build an executable that prints `getDataDir`, and run the built file directly from another directory with `<pkg>_datadir` unset.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An executable that prints `getDataDir`, built by `latti build` and run directly from another directory with `<pkg>_datadir` unset, prints what `latti/README.md` says a build bakes, and a test or a `latti-projects` fixture pins it
- [ ] #2 The comment in `Latti.Export.inLibraryGraph` and `latti/README.md` agree with the code on what the build and the export each bake
- [ ] #3 The committed exports hold no absolute path, as before
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
