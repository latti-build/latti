---
id: TASK-42
title: >-
  What does `latti tree` print, and how is a diagnostic that several actions
  report shown once?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:16:24Z'
labels:
  - cli
dependencies: []
priority: low
type: spike
ordinal: 111000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Two things that `DESIGN.md` §13 names and does not design.

`latti tree` is the target-level query: it prints the project's dependency tree from the static target graph, with no compiler run (§8, "What the static target graph enables"), as Buck2's target-graph queries, `cargo tree` and `uv tree` do. `latti plan` is its action-level counterpart, and exists. What `tree` prints is undecided: packages or units, how the setup and tool namespaces show, flags, a subtree that repeats; so are its arguments and flags, which are one-way once documented. It blocks the command and nothing else.

It has two neighbours, and the borders are part of the answer. `latti why PKG` (TASK-33) may be this command inverted, as `cargo tree --invert` is. And the target-level record that other tools read (TASK-105) needs a command to print it, one option being a format of `latti tree`. That command is decided once, by whichever of the two spikes is taken up first, and the other follows it. What this spike always designs is what a person reads.

The other is in terminal output, which is otherwise settled (§13, "Terminal output"): a diagnostic that several actions of a unit report is to be shown once, and it is not designed. GHC's `-fdiagnostics-as-json` is the input for counting diagnostics and telling two alike; §13 rejects it for the live area, since it drops the source snippet and needs GHC 9.10. Whoever reads a build's warnings is who gains.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 has `latti tree`: its arguments and flags, reviewed against clig.dev, and what it prints from the target graph with no compiler run: the nodes, their order, a package of a setup or tool namespace, a subtree that repeats
- [ ] #2 `DESIGN.md` §13 says how `latti tree` relates to `latti why` (TASK-33)
- [ ] #3 `DESIGN.md` §13 says whether the target-level record is a format of `latti tree`, unless TASK-105 has decided the command that prints it, which this design then follows
- [ ] #4 `DESIGN.md` §13 ("Terminal output") says how a diagnostic that several actions of a unit report is shown once: what makes two diagnostics the same, where the count shows, and what a GHC without `-fdiagnostics-as-json` gets
- [ ] #5 Tasks are created for what the answers make possible
<!-- AC:END -->
