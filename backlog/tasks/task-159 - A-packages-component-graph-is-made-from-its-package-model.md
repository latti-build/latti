---
id: TASK-159
title: A package's component graph is made from its package model
status: Done
assignee:
  - '@claude'
created_date: '2026-12-01T09:30:44Z'
updated_date: '2026-12-01T12:38:43Z'
labels:
  - planning
  - project
dependencies: []
type: enhancement
ordinal: 127000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The order of a package's components, and which component depends on which, is computed by Cabal's `mkComponentsGraph` (`Distribution.Backpack.ComponentsGraph`), over the `PackageDescription` that `Latti.PackageDescription` renders from the package model: in the planner, once per package, and in Cabal's Backpack configure for the provider's `LocalBuildInfo`. The model already holds each component's dependencies, so the description is rendered here only for Cabal's code to read back what the model says.

Who benefits: the replacement of the inherited elaboration, which then has one fewer reason to render a description, and whoever reads the planner, which then has its component graph in Lattice's terms.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The component graph of a package, for the planner and for the provider, is made by Lattice's own code from the package model
- [x] #2 `Distribution.Backpack.ComponentsGraph` is gone from `latti`
- [x] #3 A cycle between the components of a package is reported, and a test pins the message
- [x] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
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
1. Latti.ComponentGraph: from a configured package model (Latti.PackageDescription.ConfiguredPackage) and the requested components, the buildable enabled components in dependency order with their dependencies on the package's own components (build-tool-depends in the file's order, then the libraries of build-depends as the rendered description joins them), by the same order mkComponentsGraph gives (Data.Graph topSort of the transposed graph, vertices in ComponentName order); a cycle as a value with one message; and the components that need a library of the package (the whole-package unit's self-library closure).
2. Check it against mkComponentsGraph over the rendered description for every package of the Hackage index and the cabal repository, with a temporary hook in description-differential that is not committed.
3. The planner (elaboratePackage, notPerComponentReasons, elaborateWholePackage) and the provider (Backpack configure, given the graph by Latti.Provider from the unit's model) read it; Distribution.Backpack.ComponentsGraph is deleted.
4. A test suite pins the order, the closure and the cycle message.
5. export-diff against the current latti, latti-projects, build and test all, bootstrap export and check; README rows for the planner and the new module.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verification:
- A temporary check in description-differential (not committed) compared packageComponentGraph with mkComponentsGraph over the rendered description, and needingLibrary with the reverse closure elaborateWholePackage took, for the stanzas-enabled spec and each component's one-component spec: no difference on the Hackage index (about 202,000 package files configured by the model) or on the cabal repository (about 8,600).
- cabal build all, no warnings; cabal test all: 18 suites pass, componentgraph among them (4 cases: order and dependencies, stanzas left out, one component with its dependency kept, the cycle message).
- latti on a package whose sublibraries depend on each other: "error: The components of cyclic-1 depend on each other in a cycle: library a, library b.", exit 1.
- bootstrap/export-diff.sh against TASK-57's latti: no difference in the exports of 10 projects.
- cabal run latti-projects: all 9 projects ok.
- Bootstrap export rewritten (module lists); sh bootstrap/check.sh: the fixpoint holds. mise cannot write its state in the sandbox, so the script was run directly.

The function is packageComponentGraph, not componentGraph, which is a field of Cabal's LocalBuildInfo. The planner's cycle message and Backpack configure's are now one.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Latti.ComponentGraph makes a package's component graph from its configured model: the buildable components requested, with their build-tool-depends on the package's executables (in the file's order) and their build-depends on its libraries (joined across the blocks that hold, in their names' order), in the order Cabal's mkComponentsGraph gave; the components that need a library; and a cycle as an error with one message. The planner reads it in elaboratePackage, notPerComponentReasons and elaborateWholePackage; Latti.Provider makes it from the unit's model and Distribution.Backpack.Configure takes it in place of the requested spec. Distribution.Backpack.ComponentsGraph is deleted. Checked equal to Cabal's over the Hackage index; exports unchanged.
<!-- SECTION:FINAL_SUMMARY:END -->
