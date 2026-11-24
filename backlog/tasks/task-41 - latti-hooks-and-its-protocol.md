---
id: TASK-41
title: Design latti-hooks and its protocol
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:01:21Z'
labels:
  - setup
dependencies: []
priority: low
type: spike
ordinal: 90000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
For Hooks packages, `latti-hooks` and its protocol take the place of a Setup executable (`DESIGN.md` §3). It is built when a Hooks package appears in a real plan; until then a Hooks package builds through its Setup.

Two questions settle with it.

Where `latti-hooks` comes from and how it is locked (`DESIGN.md` §3, §10, §13). It is built against `Cabal` and `Cabal-hooks` from the package's setup namespace, once per Cabal version, and is added to the Setup compile, never named in a `.cabal` file, so no package resolves it. Options: bundle its source, and `latti-hooks-protocol`'s, as the dependency plugin's is, its digest being its source's and the `Cabal` unit's it is built against and its dependencies being the setup solve's, so that it adds no lock entry, at the cost of `MIN_VERSION_Cabal` across every Cabal version with the Hooks build type; or publish it and resolve it in the setup namespace, at the cost of a version and a lock entry for code only latti runs. One-way: it fixes the export rule (§13) and the digest of every Hooks unit.

When programs that run at analysis time are built and run (TASK-96), which is one-way for the protocol because it is public and fixes when each hook is called.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §3 has `latti-hooks` and its protocol: a Hooks package builds through it, with no Setup executable
- [ ] #2 `DESIGN.md` §3 says where `latti-hooks` comes from and how it is locked
- [ ] #3 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
