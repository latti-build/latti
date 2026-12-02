---
id: TASK-107
title: What does Lattice read of a stack project and of `package.yaml`?
status: To Do
assignee: []
created_date: '2026-11-24T08:12:38Z'
updated_date: '2026-12-02T04:02:14Z'
labels:
  - project
dependencies:
  - TASK-25
priority: low
type: spike
ordinal: 179000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Lattice builds stack projects, at a lower priority than cabal packages (`DESIGN.md` §1), and reads hpack (`package.yaml`) natively when it does, since most stack projects have no `.cabal` file checked in (§2). Neither has a design, so no feature task can be written and someone with a stack project cannot use `latti` at all: what of `stack.yaml` is read and with what meaning, how it maps onto the project model (§4) and onto snapshots as package sources (§5; TASK-25), and how much of hpack is read.

Options. For the project: read `stack.yaml` as a second project-file format, mapped onto the project model; convert it once into the project file Lattice reads; or cut stack projects, with the reason in §15. For the package: read `package.yaml` into the package model (§2) with a reader of Lattice's own; or ask for the generated `.cabal` file to be checked in.

One-way: which files a project commits and Lattice honours. Two-way: how much of each is read. It settles when a stack project is first wanted among the real projects of `harness/`, after the field that names a snapshot is decided (TASK-25) and a snapshot is read as a package source.

Depends on TASK-25: how a stack project's snapshot maps onto the project model follows the field that names a snapshot.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §1, §2 and §4 say what Lattice reads of a stack project and of `package.yaml`, or §15 says it does not and why
- [ ] #2 Tasks are created for what the answer makes possible
<!-- AC:END -->
