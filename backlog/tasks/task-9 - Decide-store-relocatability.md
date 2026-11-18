---
id: TASK-9
title: Decide store relocatability
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:11:00Z'
labels:
  - engine
dependencies: []
type: spike
ordinal: 101000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Outputs that contain their own location (rpaths, `Paths_<pkg>`, Setup-mode prefixes) are keyed by action but not shareable across store roots, and Windows has no rpath. `DESIGN.md` §16, item 5 holds the options: a fixed per-machine store root, as nix has, with the limit recorded; `$ORIGIN`-relative rpaths and a runtime data-directory override as the only supported shapes; or no remote cache for dynamic ways. One-way: the store layout and the remote-cache design depend on it. It settles with the store (`DESIGN.md` §9; TASK-12), before a remote cache.

The engine's rooted keys wait for it (TASK-1.5), and through them the form of the kept build graph (TASK-2.8).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §9 says which outputs are shareable across store roots, and how, as planned; §16 item 5 is closed, with every reference to it fixed
- [ ] #2 Actionable feature tasks that build the design are created in the backlog, and the engine's rooted keys (TASK-1.5) are rewritten to what was decided
<!-- AC:END -->
