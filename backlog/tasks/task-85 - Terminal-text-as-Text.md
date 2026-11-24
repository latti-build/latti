---
id: TASK-85
title: Terminal text as Text
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:56Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 153000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Text a person reads is `Text` (`DESIGN.md` §14). `Latti.Process` decodes a line of a process's output to `Text` and unpacks it to a `String`, which `Latti.Console` and `Latti.Logger` pack again to render.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A message, a status and a line of a process's output are `Text` from where they are made to where they are rendered
- [ ] #2 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
