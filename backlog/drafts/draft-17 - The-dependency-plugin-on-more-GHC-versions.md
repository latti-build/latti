---
id: DRAFT-17
title: The dependency plugin on more GHC versions
status: Draft
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:12:26Z'
labels:
  - plugin
  - module-graph
  - repo-ci
dependencies: []
type: feature
ordinal: 132000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The dependency plugin compiles on GHC `^>= 9.12` only (`Latti.Plugin.pluginSupported`; `latti/helpers/Latti/Plugin/MakeDeps.hs` has no `MIN_VERSION_ghc`); on any other compiler the discovery edge is `ghc -M`, which gives no per-module options, package dependencies or preprocessor. `DESIGN.md` §10 has the source cover a range of GHC versions through `MIN_VERSION_ghc`, each compiled in CI.

It is a draft because the range has no ends: `DESIGN.md` names no set of GHC versions that Lattice supports, CI builds with one GHC (9.12.2), and `latti.lock` is for one compiler. It is promoted once the supported versions are named, with those versions in its criteria.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The plugin's source compiles, by `MIN_VERSION_ghc`, on each GHC version Lattice supports
- [ ] #2 CI compiles the plugin per GHC
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
