---
id: DRAFT-19
title: 'Build profiles: dev and release'
status: Draft
assignee: []
created_date: '2026-11-24T08:12:39Z'
updated_date: '2026-11-30T09:24:45Z'
labels:
  - cli
  - toolchain
dependencies: []
type: feature
ordinal: 182000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §12 has profiles in place of a dozen independent flags: dev and release, with profiling, `-split-sections`, static and dynamic as profile attributes. A profile is a function from a unit to its options, and a plan has one profile. `latti` has no profile to choose: every unit builds with one fixed set of options (`latti/app/Main.hs` has no profile flag), and `latti run` takes no profile flags (§13).

It waits for one spike: how a profile and its attributes are chosen on the command line (TASK-127), since §12 names no flag. What the profiles give a unit is decided: the dev profile builds workspace packages at `-O0`, the release profile at `-O1`, and both build dependencies at `-O1` (`DESIGN.md` §12).

It is too large for one task. When both spikes close it is promoted as four, each an outcome of its own:

- A plan has one profile, dev or release, chosen on every planning command: switching profiles rebuilds no dependency, and the closing line of a build names the profile.
- Profiling as a profile attribute: a profiled build of an executable writes a `.prof` when run with `+RTS -p`.
- Static and dynamic linking as profile attributes.
- `-split-sections` as a profile attribute.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A plan has one profile, dev or release, chosen on the command line of every planning command
- [ ] #2 Profiling, `-split-sections`, static and dynamic are attributes of a profile
- [ ] #3 Dependencies build at `-O1` in both profiles, and the actions two profiles build identically are the same actions
- [ ] #4 The closing line of a build names the profile
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
