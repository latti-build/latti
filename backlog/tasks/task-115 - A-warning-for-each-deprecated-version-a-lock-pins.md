---
id: TASK-115
title: A warning for each deprecated version a lock pins
status: To Do
assignee: []
created_date: '2026-11-24T08:54:50Z'
updated_date: '2026-11-30T09:19:08Z'
labels:
  - solver
  - cli
milestone: m-6
dependencies:
  - TASK-116
type: feature
ordinal: 187000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §5 has every command that plans from a lock warn of each entry from the index whose version is outside its package's preferred range, each time it runs, and say how to move the package. A version is usually deprecated after the lock was written, and the people who build from a lock are not only the one who wrote it; `latti` says nothing.

The range is the one the local index holds at its newest entry, not at the lock's index state, which would never show a deprecation made since. With a lock, planning reads only the versions the lock pins (`Latti.IndexByVersion`, which leaves `packagePreferences` empty), so that lookup has to carry each package's range for the warning to read no more of the index than planning does.

The design names `latti upgrade PKG` as how to move a package, which is not designed (TASK-126). Until it exists nothing moves one locked package but deleting `latti.lock`, which moves every package. A `constraints:` entry that rules the version out is the other way the design gives, and the warning names it until `latti upgrade` exists.

Depends on TASK-116: a `constraints:` entry does not move a locked package while a lock is not checked against the project's constraints, so the edit the warning names would not work when followed.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `build`, `test`, `run`, `plan` and `lock`, planning from a lock, warn once for each entry from the index whose version is outside its package's preferred range at the local index's newest entry
- [ ] #2 The warning names the package, the version and the range, and a command or an edit that moves the package, which works when followed
- [ ] #3 It is a warning under `--locked` too, changes no exit status, and is a message of `--message-format json`
- [ ] #4 With a lock, the warning reads no more of the index than planning does
- [ ] #5 A test plans from a lock that pins a version deprecated after the lock's index state, and checks the warning
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
