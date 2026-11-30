---
id: TASK-43
title: How do `latti add` and `latti remove` edit a `build-depends` value?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:15:07Z'
labels:
  - cli
dependencies: []
priority: low
type: spike
ordinal: 92000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Adding a dependency by hand means finding the right component's `build-depends`, matching its layout and choosing a bound; `cargo add` and `uv add` do it in one command and leave the rest of the manifest as it was. `DESIGN.md` §13 names `latti add` and `latti remove` for it, and says how Lattice edits a file ("Editing files in place"): through the lossless tree that `latti-parsing` produces, never reformatting.

That layer exists and covers the fields format only (`latti-parsing/EXACT.md`): a field is a name and a list of lines, and nothing in it knows that a `build-depends` value is a list of dependencies with ranges, laid out in one of several comma styles, possibly inside a conditional or a common stanza. The layer that knows a field's value syntax is undecided, and §13 names this spike for it. The commands are undecided with it: which component a dependency goes to, the bound it gets, what happens to the lock. Their names and flags are one-way once documented.

It blocks the two commands and nothing else.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 has `latti add` and `latti remove`: their arguments and flags, reviewed against clig.dev, which component's `build-depends` is edited, the bound an added dependency gets, and what happens to `latti.lock`
- [ ] #2 `DESIGN.md` §13 ("Editing files in place") has the layer over the exact tree of `latti-parsing` that edits a `build-depends` value by its syntax and changes no other byte of the file, and says which package holds it
- [ ] #3 Tasks are created for what the answer makes possible
<!-- AC:END -->
