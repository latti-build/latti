---
id: TASK-28
title: >-
  Which platforms does a lock cover by default, and which project-file field
  narrows them?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:13:44Z'
labels:
  - project
  - solver
milestone: m-6
dependencies: []
type: spike
ordinal: 77500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §5 ("Universal resolution") has one lock for every declared platform, and says the declared platforms default to Linux, macOS and Windows on x86_64 and AArch64, with a project-file field narrowing the set, as uv's `environments` does. Both the default and the field are undecided (§4 and §5 name this spike), and they are settled together: with the six platforms and no field, a project that reaches `unix` unconditionally cannot lock, since `unix` does not build on Windows. About 690 libraries on Hackage build on Linux and not on Windows, almost all through `unix` (§5, the evidence table's notes).

To settle: the field's name and syntax, and how a platform is spelled in it (the lock's header spells one as Cabal does, `x86_64-linux`); and the default, which is the six platforms, the platform `latti` runs on until the field says otherwise, or the host's operating system on both architectures. The field is one-way: it is written into committed project files, and the `platforms:` header of `latti.lock` records the result. The default is two-way.

It blocks a lock that covers more than the platform that wrote it (TASK-29), and through it the committed Windows bootstrap export (TASK-69). `Latti.ProjectFile` rejects every field it does not read, so no project can try a spelling before it is decided.

What the others do: uv resolves for every platform by default and `environments` narrows the set with markers; cargo's lock always covers every target, and cargo has no notion of a crate that cannot build on one; cabal's freeze file is for the platform that wrote it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §4 has the field that narrows the declared platforms: its name, its syntax and how a platform is spelled in it
- [ ] #2 `DESIGN.md` §5 has the default set of declared platforms, with the reason
- [ ] #3 Tasks are created for what the answer makes possible (`latti` reading the field), and TASK-29 follows the answer
<!-- AC:END -->
