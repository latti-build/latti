---
id: TASK-62
title: The plugin's JSON names what a module reads of other units
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:12:25Z'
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
The dependency plugin writes a module graph as JSON beside the makefile, and `DESIGN.md` §10 has it name what crosses a unit's boundary: per module, the modules of other units it imports with the interface each is read from, and whether `TemplateHaskell` or `QuasiQuotes` is on for it. Those decide what a module's compile reads of the units it depends on (`DESIGN.md` §8, "What a dependent reads of a unit"): the interfaces it imports, and the units' stamps only when it runs splices.

The bundled plugin (`latti/helpers/Latti/Plugin/MakeDeps.hs`) says neither. Its `packages` field maps a package to the names of the modules imported from it, with no interface, and only under `-include-pkg-deps`; it has no field for the extensions; and `packages` is empty for a module that imports a package of which only the record exists, which is the state a module graph is extracted in, before the units of the closure are built. So a per-module compile of a component with dependencies has nothing to take its cross-unit inputs from, and would read every unit of its closure whole.

Nothing reads the JSON yet, so the check is a suite over the JSON of a fixture. The export carries the plugin's source, so the committed export moves with it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The JSON names, per module, the modules of other units it imports, with the interface each is read from
- [ ] #2 The JSON says, per module, whether `TemplateHaskell` or `QuasiQuotes` is on for it
- [ ] #3 The `packages` field is right for a module that imports a package of which only the record exists
- [ ] #4 A suite checks the JSON of a fixture that has a dependency and a module with a splice
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
