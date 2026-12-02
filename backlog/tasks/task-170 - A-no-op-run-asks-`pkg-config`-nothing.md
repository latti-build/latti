---
id: TASK-170
title: A no-op run asks `pkg-config` nothing
status: To Do
assignee: []
created_date: '2026-12-02T04:00:08Z'
updated_date: '2026-12-02T06:05:01Z'
labels:
  - planning
  - toolchain
dependencies:
  - TASK-58
  - TASK-167
priority: medium
type: enhancement
ordinal: 128650
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
What `pkg-config` says of the libraries a plan's `pkgconfig-depends` name, their compiler and linker flags (`--cflags`, `--libs`, `--libs --static`), is asked on every run of a plan that has one: `queryPkgConfig` (`latti/src/Latti/ConcretePlan.hs`) starts `pkg-config` three times for each set of libraries, on a no-op `latti build` as on any other. A plan with no `pkgconfig-depends` asks nothing, and this repository's is one: `zlib` is locked with `-pkg-config`, and a dry run with a `pkg-config` that logs its calls shows the probe's and no other.

`DESIGN.md` §8 and §9 have a `pkg-config` query as a fact about the machine, a toolchain probe run once when the build environment is made, and a run that changes nothing is to start no process in order to plan. So the answers are to be kept for any project, although the no-op of this repository does not wait for it.

A kept answer that goes stale is worse than a query repeated, so whatever can change an answer is an input of it: the `pkg-config` program; the variables it reads (`PKG_CONFIG_PATH`, `PKG_CONFIG_LIBDIR`, `PKG_CONFIG_SYSROOT_DIR`, and those that let system flags through); the directories it searches, since a `.pc` file that appears earlier on the path changes an answer without changing any file read before; and the `.pc` files themselves, those a `Requires` reaches among them. The toolchain probe's fingerprint (`Latti.Toolchain`) has the program, and stamps each search directory by its modification time, which sees a file appear and does not see one edited in place. It does not digest the variables (TASK-167).

Who benefits: a project with `pkgconfig-depends`, on every run that changes nothing.

Depends on TASK-58: the libraries asked about are those the configured units' `pkgconfig-depends` name, and a task reads the units as a key.
Depends on TASK-167: the probe's fingerprint digests `PKG_CONFIG_PATH` and `PKG_CONFIG_LIBDIR`; without it a kept answer outlives the search path it was made on.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The answers of `pkg-config` for a plan's `pkgconfig-depends` are a kept planning task's value: on a fixture with `pkgconfig-depends` and a `.pc` file of its own, a run that changes nothing starts no `pkg-config` process
- [ ] #2 A `.pc` file edited in place is asked about again, and the plan brought up to date equals the plan made with no traces
- [ ] #3 A change of `PKG_CONFIG_PATH`, and a `.pc` file of the same library that appears in a directory earlier on the search path, each ask again, and a test covers each
- [ ] #4 A change of the libraries the units name asks again, and a test names the runs that started `pkg-config`
- [ ] #5 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
