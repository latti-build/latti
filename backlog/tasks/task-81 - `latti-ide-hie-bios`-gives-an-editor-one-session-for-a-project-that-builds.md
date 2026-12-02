---
id: TASK-81
title: '`latti ide hie-bios` gives an editor one session for a project that builds'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T03:59:21Z'
labels:
  - session
  - cli
milestone: m-11
dependencies: []
type: feature
ordinal: 149000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Someone editing a latti project has no editor support unless they also keep a cabal build of it: haskell-language-server asks a hie-bios cradle for GHC's arguments, and latti has no command that gives them. `latti ide hie-bios [FILE]` is a hie-bios `bios` program (`DESIGN.md` §13, "The session, `latti repl` and the editor helper"): a new command group, `ide`, with one command, following the `cli-guidelines` skill. It answers with one session of multiple home units, a `-unit @file` per home unit, made from the plan with the flags the build uses, so that an error in one component shows in its dependents with nothing rebuilt.

This is the first slice of the session, and it fixes what every later one shares: which units are home, and the unit files. Two rules of the design are relaxed in it, and `latti/README.md` ("Is it the design?") says so:

- The home units are built with everything else before the answer is given, so a project that does not compile gets no answer. HLS asks once per session, not per edit, so the helper serves a tree that builds when the editor starts. TASK-140 lifts this.
- Every file gets the same answer, the session, whether or not a home unit contains it. TASK-143 gives Setup scripts and the files of Custom and Hooks packages their own answers.

What has been measured (`DESIGN.md` §13; GHC 9.12.2, HLS 2.14.0.0, unit files written by hand from `latti plan --format json`): with `latti-parsing` and `cabal-parsing-description` as two home units and `latti-parsing`'s own db off the stack, HLS calls a `bios` program once for files of both packages, makes one session, and reports a renamed export of one as an error in the other with nothing rebuilt. Not measured: a library, its test suite and its executable as three home units, two of them with a `Main`. cabal does this (`cabal repl --enable-multi-repl test:suite lib:pkg`, `cabal/doc/internal/multi-repl.md` in the cabal checkout), and the `with-split` fixture is that case.

What exists:

- The compile of a component is data: the `Compile` step of `Latti.Action` holds its command, rendered by `Latti.Analysis.Ghc.ghcCommand` from the component as the unit holds it (`Latti.Unit`), how it is linked, and what the compile adds (a `GhcInvocation`). A unit file is those options without what a compile adds or the build's profile sets: the mode, the output directories, the way and its suffixes, the optimisation level, the job count and the verbosity.
- `Latti.Analysis.Ghc` renders `-package-id`, the package-db stack, `-this-unit-id`, `-this-component-id` and `-instantiated-with`. It has no `-unit @file`, `-working-dir` or `-this-package-name`, which need GHC 9.4. `-working-dir` is the unit's package directory, against which GHC resolves relative source and include paths. Without `-this-package-name` a `PackageImports` import of a home unit finds nothing, and this repository has such imports (`import "latti-parsing"` in `latti/src/Latti/Lock.hs` and in `cabal-parsing-description/src/Distribution/PackageDescription/Flat.hs`).
- The package-db stack of a unit file is the per-unit dbs of the units that are not home, never a home unit's own: a workspace unit's id has no source hash, so the home unit and the built unit have one id.
- A unit file is a response file, so its arguments go through `Latti.ResponseFile.escapeResponseFileArg`; every Windows home directory with a full name has a space in it.
- One caller makes a unit's setting (`Latti.Analysis.Setting.unitSetting`), each component's inventory (`Latti.Analysis.Sources.inventory`) and its actions (`Latti.Analysis.Component.componentActions`): `Latti.Export.inLibraryGraph`, inline (`latti/src/Latti/Export.hs`, lines 945 to 1029), with the configure action's `.buildinfo` joined for a Configure unit, from the `LocalBuildInfo` it projects on the way (`Latti.Provider.localBuildInfo`). The session reads the same values, and so does a unit's analysis as a planning task (TASK-59), so they come from one function.
- `Latti.Orchestration.buildSelected` builds a selection, and `latti build` with no targets selects every component of every workspace package. `planProject` writes the lock as `build` does.

The home units. No unit that is not home may depend, transitively, on a home unit (GHC's closure rule, `DESIGN.md` §13), so every unit on a dependency path between two home units is home too. Only a workspace package's components that build in-library can be home here; a Custom or Hooks workspace package builds through its Setup executable and is built like a dependency. The selection is a pure function over an adjacency map and what each unit is, so that its tests need no plan.

The dependencies written to `HIE_BIOS_DEPS` are the inputs of planning's first two stages. Standard error is what HLS logs. The session is not an action graph, so `latti plan` gains nothing. A module added to `latti.cabal` is in the plan, so the bootstrap export is rewritten in the same commit.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `latti ide hie-bios [FILE]` takes the file from `HIE_BIOS_ARG`, else the argument, and writes the arguments to `HIE_BIOS_OUTPUT`, else to standard output; messages go to standard error
- [ ] #2 The dependencies (every workspace package's `.cabal` file, `cabal.project`, `latti.lock`) go to `HIE_BIOS_DEPS` when it is set, written before planning, so that they are there when planning fails
- [ ] #3 Every file gets the session: a `-unit @file` per home unit; the home units are every component of every workspace package that builds in-library, test suites and benchmarks included
- [ ] #4 `with-split`: a library module, the test suite's main and the executable's main get one session, and `ghc --make -fno-code` with those arguments succeeds
- [ ] #5 `with-split`: after an edit to the library that breaks the test suite, `ghc --make -fno-code` with the same arguments fails in the test suite's module, with nothing rebuilt
- [ ] #6 From an empty build directory, the call builds every unit that is not home, with the build's own actions
- [ ] #7 Each unit file is written to `.latti/cache/session/` under its digest; a second call writes the same arguments byte for byte and leaves `latti.lock` unchanged
- [ ] #8 A unit file holds the component's options as `Latti.Analysis.Ghc` renders them for its compile, without what a compile adds, with `-working-dir` and `-this-package-name`; a test in `cabal test` renders each new argument, and one escapes an argument that is a path with a space
- [ ] #9 A unit that GHC's closure rule would make home and that is not a component of a workspace package built in-library (a unit from a repository, a Custom or Hooks package, a unit of the compiler's db) is an error naming it; tests cover the `p → q → r` example of GHC's guide and a Custom package on a path between two home units
- [ ] #10 `latti plan` and the exports are unchanged (`mise run export-diff`); `Latti.Export.inLibraryGraph` and the session take a unit's setting, components and inventories from one function
- [ ] #11 The repository's `README.md` has the `hie.yaml`, and the `with-ghc:` line a project with `with-compiler:` needs; `latti/README.md` lists the command and where it departs from `DESIGN.md`
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
