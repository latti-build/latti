---
id: TASK-152
title: The lock reader refuses a platform it does not know
status: To Do
assignee: []
created_date: '2026-11-30T13:08:30Z'
updated_date: '2026-12-02T06:05:03Z'
labels:
  - solver
milestone: m-12
dependencies: []
type: enhancement
ordinal: 189500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti.lock` names the platforms it covers in its `platforms:` header, and its reader takes any `ARCH-OS` pair for one: Cabal's parser reads a name it does not know as an operating system or an architecture of its own. So a misspelt entry is a platform nobody runs, and the reader says nothing.

Observed: with the header of a lock edited to `platforms: x86_64-linus`, `latti lock --locked` fails with `latti.lock covers x86_64-linus, not x86_64-linux`, which reads as a lock for another machine and not as a misspelling; `sparc-plan9` is taken the same way. A value that is no pair at all (`not a platform`) is refused with its line, as it should be.

It costs little while a lock covers one platform, since `latti lock` rewrites the header. Once a lock covers every declared platform (TASK-29), a misspelt entry is a platform the lock claims to cover and no machine checks. A hand-edited lock and a lock written by a newer `latti` are where it comes from.

The names Lattice knows are Cabal's for an architecture and for an operating system, each in the one spelling Cabal prints (`aarch64`, `x86_64`, `linux`, `osx`, `windows`), with no alias: `arm64`, `darwin` and `mingw32` are not names (`DESIGN.md` §4, `platforms:`; §5, "Declared platforms"). `latti` writes the header in those spellings, so the reader refuses anything else. The project file's `platforms:` field refuses the same names (TASK-155).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A lock whose `platforms:` header holds an architecture or an operating system Lattice does not know is refused, with the file, the line and the entry
- [ ] #2 The `lock` suite pins the message for a misspelt operating system and for a misspelt architecture
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
