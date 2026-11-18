---
id: TASK-16
title: Choose the trace database format
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:11:00Z'
labels:
  - engine
milestone: m-0
dependencies: []
type: spike
ordinal: 65000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-engine` keeps an in-memory map serialised on exit. M0 measures what the trace database must store and how fast it must be, before choosing WiredTiger, SQLite or a plain log (`DESIGN.md` §16, item 10). It holds the planning tasks' traces too, and their values in serialised form (TASK-2.2): whether the values share the file with the traces or are files of the store, and in which serialisation, given that a no-op run reads the build graph and nothing else. Two-way.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 What the database stores and how fast it must be is measured on this repository's build
- [ ] #2 `DESIGN.md` §11 names the backend, and says where the kept values of planning tasks live and in which serialisation, as planned; §16 item 10 is closed, with every reference to it fixed
- [ ] #3 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
