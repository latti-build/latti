---
id: TASK-161
title: Backpack packages are linked and instantiated by Lattice's own code
status: In Progress
assignee:
  - '@claude'
created_date: '2026-12-01T09:30:45Z'
updated_date: '2026-12-01T13:30:10Z'
labels:
  - planning
  - project
dependencies: []
type: enhancement
ordinal: 127200
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Mix-in linking and instantiation for a Backpack package run Cabal's Backpack code, carried as source in `latti/src/Distribution/Backpack` (`ConfiguredComponent`, `LinkedComponent`, `MixLink`, `UnifyM`, `ReadyComponent`, about 2,600 lines with their helpers): once in the planner, per component, and once in Cabal's Backpack configure for the provider's `LocalBuildInfo`. It is the largest piece of the inherited elaboration, it reads the rendered `PackageDescription`, and its unification monad is shaped for Cabal's configure, not for planning.

Who benefits: anyone with a Backpack package, whose units' linking is then Lattice's code that can be read and changed; and the replacement of the inherited elaboration, which then needs nothing of Cabal's Backpack modules but the types the providers keep.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Mix-in linking and instantiation, in the planner and for the provider, are Lattice's own code
- [ ] #2 Cabal's linking modules (`ConfiguredComponent`, `LinkedComponent`, `MixLink`, `UnifyM`, `ReadyComponent`) are gone from `latti`
- [x] #3 The `backpack` fixture of `latti-projects` builds and its suites pass, and a signature no package fills is reported, with a test pinning the message
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
The task does not fit one session: mix-in linking runs in the planner and again in the provider's Backpack configure, and the provider cannot stop running it while a whole-package unit carries no per-component linking. It is cut in three pieces, each merging alone with the exports unchanged:
1. (this session) What a component includes, from the package model: Latti.ComponentIncludes replaces Distribution.Backpack.ConfiguredComponent in the planner and in Backpack's configure; checked against it in-process over the fixtures, this repository and haskell-language-server's plan. The backpack fixture of latti-projects pins the message for a signature no package fills.
2. Mix-in linking by Lattice's own code: LinkedComponent, MixLink and UnifyM.
3. Instantiation and the provider's component build information by Lattice's own code: ReadyComponent and the rest of Distribution.Backpack.Configure.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
First piece done (change trrlzmos, refactor(latti): resolve a component's includes from its model): Latti.ComponentIncludes computes a component's includes from the package model, in the planner and in Backpack's configure for the provider; Distribution.Backpack.ConfiguredComponent is gone. Errors in a component's includes accumulate (Validation) where Cabal stopped at the first.
Evidence: an in-process check against the inherited toConfiguredComponent(s), removed before the commit, found no difference over export-diff's 10 projects, latti-projects and haskell-language-server's plan (341 units). With the final binary: cabal test all 18 suites pass; export-diff against the starting revision: no difference in the exports of 10 projects; HLS plan.json identical; bootstrap/check.sh: the fixpoint; latti-projects: all 9 ok. AC3: the backpack fixture builds and its suites pass, and a step removing backpack:impl pins 'Non-library component has unfilled requirements: Str brought into scope by build-depends: backpack:sig'.
Remaining: piece 2 (mix-in linking: LinkedComponent, MixLink, UnifyM) and piece 3 (instantiation and the provider's component build information: ReadyComponent and the rest of Distribution.Backpack.Configure). AC1, AC2 and AC4 are checked when they land.
<!-- SECTION:NOTES:END -->
