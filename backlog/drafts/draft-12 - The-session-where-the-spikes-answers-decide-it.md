---
id: DRAFT-12
title: The session where the spike's answers decide it
status: Draft
assignee: []
created_date: '2026-11-30T09:05:19Z'
updated_date: '2026-11-30T09:13:42Z'
labels:
  - session
dependencies: []
type: feature
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Held until TASK-75 answers: each part follows what HLS or GHCi turns out to do, so none can be written as a task yet. On promotion it is split, one task per outcome, and each part depends on the task that makes what it extends.

- **A file that no component contains** (a script). `latti ide hie-bios` (TASK-81) answers every file with the session. What such a file gets follows the spike's first answer: the session still, or the `latti run ghci` environment as flags (the environment file's dbs and `-package-id`s) with the file as the target (`DESIGN.md` §13). TASK-143 gives the session the unit each file belongs to.
- **The helper after a failure.** Whatever the second answer adds to TASK-81, which already writes `HIE_BIOS_DEPS` before planning.
- **Template Haskell across home units, and C sources in a home unit**, in the editor and in `latti repl` (TASK-82). The `multi` fixture (TASK-141) gains a C source and a splice that runs another unit's code. The session's preparation (TASK-140) compiles the extra sources as the answers say they must be.
- **Backpack in the editor.** The helper's session for the `backpack` fixture: the indefinite unit, one definite unit per instantiation (the component again, with `-this-component-id` and `-instantiated-with`), and the implementing unit, all home (`DESIGN.md` §13, "Backpack"). `latti repl` refuses such a session either way.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A file that no component contains gets what TASK-75 found
- [ ] #2 `multi` gains a C source and Template Haskell that crosses units, and its session loads in HLS and in `latti repl`
- [ ] #3 `backpack`: the helper's session typechecks, and a test of the home-unit selection covers Backpack
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
