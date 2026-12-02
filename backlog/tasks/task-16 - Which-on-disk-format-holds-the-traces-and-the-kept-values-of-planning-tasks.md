---
id: TASK-16
title: Which on-disk format holds the traces and the kept values of planning tasks?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-12-02T04:00:43Z'
labels:
  - engine
dependencies:
  - TASK-15
type: spike
ordinal: 65000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine` keeps its traces in one CBOR file, loaded whole and written whole on every run (`latti-engine/README.md`, "Limits, known"). `DESIGN.md` §11 leaves the on-disk format of the trace database undecided, and the same database holds the planning tasks' traces and their values in serialised form (TASK-54). The candidates are WiredTiger, SQLite and a plain log; likely a single embedded database rather than a journal. Part of the question is whether the kept values share the file with the traces or are files of the store, and in which serialisation, given that a no-op run reads the build graph and nothing else.

What is blocked: a trace database that the builds of several projects write at the same time (`DESIGN.md` §9, §11), which a file written whole by each run does not allow, and the place where the kept values of planning tasks end up. It cannot be answered without measuring, because what the database must store and how fast it must be follow from the traces of a real build: one per module once workspace components compile per module (TASK-15), and the planning values once they are kept (TASK-54). A measurement taken before those exist undercounts both.

Two-way: the database is a cache, and its format can change with a version bump.

The measurement is taken with the command TASK-166 adds, where it exists.

Depends on TASK-15: the traces the database is measured on are those of a build that compiles one module per action; a measurement before it undercounts them.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 What the database stores (the number and size of the traces and of the kept values) and the time a no-op run and a full build spend in it are measured on this repository's build, and the numbers are in the notes
- [ ] #2 `DESIGN.md` §11 names the backend, in place of the lines that leave the format undecided
- [ ] #3 `DESIGN.md` §11 says where the kept values of planning tasks live, and in which serialisation
- [ ] #4 Tasks are created for what the answer makes possible
<!-- AC:END -->
