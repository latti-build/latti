---
id: TASK-34
title: >-
  M3 done: a readable conflict proof, and a locked project builds identically
  elsewhere
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:15:26Z'
labels: []
milestone: m-6
dependencies:
  - TASK-28
  - TASK-29
  - TASK-30
  - TASK-31
  - TASK-32
  - TASK-33
type: chore
ordinal: 83000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
M3, solver and lock, proves resolution, `latti.lock`, and explanations.

Scope. `latti/` resolves with `pubgrub-hs` for the host platform, with flag search and build-tool and setup dependencies, writes and honours `latti.lock`, takes `--locked`, and reports resolution errors as PubGrub's proofs. M3 adds universal resolution over the declared platforms (TASK-29), public sublibraries (TASK-30) and ordered sources (TASK-31), and `latti why` (TASK-33). `allow-older:` (TASK-32) and the field narrowing the declared platforms (TASK-28) join the project file.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A project with a real dependency conflict gets a readable proof
- [ ] #2 A locked project builds identically on a second machine
- [ ] #3 It holds on Windows too, in CI
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Comments

<!-- COMMENTS:BEGIN -->
created: 2026-11-30T09:15:26Z

---

Archived as a container. The proof is pinned by TASK-124; a locked project built on a second machine is the bootstrap fixpoint check on Linux and TASK-69 on Windows; the rest is TASK-28, TASK-29, TASK-123, TASK-30 and TASK-33.

---
<!-- COMMENTS:END -->
