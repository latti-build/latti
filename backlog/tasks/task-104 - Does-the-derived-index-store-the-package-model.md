---
id: TASK-104
title: Does the derived index store the package model?
status: To Do
assignee: []
created_date: '2026-11-24T07:59:34Z'
updated_date: '2026-11-30T09:11:01Z'
labels:
  - sources
  - planning
dependencies: []
type: spike
ordinal: 176000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The derived index holds the solver's form of every revision, and a run with a lock parses the `.cabal` file of each pinned revision again to build its package model (`DESIGN.md` §2, §5, §7). A revision never changes, so its model could be stored once, keyed by its tar block like the solver's form.

Three things wait on the answer:

- Cost. Reading the pinned `.cabal` files into the model is about a fortieth of what a no-op `latti build` of this repository allocates (93 pinned packages; `latti/README.md`, "Planning runs whole on every invocation"). Its wall time has not been measured. The configured target graph as a planning task (TASK-58) reads the models of the pinned revisions, and parses none if they are stored.
- Agreement. The solver reads the stored form where the derived index has one, and the planner reads the model, so on a revision the model refuses the two disagree (`latti/README.md`, "An index release the model cannot read"; TASK-108).
- The last `Cabal-syntax` parse. The stored form is `pubgrub-cabal`'s reduction of `cabal-parsing-description`'s reading, made by `latti:cabal-reduce` (`latti/reduce/Latti/DerivedIndex/Reduce.hs`), the one `.cabal` parse by `Cabal-syntax` left in `latti`. Storing the model, with the solver's form a projection of it, removes it.

Options: one stored form, the model, with the solver's form a projection of it; the model beside the solver's form; or neither, and parse every run.

Two-way: the derived index is a cache made from the index, and no format a user sees depends on it. It settles by the wall time of the parse against the no-op target (§8), weighed with the other two reasons.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The wall time of parsing the pinned revisions inside a no-op `latti plan` of this repository is measured, and the number is in the notes beside the allocation share
- [ ] #2 `DESIGN.md` §7 says what the derived index stores of a revision
- [ ] #3 Tasks are created for what the answer makes possible
<!-- AC:END -->
