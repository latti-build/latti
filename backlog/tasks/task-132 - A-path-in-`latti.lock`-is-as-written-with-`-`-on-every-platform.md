---
id: TASK-132
title: A path in `latti.lock` is as written, with `/` on every platform
status: To Do
assignee: []
created_date: '2026-11-30T09:05:06Z'
updated_date: '2026-11-30T09:12:46Z'
labels:
  - graph-constructor
dependencies: []
type: enhancement
ordinal: 116700
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A path written in a file that machines share is not a path of the platform (`DESIGN.md` §14, *Paths, text and order*): in `latti.lock` (§5) it is its segments as written, in UTF-8, with `/` between them. `Latti.Lock`'s `SourcePath` holds a `FilePath`, the type of a path of the platform. `Latti.Locking.projectRelative` makes it from a workspace package's directory, split by the platform's rules and joined with `/`; the lock's reader takes whatever follows `path` as it is; and nothing turns it back into a path, since a locked workspace package is matched by its name.

So the value is right by how one function happens to build it, and no test says that a lock written on Windows is the lock written on Linux for the same project, which is what a committed lock used from both needs. A type for a path as written makes the form the type's, and gives §14's one place where such a path becomes an `OsPath` somewhere to be.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `SourcePath` holds a path as written, its segments with `/` between them, in a type of its own: no `FilePath`, and no way to make one with `\` as a separator or with an empty or `.` segment
- [ ] #2 The `lock` suite shows that a workspace package's directory given with the platform's separators, with a trailing or a doubled one, is written as the same `source: path` value on Windows and on POSIX, and reads back equal
- [ ] #3 `latti.lock` of this repository is written back unchanged
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
