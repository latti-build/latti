---
id: TASK-62
title: The plugin reports imports from other units, and splices
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-24T08:14:44Z'
labels:
  - plugin
  - module-graph
dependencies: []
priority: high
type: feature
ordinal: 130000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The plugin's JSON says nothing of what a module imports from other units, and its `packages` field is empty for a module that imports a package of which only the record exists (`DESIGN.md` §10).

The per-module split (TASK-15) needs it for a component with dependencies (`DESIGN.md` §8, "What a dependent reads of a unit"): a module's compile then reads the interfaces it imports from other units, which a unit hands over with its record, its headers and its libraries (`Latti.Export.Registered`), and the units' stamps only when it runs splices. Until the split, a workspace component's `--make` node reads the stamps of its closure, as a dependency's does.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The JSON names, per module, the modules of other units it imports, with the interface each is read from
- [ ] #2 The JSON says, per module, whether `TemplateHaskell` or `QuasiQuotes` is on for it
- [ ] #3 The `packages` field is right for a module that imports a package of which only the record exists
- [ ] #4 The `ghc -M` fallback passes `-include-pkg-deps` for the imports, and has every module run splices
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
