---
id: TASK-53.2
title: A unit's components as data, and the GHC commands rendered from them
status: Done
assignee:
  - '@claude'
created_date: '2026-11-24T09:19:04Z'
updated_date: '2026-11-24T10:31:13Z'
labels:
  - planning
dependencies: []
parent_task_id: TASK-53
type: enhancement
ordinal: 191000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The second step of TASK-53. A component's options are data only as Cabal's `GhcOptions`, made for each action from `Latti.Analysis.UnitOptions`, Cabal's `BuildInfo` and the component's `ComponentLocalBuildInfo`; the steps read options back from that record. The unit holds each component's modules, sources and options, from the package model, and the compiles, the extra sources' compiles and the links are rendered from it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A unit's component holds its modules, source directories, language and extensions, the options of each tool and its C and other sources, from the configured package model, with rooted paths
- [x] #2 `Latti.Analysis.Compile`, `ExtraSources`, `Link` and `Component` render each GHC command from the unit; no `GhcOptions` is made, and no step reads an option back from a command
- [x] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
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
1. `Latti.Root`: the roots of a rooted path, out of `Latti.Export`, so that the unit can name the package's sources.
2. `Latti.Unit`: a unit's components, from the configured package model: name, kind (a library's exposed modules and signatures, an executable's main file), and the build fields with every path rooted. `Latti.Unit.Planned` makes them.
3. `Latti.Analysis.Linked`: what Cabal's Backpack configure links for a component (unit id, instantiation, the units it sees with their renamings), read off the inherited record once, as a value of Lattice's own.
4. `Latti.Analysis.Ghc`: one GHC invocation as what the action adds (mode, way, outputs, inputs), and the one function that renders a command from the component, its links and the invocation, in the order Cabal's renderer has.
5. `Compile`, `ExtraSources`, `Link` and `Component` over those, with what the analysis adds to a component in one place: the profile's extra directories, what `pkg-config` says, a Configure package's `.buildinfo`, a tarball's shipped `dist/`, a test suite's generated-code directory. The Setup executable's compile is rendered the same way.
6. While it is written, the old steps stay beside the new and every component's two action lists are compared; then `GhcOptions`, `GhcStep` and `UnitOptions` go.

Foreign libraries are not rendered: the package model holds none (`DESIGN.md` §15), so the inherited branches for them never ran.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Checked against the executable of main at de6adc6: `sh bootstrap/export-diff.sh OLD NEW` reports no difference in the exports of 9 projects. Beyond the fixtures, haskell-language-server 2.15.0.0 planned from one lock by both executables: the JSON export (341 units, 33 MB) is byte-identical, and so is the Ninja export (4,104 edges) once the output directory's name is the same. `cabal build all` and `cabal test all`: 14 suites pass. `latti-projects`: the 8 fixtures are ok. The committed export is rewritten for the changed module list, and `bootstrap/check.sh`, run in a copy of the tree, reports the fixpoint.

No in-process comparison of the old and the new steps was kept: the two executables' exports over the same projects are that comparison, and the old modules could not stay beside the new without keeping `GhcOptions`.

latti's profile is fixed (no project field sets profiling, coverage, a fully static executable or bytecode libraries), so those branches of the renderer are ported argument for argument and not exercised by any export.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
A unit holds its components (`Latti.Unit.Component`): the package model's component configured, as its kind (a library's exposed modules and signatures, or a program) and its build fields, with paths rooted at the package's sources (`Latti.Root`, moved out of `Latti.Export`) or, for a system directory, unrooted. `Latti.Unit.Model.componentsWith` makes them from the configured model, joining the profile's extra search directories and whatever its caller joins at the model's level, where the join is already cabal's.

`Latti.Analysis.Setting` replaces `UnitOptions`: the compiler, programs, directories, db stack and dependency records, and the unit's components each with what the analysis joins (what `pkg-config` says; a Configure package's `.buildinfo`, which `InLibrary.configureAction` now also returns as the model read it) and as linked (`Latti.Analysis.Linked`, read once off Backpack's `ComponentLocalBuildInfo`). `Latti.Analysis.Ghc` has `GhcInvocation`, what one action adds, and `ghcCommand`, the one renderer, in the order of Cabal's `renderGhcOptions`. `Compile`, `ExtraSources`, `Link` and `Component` are rewritten over them; the Setup executable's compile is `setupCompileCommand`. `Latti.Analysis.GhcOptions` and `UnitOptions` are gone, and nothing in `Latti.*` makes a `GhcOptions`.

Not rendered any more: a foreign library's link (the model holds none) and prefix-relative runtime paths (a relocatable build is refused before).

Exports byte-identical on the 9 projects and on HLS; tests, `latti-projects` and the bootstrap fixpoint pass.
<!-- SECTION:FINAL_SUMMARY:END -->
