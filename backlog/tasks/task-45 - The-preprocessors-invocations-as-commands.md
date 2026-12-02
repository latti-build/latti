---
id: TASK-45
title: The preprocessors' invocations as commands
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-12-02T03:59:20Z'
labels:
  - graph-constructor
milestone: m-9
dependencies: []
type: enhancement
ordinal: 113000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A preprocessor's invocation is text (`Latti.Invocation`): `Latti.Analysis.Preprocess` builds it (`preprocessorInvocation`) and `Latti.Export.invocationRun` wraps each of its arguments as a text piece, so the Ninja export searches every argument for the project root to find a path in it (`Latti.Export.Ninja.spellArg`). As a command (`Latti.Cmd`), with its source an input piece and the file it writes an output piece, it lets the renderer stop: it then searches only the Setup and configure arguments, which are absolute by contract (`DESIGN.md` §8, *commands are values*; `latti/README.md`, "Is it the design?").

The oracle is that nothing moves. The coarse wiring, in which every compile reads every preprocessed and generated module of its component, is reproduced exactly; it is tightened only by the per-module split (TASK-15). A difference in the export is a finding to explain, not to accept.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A preprocessor's invocation is a `Latti.Cmd` command, and the Ninja renderer no longer searches a preprocessor's arguments for the root
- [ ] #2 `latti plan --format json` and the Ninja export are byte-identical on the `latti-projects` fixtures and on this repository (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
