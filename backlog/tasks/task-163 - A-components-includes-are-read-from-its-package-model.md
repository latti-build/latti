---
id: TASK-163
title: A component's includes are read from its package model
status: Done
assignee:
  - '@claude'
created_date: '2026-12-01T13:55:31Z'
updated_date: '2026-12-01T13:55:44Z'
labels:
  - planning
  - project
dependencies: []
priority: medium
type: enhancement
ordinal: 191500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Before mix-in linking, each component's includes (the libraries it depends on, each with the renaming its modules are seen under, and the executables it runs) were computed by Cabal's `Distribution.Backpack.ConfiguredComponent` from the `PackageDescription` rendered from the package model: in the planner, per component, and again in Backpack's configure for the provider's `LocalBuildInfo`. The model already holds the `build-depends`, `mixins` and `build-tool-depends` they come from.

Who benefits: the replacement of Cabal's linking (TASK-161), which then starts from Lattice's own record of a component's includes; and anyone with a Backpack package whose includes do not resolve, who is told every problem at once.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A component's includes, in the planner and for the provider, are computed by Lattice's own code from the package model
- [x] #2 `Distribution.Backpack.ConfiguredComponent` is gone from `latti`
- [x] #3 The `backpack` fixture of `latti-projects` builds and its suites pass, and a signature no package fills is reported, with a test pinning the message
- [x] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Delivered as the first part of TASK-161, which it was cut from (change trrlzmos, refactor(latti): resolve a component's includes from its model). Latti.ComponentIncludes computes a component's includes from the package model, in the planner and in Backpack's configure for the provider; Distribution.Backpack.ConfiguredComponent is gone. Errors in a component's includes accumulate (Validation), where Cabal stopped at the first.

Evidence: an in-process check against the inherited toConfiguredComponent(s), removed before the commit, found no difference over export-diff's 10 projects, latti-projects and haskell-language-server's plan (341 units). With the final binary: cabal test all, 18 suites pass; export-diff against the starting revision: no difference in the exports of 10 projects; HLS plan.json identical; bootstrap/check.sh: the fixpoint; latti-projects: all 9 ok. The backpack fixture builds and its suites pass, and a step removing backpack:impl pins 'Non-library component has unfilled requirements: Str brought into scope by build-depends: backpack:sig'.

Rebased onto TASK-160 (bootstrap export regenerated, README rows merged), then again: cabal test all, 19 suites pass; export-diff against TASK-160's latti: no difference in the exports of 10 projects; latti-projects: all 9 ok; bootstrap/check.sh: the fixpoint.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Latti.ComponentIncludes resolves what each component includes before mix-in linking from its configured model: the libraries its mixins name with their renamings, the other libraries of its build-depends under their own names, and the executables of its build-tool-depends, against the components the plan has made of its dependencies. The planner and Backpack's configure read it; Distribution.Backpack.ConfiguredComponent is deleted. Exports unchanged; latti-projects pins the message for a signature no package fills.
<!-- SECTION:FINAL_SUMMARY:END -->
