---
id: TASK-33
title: What does `latti why PKG` print?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:13:45Z'
labels:
  - cli
  - solver
milestone: m-6
dependencies: []
priority: low
type: spike
ordinal: 109000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A plan holds packages nobody asked for by name, and "why is `text-2.0` here, and why not 2.1" comes with every lock. `DESIGN.md` names `latti why` as the command for it (§5, §8, §13) and gives it no design. §5 says only that PubGrub's incompatibility explanations become its text, as they are the text of resolution errors, and that it is per namespace, since a setup or tool namespace may hold another version of a package than the main plan does. Its name and flags are one-way once documented.

It blocks the command and nothing else: a resolution that fails already prints PubGrub's proof (`latti/src/Latti/Solve.hs`).

What the others do: `cargo tree --invert PKG` and `uv tree --invert --package PKG` print the paths from the roots to a package, and `npm`, `pnpm` and `yarn` have a `why` that does the same. None says why this version and not a newer one, which a PubGrub derivation can. Two things make that harder here than it reads in §5. With a lock, `latti` plans without solving (§5, "The lock is authoritative"), so there is no derivation to print unless the command solves again. And the paths that reach a package are a query over the target graph, which is what `latti tree` is (TASK-42).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 has `latti why`: its arguments and flags, reviewed against clig.dev, and what it prints for a package of the main plan and for one of a setup or tool namespace
- [ ] #2 `DESIGN.md` §13 says whether it explains the version chosen, from the solver's derivation, or only the paths that reach the package, and what it does when the plan comes from a lock and nothing is solved
- [ ] #3 `DESIGN.md` §13 says whether `why` is a command of its own or a mode of `latti tree` (TASK-42)
- [ ] #4 Tasks are created for what the answer makes possible
<!-- AC:END -->
