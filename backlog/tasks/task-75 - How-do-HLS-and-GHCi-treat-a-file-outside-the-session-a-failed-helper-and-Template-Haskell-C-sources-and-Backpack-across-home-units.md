---
id: TASK-75
title: >-
  How do HLS and GHCi treat a file outside the session, a failed helper, and
  Template Haskell, C sources and Backpack across home units?
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:11:39Z'
labels:
  - session
dependencies: []
type: spike
ordinal: 143000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The session (`DESIGN.md` §13, "The session, `latti repl` and the editor helper") is a set of home units given to GHC as one `-unit @file` each, by `latti repl` and by the editor helper, `latti ide hie-bios`.

What is measured (GHC 9.12.2, HLS 2.14.0.0, unit files written by hand from `latti plan --format json`): two libraries as home units typecheck in GHC and in HLS; HLS calls the `bios` program once for files of both and reports a change in one as an error in the other with nothing rebuilt; a session with a Backpack instantiation typechecks in GHC with `-fno-code -fwrite-interface` and fails with object code or bytecode.

Five points are not measured. Each is what HLS or GHCi does in a case neither documents, so it is found by running them, and the work that follows it cannot be written as a task until then:

- A file that no unit of the session contains. Options: the helper answers every file with the session, or gives such a file the `latti run ghci` environment as flags.
- A helper that fails. A `.cabal` file being edited fails to parse half of the time. Options: writing the dependencies before planning is enough for HLS to ask again, or the helper must answer something on failure.
- Template Haskell in one home unit that runs another's code. It decides whether a session needs code for some home units, and in which way.
- C sources of a home unit. Options: the session compiles them to objects before GHC starts and names the objects in the unit file, or leaves them to GHC; a C source that includes a `foreign export` stub cannot be compiled before the Haskell module is.
- A Backpack instantiation in HLS. Options: the helper supports Backpack, with cabal's model in the session (the indefinite unit, one definite unit per instantiation, the implementing unit, all home), or refuses it as `latti repl` does.

Sections touched: §13, and the Backpack item of §2, which names this spike. Two-way: each answer changes what a command answers for some files or projects, and can change between releases. Blocked: the helper's answer for a file of no component, home units with C sources or with Template Haskell across units, and Backpack in the editor. The rest of the session does not wait for it.

Scratch work with unit files made by hand; no code in the repository; about a day.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Answered: what ghcide does with a file that no unit of the returned session contains (a script, a Simple package's `Setup.hs`): whether it reports it, adds it to some unit, or breaks the session
- [ ] #2 Answered: what HLS does when the bios program fails, and whether it reloads when a file in `HIE_BIOS_DEPS` changes after a failure
- [ ] #3 Answered: Template Haskell in one home unit that runs code from another, in HLS and in `ghci`
- [ ] #4 Answered: C sources in a home library, their objects given on the command line, used through Template Haskell and from the GHCi prompt; and a C source that includes a `foreign export` stub, which exists only after the Haskell compile
- [ ] #5 Answered: HLS over the `backpack` fixture's session, which typechecks in GHC
- [ ] #6 `DESIGN.md` §13 has every answer, and no line of `DESIGN.md` names this spike
- [ ] #7 The work held for these answers (the helper's answer for a file of no component, Template Haskell and C sources across home units, Backpack in the editor) is promoted or split into tasks, each actionable as written
<!-- AC:END -->
