---
id: TASK-155
title: '`latti` reads `platforms:` from the project file'
status: To Do
assignee: []
created_date: '2026-11-30T14:11:53Z'
updated_date: '2026-12-02T06:05:04Z'
labels:
  - project
  - solver
milestone: m-12
dependencies: []
type: feature
ordinal: 77700
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A project that does not support Windows, or that supports a platform outside the default six, has to say so. `DESIGN.md` §4 gives it the `platforms:` field, and §5 makes the declared platforms what one lock covers. `Latti.ProjectFile` refuses the field, as it refuses every field it does not read, so no project can declare its platforms. Once one lock covers every declared platform (TASK-29), a project that reaches `unix` unconditionally and cannot narrow the set cannot lock at all; about 700 libraries on Hackage build on Linux and not on Windows (`DESIGN.md` §5, the evidence).

Who benefits: the author of a project for Linux and macOS only writes one line and locks. One who mistypes a platform is told at the line: Cabal's own parser reads `x86_64-linus` and `arm64-osx` as platforms of their own, which no machine is.

The names are Cabal's for an architecture and for an operating system, each in the one spelling Cabal prints (`aarch64`, `x86_64`, `linux`, `osx`, `windows`); the lock's reader is to refuse the same names (TASK-152). `Latti.ProjectFile` works on the fields of `latti-parsing` and depends on neither `Cabal-syntax` nor the solver.

Reading the field does not change what the lock covers: the solver resolves for the platform `latti` runs on until TASK-29, and `latti/README.md` ("Resolution is for the host platform only") says so until then.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A project whose `cabal.project` has `platforms: x86_64-linux aarch64-linux` is read, where it failed with `field 'platforms' is not supported`; entries separated by whitespace, by commas or by both, over one line or several, give the same declared platforms
- [ ] #2 With no `platforms:` field the declared platforms are the six of `DESIGN.md` §5
- [ ] #3 An empty value, a repeated entry, an entry that is not `ARCH-OS`, a part that is not the name Cabal prints for an architecture or an operating system, and a second `platforms:` field are each an error naming the project file, the line and the entry
- [ ] #4 For `arm64`, `darwin` and `macos` the error names the spelling to use (`aarch64`, `osx`)
- [ ] #5 The project-file test suite pins each of these messages
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
