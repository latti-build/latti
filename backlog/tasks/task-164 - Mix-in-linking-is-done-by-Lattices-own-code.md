---
id: TASK-164
title: Mix-in linking is done by Lattice's own code
status: Done
assignee:
  - '@claude'
created_date: '2026-12-01T13:55:44Z'
updated_date: '2026-12-01T14:34:12Z'
labels:
  - planning
  - project
dependencies: []
priority: medium
type: enhancement
ordinal: 192500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Mix-in linking (DESIGN.md §8) unifies each component's requirements with what its includes provide and gives it its module shape. It runs Cabal's Backpack code, carried as source: `Distribution.Backpack.LinkedComponent`, `MixLink` and `UnifyM`, about 1,300 lines, whose unification monad (mutable references in `ST`, error reporting through `LogProgress`) is shaped for Cabal's configure. It runs once in the planner, per component, and once more in Backpack's configure for the provider's `LocalBuildInfo`, both from the includes `Latti.ComponentIncludes` resolves.

Who benefits: anyone with a Backpack package, whose units' linking is then Lattice's code that can be read and changed, with errors reported as values; and the replacement of the inherited elaboration (TASK-162), which then links components without Cabal's Backpack code.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Mix-in linking, in the planner and for the provider, is computed by Lattice's own code from the components' includes
- [x] #2 `Distribution.Backpack.LinkedComponent`, `MixLink` and `UnifyM` are gone from `latti`
- [x] #3 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
- [x] #4 An error of mix-in linking is reported, with a test pinning the message
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Latti.MixinLinking: mix-in linking of one component from its Included, as a pure step. First the includes are renamed (provisions by their renaming, requirements by their requires-renaming), each problem accumulating as an error value; then the component's requirements and its own unit id; then the unifier, over a union-find held in plain state (IntMap nodes, links to the second class as Cabal's does, so that a unit unified with a definite one reads back as it) in ExceptT over State, so that a failure ends only the unification it is in; then the shape is read back (a mutual recursion is an error), and the checks after it: a non-library component with requirements left, the re-exports, a module exported twice. Errors are a LinkError type rendered as Text; the message for unfilled requirements keeps the words latti-projects pins.
2. Latti.MixinLinking.LinkedComponent replaces Cabal's LinkedComponent (its fields, its unit and instantiation); ProjectPlanning.elaborateComponent, Backpack's configure and ReadyComponent read it. Promised units (always none in latti) are dropped.
3. Delete LinkedComponent, MixLink, UnifyM and what only they used (ModuleScope, PreModuleShape, Utils.UnionFind, Utils.MapAccum if unused).
4. Evidence: a temporary differential, not committed, runs the inherited toLinkedComponent and the new code over enumerated components (own modules and signatures, includes of definite, indefinite and signature libraries, under default, renaming, hiding and requires renamings, re-exports) and over the planner's runs (export-diff's projects, latti-projects, HLS's plan), and finds no difference in the results, and an error on both sides where there is one on either.
5. A test suite for Latti.MixinLinking: a signature filled by an implementation, renamings, an ambiguous module, a requirement filled by a local module; and the messages it pins.
6. export-diff, latti-projects, cabal test all, the bootstrap export and check; README rows.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Delivered in change orprvutk (refactor(latti): link Backpack components with Lattice's own code). Latti.MixinLinking links a component in steps (includes renamed, requirements, unification, shape read back and checked); the unifier is a union-find held in a value (IntMap) in ExceptT over State, where a class takes the second class's term, as Cabal's did, so that a unit unified with a definite unit reads back as the definite one. The record is LinkedComponent (Latti.Analysis.Linked already has a type named Linked). Deleted: Distribution.Backpack.LinkedComponent, MixLink, UnifyM, ModuleScope, PreModuleShape, ModSubst, Distribution.Utils.UnionFind; the loggers that were only passed to linking (Configure, localBuildInfo, elaborateInstallPlan, the elaboration context). Promised units (always none in latti) are not provided for.

Behaviour differences, all in errors: the problems of a component's includes are reported together (Cabal stopped at the first module not exposed); a failed unification is one message where Cabal gave two.

Evidence: a temporary differential (not committed) ran Cabal's toLinkedComponent and linkComponent over 378,416 components: 16 component shapes (own exposed, other and signature modules, re-exports qualified and not, duplicates, executables) × no include, one, or two of 10 libraries (definite, indefinite, signature, an instantiation expanded through the FullDb, a re-exporting one) under 14 renamings, implicit and explicit, and three-include combinations: 27,800 linked the same, 350,616 failed on both sides, 0 differ. Showcases checked: a signature filled, a requirement renamed, a definite unit winning a unification (re-export reads instAB:B), mutual recursion. With the final binary: cabal test all, 20 suites pass (mixinlinking: 7 cases); export-diff against TASK-163's latti: no difference in the exports of 10 projects; latti-projects: all 9 ok (backpack's unfilled-requirement message unchanged); bootstrap export rewritten, bootstrap/check.sh: the fixpoint. Not rerun: haskell-language-server's plan (no Backpack).
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Mix-in linking is Lattice's own code: Latti.MixinLinking renames a component's includes, computes its requirements, unifies over a union-find held in a value with Cabal's join rule, reads back the shape and checks it, with errors as values. The planner, Backpack's configure and ReadyComponent read its LinkedComponent; Cabal's LinkedComponent, MixLink, UnifyM and the modules only they used are deleted. Exports unchanged; a test suite pins the error messages.
<!-- SECTION:FINAL_SUMMARY:END -->
