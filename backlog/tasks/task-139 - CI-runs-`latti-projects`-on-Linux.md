---
id: TASK-139
title: CI runs `latti-projects` on Linux
status: To Do
assignee: []
created_date: '2026-11-30T09:05:08Z'
updated_date: '2026-12-02T03:59:10Z'
labels:
  - repo-ci
milestone: m-8
dependencies: []
priority: high
type: chore
ordinal: 133500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti-projects` is the end-to-end check of `latti`: every fixture built from an empty build directory, and its Ninja export built and tested (`latti/test/projects/README.md`). It is an executable run by hand and not a test suite (`latti/latti.cabal`), because it needs network access, the Hackage index (about 140 MB on a first run) and `ninja`. The Definition of Done asks for it on every change to `latti/` or `latti-engine/`, and nothing checks that it was run: CI runs `cabal test all` and the bootstrap's fixpoint check, neither of which builds a fixture with `latti build`, nor a Custom, a Hooks or a Backpack package at all.

The `bootstrap` job already installs GHC and `ninja` and runs `latti update`, and the scratch package cache that `latti-projects` keeps between runs is what a CI cache would hold.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A CI job runs `latti-projects` on Linux on every pull request and every push to `main`, with `ninja` on the `PATH`, so that no export check is skipped
- [ ] #2 The required check `ci-ok` fails when that job fails
- [ ] #3 A run with a warm cache downloads no index, and its time is in the notes
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
