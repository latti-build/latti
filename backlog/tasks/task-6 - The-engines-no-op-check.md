---
id: TASK-6
title: The engine's no-op check
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels:
  - engine
dependencies: []
type: task
ordinal: 31000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
In this repository a no-op build takes about 0.7 s and 1.3 GB for `latti build latti:exe:latti`, and 1.4 s and 2.6 GB for `latti build`, every workspace component (`DESIGN.md` §8, §11; the departure is in §17). Most of it is planning (TASK-2), and a quarter of the allocation of a no-op `latti build` is the engine's check: reading the traces, a twentieth; making the engine's graph, a twelfth; checking it, a tenth. Planning aside, a no-op of `latti:exe:latti` computes about 0.2 s in the engine, and of the workspace about 0.5 s; Ninja parses the bootstrap export, loads its log and stats its files in about 50 ms.

How it is measured. Each subtask is measured after it lands, with both commands, by instructions (`perf stat -e instructions:u`) and by allocation: over ten runs a no-op `latti build` takes from 1.2 s to 2.0 s here, and its instructions vary by a hundredth of a percent. Each subtask is its own commit.

It changes no shape that other work holds: it makes the engine's check cheaper.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §17 lists no departure for the engine's check
- [ ] #2 The notes hold the measurements of a no-op `latti build latti:exe:latti` and of a no-op `latti build` after each subtask
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 Every subtask is done or archived
<!-- DOD:END -->
