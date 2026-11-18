---
id: TASK-2
title: Planning in the engine in latti
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - engine
dependencies: []
type: task
ordinal: 10000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Planning is tasks in the engine, in four stages (`DESIGN.md` §8 and §11, "Planning tasks"; partial, and the departure is in §17). It lands stage by stage, as the inherited code of a stage is replaced by Lattice's own, written as tasks; a stage is not wrapped in a task while its code still reads the file system by itself. It is the engine's self-tracking (`DESIGN.md` §11): the `.cabal` files, the project file, the lock and the toolchain are inputs of planning.

Built: `latti-engine` has the task layer (`Latti.Engine.Task`): keys, inputs, a task as rounds of declared needs, and a runner that claims or waits for a key and fetches a round concurrently, with no trace and no kept value. The first stage's reading, the project file and the workspace `.cabal` files, is tasks (`Latti.Workspace`).

Why first. Other work is written against this: the configured unit is a type every later item holds, and the stages are the tasks planning is made of. Done late, each is done over in whatever was built on the old shape. So the configured unit and the stages as tasks, with their traces, come before the per-module split (TASK-15).

Order. Lattice's own configured unit (TASK-2.1) comes first, before any trace: it is plain code, a function of the resolved plan and the configured package models, and needs no task to be written. Everything that reads a unit is written against it, the analysis, the session (TASK-7) and the stages as tasks, so each is written once, and it takes the place of the inherited planner's node. The stages are then wrapped as tasks in their own order, each needing the one before it to be a task.

Measurement. Each subtask but the last (TASK-2.9) leaves the exports byte-identical (`mise run export-diff`), and is measured as the engine's no-op check is (TASK-6). A share quoted in a subtask is of the allocation of a no-op `latti build`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §8 and §11 mark planning tasks implemented, and §17 lists no departure from them
- [ ] #2 A no-op `latti build` checks planning's inputs, reads the kept build graph and plans nothing
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 Every subtask is done or archived
<!-- DOD:END -->
