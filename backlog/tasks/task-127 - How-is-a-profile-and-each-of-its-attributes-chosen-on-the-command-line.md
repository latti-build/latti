---
id: TASK-127
title: How is a profile, and each of its attributes, chosen on the command line?
status: To Do
assignee: []
created_date: '2026-11-30T09:05:04Z'
updated_date: '2026-12-02T04:48:57Z'
labels:
  - cli
  - toolchain
dependencies: []
type: spike
ordinal: 171500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §12 has two profiles, dev and release, with profiling, `-split-sections`, static and dynamic as profile attributes, and one profile per plan. §13 says `latti run` takes "the profile flags (§12)", and §12 names none: nothing says how a profile is chosen, how an attribute is set, or whether either can come from the project file. `latti` has no such flag (`latti/app/Main.hs`), and every unit builds with one fixed set of options.

Coverage is in the same place: `DESIGN.md` §8 has a compile take `-fhpc` and a test run end with `hpc sum` and `hpc markup` when coverage is on, and nothing says what turns it on, an attribute of a profile or something else.

Blocked on the answer: build profiles cannot be built, nor a profiled or a release build asked for, until the flags have names; nor a coverage report written.

Options: cargo's spelling, `--release` with `--profile NAME` beside it; an attribute as a flag of its own (`--profiling`, `--static`) or as a named profile; the command line only, or a project-file field too. cabal has an independent flag for each (`--enable-profiling`, `--enable-optimization`, `--enable-split-sections`), which is what §12 turns away from.

One-way: flag names, once documented. It settles before build profiles are built. What the two profiles give a unit is decided: the dev profile builds workspace packages at `-O0`, the release profile at `-O1`, and both build dependencies at `-O1` (`DESIGN.md` §12).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §12 says how a profile is chosen, and how each attribute (profiling, `-split-sections`, static, dynamic) is set
- [ ] #2 `DESIGN.md` §13 has the flags, on every planning command, reviewed against clig.dev
- [ ] #3 Tasks are created for what the answer makes possible
- [ ] #4 `DESIGN.md` §12 says whether coverage is an attribute of a profile, and how it is turned on
<!-- AC:END -->
