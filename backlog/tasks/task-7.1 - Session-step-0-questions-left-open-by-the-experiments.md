---
id: TASK-7.1
title: 'Session step 0: questions left open by the experiments'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:11:00Z'
labels: []
dependencies: []
parent_task_id: TASK-7
type: spike
ordinal: 38000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The experiments recorded in `DESIGN.md` §13 left questions open, and steps 4 to 6 (TASK-7.5, TASK-7.6, TASK-7.7) follow the answers. Scratch work with hand-made unit files, as in the experiments; no code in the repository; about a day. Each answer goes into `DESIGN.md` §13.

The first question decides whether the helper returns one session for every file or a different answer for those files. The last decides the session's one way (TASK-7.6).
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
- [ ] #9 Session steps 4 to 9 (TASK-7.5 to TASK-7.10) are rewritten to follow the answers, each actionable as written, and tasks are created for what the answers add
<!-- AC:END -->
