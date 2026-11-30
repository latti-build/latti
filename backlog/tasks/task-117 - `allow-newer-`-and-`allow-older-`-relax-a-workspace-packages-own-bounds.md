---
id: TASK-117
title: '`allow-newer:` and `allow-older:` relax a workspace package''s own bounds'
status: To Do
assignee: []
created_date: '2026-11-24T09:08:18Z'
updated_date: '2026-11-30T09:19:09Z'
labels:
  - solver
  - project
milestone: m-6
dependencies: []
type: bug
ordinal: 189000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §4 gives `allow-newer:` and `allow-older:` cabal-install's meaning, and cabal-install relaxes the bounds of workspace packages as it does those of releases from the index. `latti` relaxes only the index's releases. A workspace package with `build-depends: split >= 99` has no solution under `allow-older: all`, `allow-older: split` or `allow-older: PKG:split`, and one with `split < 0.1` has none under `allow-newer: split`; the same fields relax a dependency's bounds on the same project.

Cause: `removeBounds` (`Distribution.Client.Dependency`) rewrites the source index, which holds the workspace packages too (`basicInstallPolicy`), but `Latti.Solve` reads a workspace package from `wRoots`, the specifiers as they were given, and those shadow the index (`newEnv`, `releases`). The plan built from a resolution or from a lock (`Latti.LockedPlan`) takes the same specifiers.

No committed test resolves a project under either field: the `relax` suite covers the rewriting of a range, and the `projectfile` suite the reading of the fields.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A workspace package's own bound is relaxed by `allow-newer:` and by `allow-older:`, in each form (`all`, `DEP`, `PKG:DEP`, `*:DEP`, `PKG:^DEP`), as a dependency's is
- [ ] #2 The lock such a resolution writes is accepted by `--locked`, and is refused once the field is removed
- [ ] #3 A committed test resolves a project under each field, for a workspace package's bound and for a dependency's
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
