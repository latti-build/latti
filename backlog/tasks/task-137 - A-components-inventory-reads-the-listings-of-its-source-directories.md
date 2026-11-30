---
id: TASK-137
title: A component's inventory reads the listings of its source directories
status: Done
assignee: []
created_date: '2026-11-30T09:05:08Z'
updated_date: '2026-11-30T11:50:31Z'
labels:
  - planning
dependencies: []
priority: medium
type: enhancement
ordinal: 122500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The inventory of a component's sources (`Latti.Analysis.Sources`) asks the file system about each candidate: for every module, each source directory and each extension in turn, and the `.hs-boot` beside what it finds. Planning `latti:exe:latti` looks 6,155 module files up, 5,394 of which find nothing. That is a system call per miss on every run, and they are reads no planning input sees: a file added where one was looked for is noticed only because the whole inventory is made again every time.

A directory's listing is an input of planning already (`Latti.Engine.Task`, `listDirectoryIfExists`; `Latti.Workspace` finds a package's `.cabal` file that way), and `DESIGN.md` §8 names the listings of a unit's source directories as what its analysis reads. An inventory made from listings reads each directory once, and a file that is looked for and not found is an input like one that is found. None of this needs the traces of planning tasks: the saving is the lookups themselves.

A listing matches a name exactly where the file system may not: `DESIGN.md` §14 has Lattice assume a case-insensitive file system when it maps module names to paths, so what a lookup finds on Windows and macOS is part of this.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The inventory of a component makes no existence check per candidate module file: for `latti plan latti:exe:latti` each source directory is listed once and no module file is looked up by name, counted (`strace -c` or the like) before and after, the numbers in the notes
- [x] #2 A module file added in a source directory where it was looked for and not found is in the next plan's inventory
- [x] #3 A source directory that does not exist is an empty listing, not an error
- [x] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Measure the lookups of `latti plan latti:exe:latti` with `strace` before the change.
2. `Latti.Analysis.Listing`: directory listings read once each and kept for the run (the engine's `listDirectoryIfExists`, which is the planning input a listing already is); a file is there when its exact name is in its directory's listing, and a directory below a source directory is listed only when its parent's listing names it.
3. `Latti.Analysis.Sources`: the modules, the main file and the `.hs-boot` files are looked for in the listings, in the order the inherited `findFileCwdWithExtension` had (source directories, then suffixes). `Latti.Export` makes one set of listings for the whole graph. A source that is not found says so with any name that differs only in case.
4. Measure again; `export-diff` against the latti built before; `cabal test all`, `latti-projects`, the bootstrap check.
5. `DESIGN.md` §14 says a module's file is matched by its exact name on every platform.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Measured with `strace -f -e trace=%file latti plan latti:exe:latti` on this repository (GHC 9.12.2, the dependencies unpacked under `.latti/src`), counting stat-family calls on a path with a source suffix outside the build directories. Before: 6,025 lookups by name, 719 found and 5,306 not, 1,857 of them in the workspace and 4,168 in the dependencies' sources; 8 directories opened. After: 4, all of them `alex`'s data files matched by its `data-files` globs and none a module; 253 directories opened, 252 distinct, the one opened twice a unit's build directory.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The inventory of a component no longer asks the file system about each candidate. `Latti.Analysis.Listing` reads a directory's listing once, through the engine's `listDirectoryIfExists`, and keeps it for the whole graph (`Latti.Export` makes one set and every unit's inventory uses it); a module's file, a main file and an `.hs-boot` are there when their exact name is in the listing of their directory. The search order is the one the inherited `findFileCwdWithExtension` had: the source directories in order and, in each, the suffixes in order. A directory below a source directory is listed only when the listing above names it, so no tree is walked, which matters for `hs-source-dirs: .`.

Two things differ from a probe. A listing has names and not kinds, so a directory named like a candidate would be taken for the file. And a name is matched exactly on every platform, where a probe on a case-folding file system finds `foo.hs` for `Foo.hs`: the error for a module with no source now names a file that differs only in case, and `DESIGN.md` §14 says a module's file is matched by its exact name. An `install-includes` header is still probed by name, since a configure script run during the analysis may write it.

Verified: for `latti plan latti:exe:latti`, 6,025 lookups by name became 4, none of a module, and 8 directories read became 253 (the numbers are in the notes). `bootstrap/export-diff.sh` between the latti built before and after finds no difference in the exports of 10 projects. The new `listing` suite (12 cases) covers a missing directory at the start and on the way, a name that differs in case, and a file added after its directory was listed, which the next set of listings sees; `latti-projects` adds a module to `with-split` and builds it. `cabal build all` and `cabal test all` pass (15 suites), `latti-projects` passes on its nine projects, and `bootstrap/check.sh` reports the export, rewritten for the new module, is the fixpoint.
<!-- SECTION:FINAL_SUMMARY:END -->
