---
id: TASK-110
title: 'Build profiles: dev and release'
status: To Do
assignee: []
created_date: '2026-11-24T08:12:39Z'
labels:
  - cli
  - toolchain
dependencies: []
type: feature
ordinal: 182000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §12 has profiles in place of a dozen independent flags: dev and release, with profiling, `-split-sections`, static and dynamic as profile attributes. A profile is a function from a unit to its options, and a plan has one profile. `latti` has no profile to choose: every unit builds with one fixed set of options, and `latti run` takes no profile flags (§13). Whether the dev profile builds workspace packages at `-O0` is TASK-99; the spelling of the flags is reviewed against clig.dev.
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
