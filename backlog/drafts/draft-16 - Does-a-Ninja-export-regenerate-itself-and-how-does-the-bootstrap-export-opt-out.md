---
id: DRAFT-16
title: >-
  Does a Ninja export regenerate itself, and how does the bootstrap export opt
  out?
status: Draft
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T04:48:56Z'
labels:
  - planning
  - cli
dependencies: []
type: spike
ordinal: 129000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An export follows its project only by the fixpoint check of `mise run bootstrap-check`: nothing in `build.ninja` knows that the plan it was made from has changed, so a user who edits a `.cabal` file and runs `ninja` builds the old plan. A generator rule that runs `latti plan --format ninja`, with a dependency file of planning's inputs, would have `ninja` write the export again first.

It is a draft because the design does not have it, and speaks against it as it stands. `DESIGN.md` §13 has no generator rule, and says that no `latti` helper, meaning the `latti` executable, appears in any command of an export. And the committed export under `bootstrap/` is built where there is no `latti` yet (`bootstrap/bootstrap.sh` runs `ninja` on it): with a generator rule, `ninja` would run `latti` before building it whenever a `.cabal` file is newer than `build.ninja`, which a fresh checkout does not rule out.

It is promoted as a spike once a unit's analysis is a planning task (TASK-59), when planning names every file it read, with that question: whether an export regenerates itself, how the bootstrap export opts out, and where the list of planning's inputs comes from (planning's tasks name the workspace's already, and the later stages' once those are tasks).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §13 says whether an export has a generator rule and what its inputs are, what the bootstrap export does, and whether the rule that no `latti` helper appears in a command stands
- [ ] #2 Actionable tasks are created in the backlog for what the answer adds
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
