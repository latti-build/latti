---
id: TASK-25
title: Which project-file field names a snapshot?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:12:48Z'
labels:
  - solver
  - project
dependencies: []
priority: low
type: spike
ordinal: 106000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §5 has snapshots in the ordered list of package sources, below the project's own entries and above the Hackage index, and §4 says that a snapshot is a set of packages, not a dependency, so it does not belong in `dependencies:` and needs a field of its own. That field is undecided, and §4 names this spike for it. Its name and syntax are one-way once documented, since they are written into committed project files.

It blocks reading Stackage snapshots as a package source, and nothing else. §15 lists snapshots as deferred, and nothing needs one today: with a lock, `latti` plans without solving (§5, "The lock is authoritative"), which is what a snapshot alone gives. §5 already says how a snapshot resolves: alone, resolution is trivial and the solver is a check; above the index, its version is tried first. What is left is the field, and what the lock's header records of a snapshot (§5: "the snapshot with its hash").

What the others do: stack names one snapshot in `stack.yaml` (`snapshot:`, a name such as `lts-22.4`, a URL or a path) and layers `extra-deps` over it; cabal-install has no snapshots and reads a Stackage `cabal.config` of constraints through `import:`, which §4 rejects; cargo and uv have no equivalent.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §4 has the field that names a snapshot: its name, what an entry may be (a name, a URL, a path) and whether more than one is allowed
- [ ] #2 `DESIGN.md` §5 says what the header of `latti.lock` records of a snapshot
- [ ] #3 Tasks are created for what the answer makes possible: a Stackage snapshot read as a package source
<!-- AC:END -->
