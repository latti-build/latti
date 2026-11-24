---
id: TASK-105
title: 'Design the target-level record: its schema and its command'
status: To Do
assignee: []
created_date: '2026-11-24T07:59:34Z'
labels:
  - cli
  - planning
dependencies: []
type: spike
ordinal: 177000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
What a tool other than latti reads of a plan: the configured units as data, the inventories of their sources and their providers (`DESIGN.md` §8, §13).

To settle: the schema, and how a change to it is versioned; whether it also prints the unconfigured graph, for a tool that configures the units itself; and the command, one of its own as `cargo metadata` is, a format of `latti tree` (TASK-42), or a level of `latti plan`.

One-way: a published schema and a command's name are what other tools are written against. It settles when a first tool outside latti reads it; the session (§13) reads the configured unit from inside and does not wait for it. Until then the configured unit (TASK-53) is designed as the value the record renders, and can change freely.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §8 has the record's schema and how it is versioned, and §13 the command that prints it
- [ ] #2 Actionable tasks are created for what the answer changes, and whatever depended on this spike depends on them
<!-- AC:END -->
