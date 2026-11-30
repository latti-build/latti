---
id: TASK-30
title: A dependency on a public sublibrary resolves to a release that has it
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:13:45Z'
labels:
  - solver
milestone: m-6
dependencies: []
type: feature
ordinal: 79000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A component may depend on a public sublibrary of another package, `build-depends: pkg:sub`, and resolution is to resolve it like a package (`DESIGN.md` §2, §5). The solver does not know of them: `pubgrub-cabal` lists public sublibraries as not modelled (`../pubgrub-hs/README.md`, "Not modelled"), and nothing in its reduction reads the library names of a dependency, which `latti` does hand over (`cabalDependency` in `latti/src/Latti/Package/Solver.hs`). A dependency on `pkg:sub` is therefore a dependency on `pkg`: the solver may choose a release of `pkg` that has no `sub`, or has it private, when another release in range has it. What `latti` does then has not been checked; at best the plan is refused after resolution, with an error that names no bound to change. Whoever depends on a package that gained or dropped a sublibrary between releases meets it.

The work starts in `pubgrub-cabal`, which `latti` takes from Hackage (`latti/latti.cabal`), so it needs a release of the sibling repository `../pubgrub-hs`; `docs/solving-problem.md` there says what public sublibraries need of the solver.

The lock records nothing of the sublibrary: it has no edges and no components (§5, "What it leaves out"). It pins the package, and planning from the lock recovers the edge from the pinned `.cabal` file.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A workspace package with `build-depends: pkg:sub` resolves to a release of `pkg` in which `sub` is a public sublibrary, passing over releases in range that lack it
- [ ] #2 When no release in range has `sub` as a public sublibrary, `latti lock` fails, and the error names the package, the sublibrary and the range
- [ ] #3 Planning from the lock, with `--locked`, builds the component against that sublibrary
- [ ] #4 A `latti-projects` fixture depends on a public sublibrary of a package of the index, and builds
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
