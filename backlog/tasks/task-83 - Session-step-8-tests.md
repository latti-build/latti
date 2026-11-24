---
id: TASK-83
title: 'Session step 8: tests'
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:55Z'
labels:
  - session
dependencies:
  - TASK-81
  - TASK-82
type: chore
ordinal: 151000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The session's tests, beyond step 2's rendering (TASK-77) and step 4's selection (TASK-79) in `cabal test`: `latti-projects` over the fixtures, two new fixtures, and a local script over HLS itself. `harness/hls-session` is local only, not CI, like the harnesses.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `with-split`: `latti ide hie-bios` on a library module, the test suite's main and the executable's main gives one session, and `ghc --make -fno-code` with those arguments succeeds
- [ ] #2 `with-split`: an edit to the library that breaks the test suite fails that compile with nothing rebuilt; a module the test suite imports from the library's `other-modules` fails, as it fails `latti build`
- [ ] #3 `with-split`: `latti repl` with a script on standard input evaluates a library function and exits with ghci's status
- [ ] #4 `configure`: the session sees what the `.buildinfo` adds
- [ ] #5 `custom` and `hooks`: `Setup.hs` and `SetupHooks.hs` get flags that typecheck them; a file of the package's library gets step 6's error
- [ ] #6 `backpack`: the helper's session typechecks; `latti repl` refuses, naming the instantiation
- [ ] #7 A new fixture, `multi`: two packages, one importing the other with `PackageImports`, a sublibrary, `reexported-modules`, a C source, and Template Haskell that crosses units
- [ ] #8 A new fixture for the closure rule: a project package that overrides a Hackage package another dependency of the project depends on, so the session makes that dependency home
- [ ] #9 `harness/hls-session` runs `haskell-language-server` headless over a fixture and over this repository, with `hie.yaml` pointing at the helper, and checks that every file loads
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
