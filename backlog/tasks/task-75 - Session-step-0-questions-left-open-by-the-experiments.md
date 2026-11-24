---
id: TASK-75
title: 'Session step 0: questions left open by the experiments'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T13:22:05Z'
labels:
  - session
dependencies: []
type: spike
ordinal: 143000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The experiments recorded in `DESIGN.md` §13 left questions open, and steps 4 to 6 (TASK-79, TASK-80, TASK-81) follow the answers. Scratch work with hand-made unit files, as in the experiments; no code in the repository; about a day. Each answer goes into `DESIGN.md` §13.

The first question decides whether the helper returns one session for every file or a different answer for those files. The last decides the session's one way (TASK-80).

Context for the session's steps (the `session` tasks). A sketch: the session is undecided in `DESIGN.md` §13, which names this task, a multiple-home-unit session made from the plan, with `latti repl` and `latti ide hie-bios` as its two consumers. The prototype's inherited code stays as it is where the session can use it; everything new is `Latti.*`. A step that adds modules to `latti.cabal` rewrites the bootstrap export in the same commit, since the module list is in the plan. Nothing changes what `latti build` produces, except TASK-76, which makes it wait for another latti on the same project.

The session holds nothing up, and meets planning in the engine in two places. TASK-78's function is the one a unit's analysis as a planning task (TASK-59) is made of, whichever lands first. TASK-80's unit files are rendered from Lattice's own configured unit (`Latti.Unit`; `DESIGN.md` §8, §13), as the build's commands are.

What exists. The compile of a component is data: the `Compile` step of `Latti.Action` holds its command, rendered by `Latti.Analysis.Ghc.ghcCommand` from the component as the unit holds it (`Latti.Unit`), how it is linked and what the compile adds (a `GhcInvocation`, in `Latti.Analysis.GhcStep.GhcStep`), made by `Latti.Analysis.Component.componentActions` from the unit's setting (`Latti.Analysis.Setting.unitSetting`), its programs and the inventory of its sources (`Latti.Analysis.Sources.inventory`). The setting takes how the components are linked from the unit's projected `LocalBuildInfo` (`Latti.Provider.localBuildInfo`). One caller makes that list, `Latti.Export.inLibraryGraph`, from the unit record; `latti build` runs the graph the export makes. `Latti.Run` has the spawn, the exit status and the environment file a fallback needs.

After M0. The session is a consumer of the plan and the actions, so M0 changes its internals and not its interface: once the engine schedules modules, "every action before the compile" becomes "every action the home units' module compiles depend on", and the unit files stay as they are.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Answered: what ghcide does with a file that no unit of the returned session contains (a script, a Simple package's `Setup.hs`): whether it reports it, adds it to some unit, or breaks the session
- [ ] #2 Answered: a library, its test suite and an executable of one package as three home units (`with-split`): several units with a `Main`, and a package's components depending on its own library
- [ ] #3 Answered: Template Haskell in one home unit that runs code from another, in HLS and in `ghci`
- [ ] #4 Answered: C sources in a home library, their objects given on the command line, used through Template Haskell and from the GHCi prompt; and a C source that includes a `foreign export` stub, which exists only after the Haskell compile
- [ ] #5 Answered: HLS over the `backpack` fixture's session (it typechecks in GHC; HLS is untested)
- [ ] #6 Answered: what HLS does when the bios program fails, and whether it reloads when a file in `HIE_BIOS_DEPS` changes after a failure (a `.cabal` file being edited fails to parse half of the time)
- [ ] #7 Answered: the interpreter's way: whether a session on this machine's dynamic GHC loads the dependencies' shared libraries as built (`-static -dynamic-too`), and what fails if a dependency was built without them
- [ ] #8 The session's design in `DESIGN.md` §13 has every answer
- [ ] #9 Session steps 4 to 9 (TASK-79 to TASK-84) are rewritten to follow the answers, each actionable as written, and tasks are created for what the answers add
<!-- AC:END -->
