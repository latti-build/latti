---
id: TASK-167
title: A change of PKG_CONFIG_PATH or PKG_CONFIG_LIBDIR probes the toolchain again
status: To Do
assignee: []
created_date: '2026-12-01T15:07:58Z'
labels:
  - planning
dependencies: []
priority: low
type: bug
ordinal: 195500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Observed: the toolchain probe's installation fingerprint (Latti.Toolchain) digests the settings that choose the programs and where a search of PATH finds each known program, and then the files the probe read. It does not digest PKG_CONFIG_PATH or PKG_CONFIG_LIBDIR. Pointing either at another directory leaves what latti knows of pkg-config (the libraries and versions pkgconfig-depends is checked against) as the previous probe found it, until something else makes the probe run again. The memo the probe replaced had the same gap.

Expected: a change of either variable is a change of the installation, and the next build probes again.

Reproduce: in a project with a package whose pkgconfig-depends names a library, build; set PKG_CONFIG_PATH to a directory holding a .pc file of another version of that library; build again: the plan still has the version the first probe found.

Who benefits: anyone whose pkg-config environment changes between builds (a nix shell, a CI matrix), whose plan otherwise reads a stale library.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A change of PKG_CONFIG_PATH or of PKG_CONFIG_LIBDIR makes the next planning run probe the toolchain again, and a test in the resolution suite or latti-projects covers it
- [ ] #2 Leaving both unchanged runs no probe, as before
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
