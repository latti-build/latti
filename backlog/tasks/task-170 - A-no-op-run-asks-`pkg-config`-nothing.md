---
id: TASK-170
title: A no-op run asks `pkg-config` nothing
status: To Do
assignee: []
created_date: '2026-12-02T04:00:08Z'
labels:
  - planning
  - toolchain
milestone: m-7
dependencies:
  - TASK-58
priority: medium
type: enhancement
ordinal: 126500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
What `pkg-config` says of the libraries a plan's `pkgconfig-depends` name, their compiler and linker flags (`--cflags`, `--libs`, `--libs --static`), is asked on every run: `queryPkgConfig` (`latti/src/Latti/ConcretePlan.hs`), called from planning before any unit is analysed, starts `pkg-config` for them on a no-op `latti build` as on any other. `DESIGN.md` §8 and §9 have a `pkg-config` query as a fact about the machine, a toolchain probe run once when the build environment is made. The toolchain's probe is a kept planning task (`Latti.Resolution`'s `Probe`), and these answers are not part of it.

A unit's analysis reads the answers, so they have to be a key before an analysis can be a task (TASK-59), and a no-op build that plans nothing (TASK-60) starts no process to plan. Who benefits: every run that changes nothing.

What makes an answer stale is what makes the probe stale: the `pkg-config` program, the `.pc` files, and the variables that say where they are (`PKG_CONFIG_PATH` and `PKG_CONFIG_LIBDIR`, which the probe's fingerprint does not digest yet; TASK-167).

Depends on TASK-58: the libraries asked about are those the configured units' `pkgconfig-depends` name, and a task reads the units as a key.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The answers of `pkg-config` for a plan's `pkgconfig-depends` are a kept planning task's value, and a no-op run starts no `pkg-config` process
- [ ] #2 The answers are asked again when the toolchain is probed again or the libraries the units name change, and not otherwise
- [ ] #3 A test covers a package with `pkgconfig-depends`, with a `.pc` file of the test's own: the plan brought up to date after the file's flags change and the toolchain is probed again equals the plan made with no traces
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
