---
id: TASK-44
title: Decide whether Lattice honours preferred and deprecated versions
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:12:00Z'
labels:
  - solver
dependencies: []
type: spike
ordinal: 112000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The index reader parses each package's `preferred-versions`, and nothing consults them: `pubgrub-cabal` chooses a deprecated version like any other, where cabal-install's modular solver takes them as preferences. On the `hls` harness that is the one difference between the two: `open-browser` 0.4.0.0 for 0.3.0.1.

Options (`DESIGN.md` §16, item 16): ignore them; try a preferred version first, as a preference of the provider, which can never fail a solve; or exclude deprecated versions unless a constraint names one. Two-way: the lock records what was chosen. It settles before the lock has users outside this repository.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §5 says what resolution does with a package's `preferred-versions`, as planned; §16 item 16 is closed, with every reference to it fixed
- [ ] #2 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
