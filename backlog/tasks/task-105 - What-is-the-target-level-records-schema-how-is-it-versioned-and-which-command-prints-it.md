---
id: TASK-105
title: >-
  What is the target-level record's schema, how is it versioned, and which
  command prints it?
status: To Do
assignee: []
created_date: '2026-11-24T07:59:34Z'
updated_date: '2026-11-30T09:11:01Z'
labels:
  - cli
  - planning
dependencies: []
priority: low
type: spike
ordinal: 177000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
What a tool other than latti reads of a plan: the configured units as data, the inventories of their sources and their providers (`DESIGN.md` §8, "The target-level record", which is a sketch; §13). An editor integration, a Buck2 or Nix importer, or a script that wants to know what a project is made of has nothing to read today: `latti plan`'s JSON is the action graph printed, with no promise to a reader outside latti.

Nothing in `latti` is blocked: the session (§13) reads the configured unit from inside. Until a schema is published, the configured unit (`Latti.Unit`) is the value the record would render, and can change freely.

To settle: the schema, and how a change to it is versioned; whether it also prints the unconfigured graph, for a tool that configures the units itself; and the command. For the command the options are one of its own, as `cargo metadata` is; a format of `latti tree`; or a level of `latti plan`. `latti tree` is the target-level query and has a spike of its own (TASK-42): the command is decided by whichever of the two is taken up first, and the other follows it.

One-way: a published schema and a command's name are what other tools are written against. It settles when a first tool outside latti reads it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §8 has the record's schema and how a change to it is versioned
- [ ] #2 `DESIGN.md` §13 has the command that prints it
- [ ] #3 Tasks are created for what the answer makes possible
<!-- AC:END -->
