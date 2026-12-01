---
id: TASK-56
title: >-
  A change on `PATH` that leaves the installation as it was does not probe the
  toolchain again
status: Done
assignee:
  - '@claude'
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-01T15:03:34Z'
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
- [x] #1 After a change to a directory on `PATH` that leaves every program the probe found as it was, `latti build` runs none of the probe's queries of the compiler and the programs
- [x] #2 The toolchain's probe is an input of planning, digested by the installation's fingerprint; `Latti.Toolchain`'s memo and `.latti/cache/toolchain` are gone
- [x] #3 A change of the compiler the command line or the project file names probes again, and the oracle in `latti-projects` covers it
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
1. Latti.Toolchain: replace the memo by two inputs. The installation (Source Installation): its digest is the settings that choose the programs (compiler flags, search path, program paths, extra paths, package dbs, per-package program names) and where the search finds each known program, found by stat alone; its value, read only by a task that computes, is the probe, with the files its answer came from (the programs found, the package db files, the pkg-config directories). A file of the installation (Source ()): digested by its stamp. The search path's directories are no longer stamped: the search says whether a program moved. The compiler-paths check moves into the module (it was ProjectConfig's, and the probe its one user), so Resolution can import it without a cycle.
2. Latti.Resolution: keys Installation (input), InstallationFile path (input), Probe (kept, two rounds: the installation, then a stamp of each file it names; value the Toolchain), and Toolchain becomes a kept task over Probe (the register resolution reads), so a probe that finds the same register stops Resolved. planningTasks takes the installation's source; Registers loses registerToolchain.
3. Latti.Planning: a second register, the toolchain's settings (setToolchainSettings), and openPlanning builds the installation source over it with its logger.
4. ProjectPlanning.rebuildInstallPlan: set the settings, fetch Probe instead of probeToolchain; keep planning on an exception of the solver phase too, so a probe survives a failed solve as the memo did.
5. Tests: test/Resolution.hs gives the tasks a counted fake installation; new cases: a second session runs no probe; a restamped installation file probes again and resolution stands; another installation probes again. latti-projects: a step for AC3 that names the compiler on PATH by its full path in cabal.project (PlanAfterEdit).
6. README (toolchain bullet, planning departure), Toolchain's module comment; TASK-58 if it cites registerToolchain.
7. Verify: build (no warnings), test all, export-diff OLD NEW, latti-projects, bootstrap export/check, AC1 by strace count of execve and the debug log after touching a PATH directory.

Amended in step 5: the latti-projects step names the ghc on the PATH through '.' in its directory (another path to the same file, on every platform), and only the JSON plan must move, since the Ninja export names a program by its file name.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Evidence, on the starting revision's latti (OLD) and this change's (NEW), both copies of the build:

- AC1: the discovered fixture built once, then a no-op 'latti build -vv' under strace -f -e execve, before and after adding a file to a directory on PATH (the same PATH in every run). NEW: no-op 1 process started (latti itself), 0 'Probing the toolchain' lines; after the change 1 process, 0 probe lines, 'Planning stands: no planning task computed.', 'Up to date'. OLD: no-op 1 process; after the change 193 processes and 1 probe line (ghc x6, pkg-config/pkgconf/rpm x5 each, ld, gcc, ...). A new executable on PATH that the search finds (a fake alex) probes again: 'Planning tasks computed: probe', and the toolchain register and the resolution stand (early cutoff).
- AC2: Latti.Toolchain has no memo or record; the probe is Latti.Resolution's Probe, a kept task of two rounds over the inputs Installation and InstallationFile.
- AC3: latti-projects step PlanAfterCompilerPath in with-split: cabal.project gains 'with-compiler: <dir of ghc>/./ghc'; the JSON plan brought up to date equals the plan made with nothing kept, and differs from the one before the edit. test/Resolution.hs: another compiler probes again and computes the resolution.
- AC4: 'sh bootstrap/export-diff.sh OLD NEW': 'export-diff: no difference in the exports of 10 projects.'
- DoD: cabal build all, no warnings; cabal test -j all, 19 suites PASS (resolution: 8 cases passed); latti-projects: all 9 projects ok; sh bootstrap/check.sh: 'check: bootstrap/x86_64-linux-ghc-9.12.2 is the fixpoint'; the export did not change. DESIGN.md unchanged; latti/README.md and test/projects/README.md updated.

Bugs found, not fixed here: the probe's fingerprint does not include PKG_CONFIG_PATH (or PKG_CONFIG_LIBDIR), so pointing it at another directory leaves the pkg-config db stale until something else probes again; the memo had the same gap.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The toolchain's probe is a planning task (Latti.Resolution's Probe) instead of a memo beside the engine. It has two rounds: the installation, an input digested by the settings that choose the programs and where a search of the search path finds each, which runs nothing; then a stamp of each file the answer came from. The directories of the search path are no longer stamped, so a change to one that moves no program probes nothing: a no-op build after such a change started 193 processes before and 1 now. Resolution reads the toolchain from the probe instead of a register (Registers loses registerToolchain; Planning gains setToolchainSettings), so a probe that finds the same toolchain stops there. Planning is kept when the solver fails, so a failed solve does not cost a probe next time. The per-package compiler-paths check moved into Latti.Toolchain with the probe. latti-projects covers a change of compiler; test/Resolution.hs covers when the probe runs. Exports unchanged (export-diff, check.sh). Follow-up to consider: PKG_CONFIG_PATH is not part of the fingerprint.
<!-- SECTION:FINAL_SUMMARY:END -->
