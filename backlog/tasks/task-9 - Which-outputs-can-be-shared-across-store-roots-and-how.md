---
id: TASK-9
title: Which outputs can be shared across store roots, and how?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:11:21Z'
labels:
  - engine
dependencies: []
type: spike
ordinal: 101000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Some outputs contain their own location: dynamic ways carry absolute rpaths (`$ORIGIN` only where Cabal supports it; Windows has no rpath and finds DLLs on `PATH`), `Paths_<pkg>` bakes absolute directories, and a Setup-mode unit's prefix is fixed at configure. Such outputs are keyed by their action but cannot be shared across store roots (`DESIGN.md` §9, "Known limit"), which is what a remote cache needs, and a store copied from another machine or another user. Builds on one machine share one store root and do not meet the limit.

The options: a fixed per-machine store root, as nix has, with the limit recorded; `$ORIGIN`-relative rpaths and a runtime data-directory override as the only supported shapes; or no remote cache for dynamic ways.

What is blocked: the design of a remote cache, and the part of the store's layout that it reads. It cannot be answered from the documentation: each option has to be tried on a dynamic executable with data files and on a Setup-mode unit, on Linux and on Windows.

One-way: the store's layout and the design of a remote cache depend on it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §9 says which outputs can be shared across store roots, and how, in place of the line that leaves it undecided
- [ ] #2 Tasks are created for what the answer makes possible
<!-- AC:END -->
