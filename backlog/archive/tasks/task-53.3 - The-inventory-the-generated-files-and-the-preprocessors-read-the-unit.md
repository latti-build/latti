---
id: TASK-53.3
title: The inventory, the generated files and the preprocessors read the unit
status: Done
assignee:
  - '@claude'
created_date: '2026-11-24T09:19:05Z'
updated_date: '2026-11-24T12:47:40Z'
labels:
  - planning
dependencies: []
parent_task_id: TASK-53
type: enhancement
ordinal: 192000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The third step of TASK-53. After the GHC commands, three parts of the in-library analysis still read Cabal's `PackageDescription` and `LocalBuildInfo`: the inventory of a component's sources (`Latti.Analysis.Sources`), the generated modules and header (`Latti.Analysis.Autogen`), and the preprocessors' invocations (`Distribution.Simple.PreProcess`).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The inventory, the generated files and the preprocessors' invocations are made from the unit
- [x] #2 What still reads the rendered description is Cabal's Backpack configure and the `LocalBuildInfo` of `Latti.Provider`, and `latti/README.md` says so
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
1. `Latti.Analysis.Preprocess`: the invocations of `hsc2hs`, `c2hs`, `alex`, `happy` and the CPP preprocessor from the unit's component, its links, the setting and the unit's programs, argument for argument as `Distribution.Simple.PreProcess` makes them from a `BuildInfo` and a `LocalBuildInfo`.
2. `Latti.Analysis.Sources`: the inventory over the unit's component (its kind, main file, modules, source directories, install-includes) and the unit's package fields (data files, `cabal-version`), with the same lookups.
3. `Latti.Analysis.Autogen`: the generated files from the unit: the package's name, version and descriptive fields from the model, a component's tools from its fields.
4. The small readers of the description after planning (the build type, the executables' names, the data files, a sublibrary's visibility, the revision, the required programs) read the unit.
5. The unit's fields grow by what these read: a program's main file and a test suite's kind, `hsc2hs-options`, install-includes, the tools a component names, the package's build type, revision, data files and `cabal-version`.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Checked against the executable of main at de6adc6: `sh bootstrap/export-diff.sh OLD NEW` reports no difference in the exports of 9 projects, and haskell-language-server 2.15.0.0 (341 units) exports byte-identically, JSON and Ninja, written to one path by both. `cabal build all` has no warning; `cabal test all`: 14 suites pass. The committed export is rewritten for the changed module list, and `bootstrap/check.sh`, run in a copy of the tree, reports the fixpoint. That check and the first `latti-projects` run (8 fixtures ok) were on the executable before the last edit, which made `Latti.Unit.Planned` take the build type and the executables' names from the model; the executable after it was compared again (9 projects, HLS JSON) and its tests run again.

After planning, `unitDescription` is read by `Latti.Provider` alone.

Inherited code removed with its last user: `Distribution.Simple.PreProcess`, `Distribution.Simple.Hpc`, `Distribution.Simple.Build.PathsModule`; `GhcOptions`, its enumerations, its monoid and its renderer from `Distribution.Simple.Program.GHC`; the option functions of `Distribution.Simple.GHC.Internal`; the test code generators and the views of a test suite as an executable from `Distribution.Simple.Build`; the foreign-library names, `objectFilePath` and `exeMainModuleName` from `GHC.Build.Utils`; the autogen directories and module names from `BuildPaths`.

A test suite's `test-code-generators` were never run, the package model not holding the field; the call is gone, and `latti/README.md` says so.

`cabal run latti-projects` on the final tree: the 8 fixtures are ok.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The rest of the in-library analysis reads the unit. `Latti.Analysis.Preprocess` makes the invocations of `hsc2hs`, `c2hs`, `alex`, `happy` and the C preprocessor from the unit's component, its links, the setting and the unit's programs, argument for argument as `Distribution.Simple.PreProcess` did. `Latti.Analysis.Sources.inventory` takes the unit, the setting and the component in place of a `LocalBuildInfo` and a `TargetInfo`, returns where the modules were looked for (`sourcesDirs`) and no Cabal `Component`. `Latti.Analysis.Autogen` renders the generated files from the unit. The unit grew by what these read: a component's kind (a program's main file; a test suite or benchmark Lattice does not build, named as cabal names it), `hsc2hs-options`, install-includes and tool names; the package's build type, `cabal-version`, revision, executables, data files, descriptive fields, whether it has a library, and the programs it needs on the search path. The readers of the description after planning (the build type, the executables, the data files, a sublibrary's visibility, the revision, the required programs) read the unit, so `unitDescription` is read by `Latti.Provider` alone.

The inherited code left without a user is removed, `GhcOptions` and its renderer among it.

Exports byte-identical on the 9 projects and on HLS; tests, `latti-projects` and the bootstrap fixpoint pass.
<!-- SECTION:FINAL_SUMMARY:END -->
