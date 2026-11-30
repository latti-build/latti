---
id: TASK-126
title: What does `latti upgrade [PKG]` move, and with which flags and exit codes?
status: To Do
assignee: []
created_date: '2026-11-30T09:05:04Z'
updated_date: '2026-11-30T09:19:10Z'
labels:
  - cli
  - solver
milestone: m-6
dependencies: []
type: spike
ordinal: 186500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §5 gives `latti upgrade` two jobs and designs neither. It moves a locked version: "`latti upgrade PKG` … solves again for that package in the order above, and whose error says what asks for the version when nothing else fits". And it moves the lock's index state: "Moving the index state is `latti upgrade`'s job". §13 only names the command.

Without it, nothing moves one locked package, or the index state, but deleting `latti.lock`, which moves every package: `latti update` changes nothing that a locked project sees (`latti/README.md`). Anyone keeping a locked project current needs it, and the warning for a deprecated version a lock pins (TASK-115) names it as the way to move the package.

To settle, with the options:
- what `latti upgrade` with no argument moves: every entry, to the newest index state;
- what `latti upgrade PKG` moves: that package alone, every other entry held as when a lock is solved around; or that package with the dependencies that must move with it;
- the index state under `latti upgrade PKG`: it moves for the whole lock, or the package is read at a newer state than the lock records, which the lock cannot say today;
- whether it fetches the index itself or asks for `latti update` first.

cargo has `cargo update [SPEC]` with `--precise` and `--recursive`; uv has `uv lock --upgrade` and `--upgrade-package`; cabal has no command and moves `index-state` by hand.

One-way: the command's name and flags, once documented. Two-way: what it moves. It settles before the lock has users outside this repository, for whom moving a lock forward is a routine operation.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §5 says what `latti upgrade` and `latti upgrade PKG` move: which entries, the index state, and the error when nothing else fits
- [ ] #2 `DESIGN.md` §13 has the command: its arguments, flags, output and exit codes, reviewed against clig.dev
- [ ] #3 Tasks are created for what the answer makes possible
<!-- AC:END -->
