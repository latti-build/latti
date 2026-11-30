---
id: TASK-20
title: 'M0 done: latti-parsing builds module by module from a shared store'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:13:29Z'
labels: []
milestone: m-5
dependencies: []
type: chore
ordinal: 69000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
M0, the engine spike, proves the primitives on real GHC output: dynamic output, early cutoff, the content-addressed store, persistence of traces.

Scope. Compile a multi-module Haskell program with no package dependencies beyond GHC's boot libraries, per module, through the engine. The module graph comes from the plugin's JSON; compiles are one-shot `ghc -c` through response files; outputs land in a global store. No `.cabal` reading, no linking beyond one executable, no worker.

Shape. The engine is `latti-engine`, brought to `Build.System.cloudShake`'s shape: typed keys and tasks in the paper's form (TASK-11), a store (TASK-12), and a workspace component's compile node split per module (TASK-15).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The spike builds `latti-parsing` module by module, twice from two clones sharing one store, and the second build compiles nothing
- [ ] #2 Both runs pass on Linux and on Windows, in CI
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Not done. Archived: it held the milestone and had no work of its own. Its criterion, two clones sharing one store with the second build running no action, is the criterion of TASK-12; that it holds on Windows in CI is in the milestone's description. Its scope (no `.cabal` reading, no linking beyond one executable) described a standalone experiment, where `latti` builds itself through `latti-engine`.
<!-- SECTION:NOTES:END -->
