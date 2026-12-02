---
id: TASK-70
title: Each file stamped once a run
status: Done
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T09:28:18Z'
labels:
  - no-op
  - engine
milestone: m-7
dependencies: []
type: enhancement
ordinal: 138000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`fileDigest` (`Latti.Engine.Digest`) reads a file's modification time and its size with two calls, and remembers neither for the run, so a file that many actions read is stamped once for each of them: 18,406 stats over 9,848 paths for a no-op `latti build latti:exe:latti` on this repository, where Ninja makes 4,305 for the same graph. A no-op build is to take a few hundred milliseconds (`DESIGN.md` §8), and the engine's check of a graph with nothing to do was a tenth of its allocation.

Those numbers predate the configured unit (TASK-53) and the graph of `OsPath`s. The baseline is retaken first, with the same commands, and recorded with the index state it was measured at.

A file an action has just written is another matter: the stamp taken before the write is not the file's (`fileDigestAfterWrite`).

The measurement is taken with the command TASK-166 adds, where it exists.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A no-op `latti build latti:exe:latti` on this repository makes at most one stat call for each distinct path the engine checks, counted with `strace -c`; the counts before and after are in the notes
- [x] #2 A file's modification time and its size are read with one call
- [x] #3 `latti-engine`'s suite shows that a file an action writes during a run is stamped again after the write
- [x] #4 A no-op `latti build latti:exe:latti` and a no-op `latti build` are measured before and after on this repository, by instructions (`perf stat -e instructions:u`) and by allocation, and the numbers are in the notes with the index state
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Measured on this repository at index state 2026-11-09T09:46:15Z, 2026-12-02, with the machine under load (wall times are not quoted).

Stat calls of a no-op `latti build latti:exe:latti`, `strace -f -e trace=newfstatat,statx,stat,lstat`, calls that name a path:
- before: 14,222 calls over 6,130 paths (1,836 paths once, 3,359 twice, 185 thirteen times, one 48 times);
- after: 6,037 calls over 5,951 paths (5,911 paths once, 40 more than once).
The 40 are not the engine's second looks: they are the toolchain's programs and package db, the index files, the pkg-config directories, `cabal.project`, `latti.lock`, and a few files the inventory or the Configure step also looks at (`template-hsc.h`, `network.buildinfo`, alex's templates), which planning stats for itself, with `/etc/ld.so.cache` from the programs a run starts. The engine stats a path at most once a run by construction (`stampOnce` in `Latti.Engine.Digest`), and again only after an action of the run wrote it.

What was done:
- `stamp` reads the modification time and the size with one call, `getFileMetadata` of `System.Directory.Internal`: `directory` has no function for both in its stable modules, and the internal one is what its `getModificationTime` and `getFileSize` each call, on Windows too.
- `FileDigests` remembers each stamp for the run; `fileDigestAfterWrite` stamps again and replaces it.
- Found on the way: `Latti.Build.localSourceInputs` walked the source tree of every workspace unit, once for each unit of a package, and threw the walk away for a unit with no edge that reads its tree. It now walks a package's tree once, and only for a package with such an edge. That was most of the repeated stats of workspace sources.

No-op build, `sh bootstrap/noop-bench.sh OLD NEW`, 10 runs: `latti build latti:exe:latti` 4.56 -> 4.48 billion instructions, 1.30 -> 1.26 GB allocated; `latti build` 8.94 -> 8.20 billion, 2.73 -> 2.39 GB.

A run now sees a file as it first saw it: one that something else changes while the run goes on is picked up by the next run (`latti-engine/README.md`, limits). A session that lives longer than a run, an editor's, will need the stamps dropped between its builds.

The stamp kept for the run is sound for what the run writes: an edge's outputs and implicit outputs are both the engine's outputs (`ruleOutputs` in `Latti.Build`), stamped again after it runs, and an edge's own outputs are left out of what it discovers. `sh bootstrap/export-diff.sh` against the `latti` before the task: 'no difference in the exports of 10 projects'.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The engine stamps a file once a run, with one call. `Latti.Engine.Digest.stamp` reads the modification time and the size from one reading of the file's metadata, `FileDigests` keeps each stamp for the run, and `fileDigestAfterWrite` stamps a file again after an action wrote it. `Latti.Build` walks a workspace package's source tree once, and only when an edge reads the tree.

Evidence: a no-op `latti build latti:exe:latti` on this repository went from 14,222 stat calls over 6,130 paths to 6,037 over 5,951 (`strace`); the 40 paths still looked at more than once are planning's own looks, not the engine's (notes). `latti-engine`'s `engine` suite, case `stamps`: a file changed behind a run is the file the run first saw, a file an action wrote is stamped again, and the next run sees it as it is. No-op build by `bootstrap/noop-bench.sh`: 4.56 -> 4.48 billion instructions and 1.30 -> 1.26 GB for the executable, 8.94 -> 8.20 billion and 2.73 -> 2.39 GB for every component. `cabal build all` with no warnings, `cabal test all` exit 0 (21 suites), `cabal run latti-projects` ok on nine fixtures, `sh bootstrap/check.sh`: 'is the fixpoint'.

`DESIGN.md` is unchanged. `latti-engine/README.md` says how files are stamped and what that leaves out; `latti/README.md` has the new numbers, and TASK-59, TASK-60 and TASK-172, which quote its shares, were brought in line.
<!-- SECTION:FINAL_SUMMARY:END -->
