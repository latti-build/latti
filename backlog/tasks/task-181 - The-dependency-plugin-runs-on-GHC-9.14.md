---
id: TASK-181
title: The dependency plugin runs on GHC 9.14
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T05:00:16Z'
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
Two compilers are in play, and they are separate questions. The compiler `latti` is compiled with is the repository's own choice: one version, GHC 9.12.2, which can stay fixed. The compiler `latti` drives is the project's, the one `-w` or `with-compiler:` names or the `ghc` on `PATH` (`latti/README.md`, "The compiler is not chosen from the lock"), and a build tool has to drive more than one version.

What ties `latti` to a version of the compiler it drives is the dependency plugin. It is compiled against the project's GHC, and its source is written against GHC 9.12's API alone (`Latti.Plugin.pluginRunsOn`; `latti/helpers/Latti/Plugin/MakeDeps.hs` has no `MIN_VERSION_ghc`). On any other compiler the discovery edge is `ghc -M`, which gives no per-module options, package dependencies or preprocessor. `DESIGN.md` §10 has the source cover a range of GHC versions through `MIN_VERSION_ghc`, each compiled in CI.

The range starts with the latest series, GHC 9.14, beside 9.12, which `latti`'s own build drives. An older series, 9.10 or before, is added only if it is worth doing, and nothing holds a place for it until then.

Who benefits: a project on the current GHC, which gets the module graph the design builds on.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The plugin's source compiles against GHC 9.12 and GHC 9.14, by `MIN_VERSION_ghc`, and `latti` runs it as the discovery edge of a workspace component on both
- [ ] #2 `latti`, compiled with GHC 9.12.2, builds a `latti-projects` fixture with GHC 9.14 as the project's compiler, and the fixture's plan has the plugin's module-graph node
- [ ] #3 CI compiles the plugin with each GHC series it covers, and runs that case
- [ ] #4 `latti/README.md` says which GHC series the plugin covers, and that the compiler `latti` is built with is not the one it drives
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
