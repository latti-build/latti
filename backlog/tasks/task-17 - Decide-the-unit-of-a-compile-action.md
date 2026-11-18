---
id: TASK-17
title: Decide the unit of a compile action
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:12:00Z'
labels:
  - engine
milestone: m-0
dependencies:
  - TASK-15
type: spike
ordinal: 66000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
One GHC invocation writes `.hi`, `.o` and their dynamic twins together. Whether a compile action is one module, or one module in all its ways (`DESIGN.md` §16, item 9). Two-way: the store is a cache and its format can bump. Settled at M0, after measuring on the per-module build (TASK-15).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 What multi-output looks like when GHC writes `.hi` and `.o` together is shown on the per-module build
- [ ] #2 The cost of one action per module against one per module in all its ways is measured
- [ ] #3 `DESIGN.md` §11 states the unit of a compile action, as planned; §16 item 9 is closed, with every reference to it fixed
- [ ] #4 Actionable feature tasks are created for what the answer changes in the per-module build
<!-- AC:END -->
