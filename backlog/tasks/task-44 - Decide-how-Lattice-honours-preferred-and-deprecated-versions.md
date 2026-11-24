---
id: TASK-44
title: Decide how Lattice honours preferred and deprecated versions
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-24T08:01:17Z'
labels:
  - solver
dependencies: []
type: spike
ordinal: 112000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The index reader parses each package's `preferred-versions`, and nothing consults them: `pubgrub-cabal` chooses a deprecated version like any other, where cabal-install's modular solver takes them as preferences. On the `hls` harness that is the one difference between the two: `open-browser` 0.4.0.0 for 0.3.0.1.

Lattice honours them: ignoring them is ruled out, because deprecating a version is how a maintainer on Hackage says it should not be used. Options for how (`DESIGN.md` §5): try a preferred version first, as a preference of the provider, which can never fail a solve; or exclude deprecated versions unless a constraint names one. Two-way: the lock records what was chosen. It settles before the lock has users outside this repository.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §5 says what resolution does with a package's `preferred-versions`, with ignoring them among the rejected alternatives
- [ ] #2 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Decided in conversation: Lattice honours them, since deprecated versions are an important feature of Hackage. Ignoring them is rejected (`DESIGN.md` §5). What is left of the spike is how: a preference of the provider, or an exclusion.

Evidence for that choice: the index holds one version range per package, in which a deprecated version is a hole (`open-browser <0.4.0.0 || >0.4.0.0 && <0.5.0.0 || >0.5.0.0`; `parsec <3.1.12.0 || >3.1.12.0`). A range a maintainer prefers and a version they deprecated are written the same way, so a client cannot tell them apart.
<!-- SECTION:NOTES:END -->
