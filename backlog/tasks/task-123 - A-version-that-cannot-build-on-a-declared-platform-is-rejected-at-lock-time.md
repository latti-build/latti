---
id: TASK-123
title: A version that cannot build on a declared platform is rejected at lock time
status: To Do
assignee: []
created_date: '2026-11-30T09:05:03Z'
updated_date: '2026-12-02T03:59:12Z'
labels:
  - solver
milestone: m-10
dependencies:
  - TASK-29
type: feature
ordinal: 78500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A lock that covers several platforms (TASK-29) can pin a version that builds on the platform that wrote the lock and not on another. A dependency on `unix`, which does not build on Windows, is then found by the first Windows build, long after the lock was committed, and the error there is a compiler's, naming no bound to change. `DESIGN.md` §5 ("Universal resolution") has the failure at lock time. A version that is not buildable on a declared platform is rejected like a version whose bounds do not fit, so the solver takes another version or fails with an error naming the package and the platform; `latti lock` then writes nothing, and the error says that `platforms:` narrows the set. And there is no forking: where the declared platforms ask for incompatible versions of one package, resolution fails with an error naming the conditional, where uv forks the resolution per marker.

Who benefits: whoever adds a dependency learns at `latti lock`, not from a colleague's Windows build, and the error says which package, which conditional and which platform, and which field of the project file takes a platform out.

A workspace package is not a version the solver can turn down. A component of one that is `buildable: False` on a declared platform (a Windows service, a helper for one operating system) is not a target there, and asks nothing of the resolution for that platform (`DESIGN.md` §5); it does not make the project fail to lock.

That this is affordable is measured in §5 (index of 2026-09-23): of 17,945 libraries at their latest version, 25 are unbuildable on some platform and one needs a fork. About 690 build on Linux and not on Windows, almost all through `unix`; a project that needs one of them declares the platforms it supports with `platforms:` (`DESIGN.md` §4; TASK-155).

The solver is `pubgrub-cabal`, which `latti` takes from Hackage (`latti/latti.cabal`), so a change to it is a release of the sibling repository `../pubgrub-hs` first.

Depends on TASK-29: buildability on each declared platform is a constraint of the resolution that covers them; while one platform is resolved there is nothing to reject.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A project that depends unconditionally on a package whose library is not buildable on a declared platform fails `latti lock`, and the error names the package and the platform
- [ ] #2 When another version of that package fits the bounds and builds on every declared platform, the solver takes it and the lock is written
- [ ] #3 A dependency under a conditional that is false on a platform is not required to build there: `if !os(windows) build-depends: unix` locks with Windows declared
- [ ] #4 Declared platforms that ask for disjoint ranges of one package fail `latti lock`, and the error names the package, the conditional and the platforms
- [ ] #5 Fixtures pin both errors
- [ ] #6 The error of a version that cannot build on a declared platform says that `platforms:` in the project file narrows the declared platforms, and `latti lock` writes no lock
- [ ] #7 A component of a workspace package that is `buildable: False` on a declared platform is skipped there: the project locks, and what the component depends on is not required for that platform
- [ ] #8 With the default platforms, `latti lock` is run on this repository and on the `hls` harness project (`harness/README.md`), and the outcome of each (a lock, or the package and platform that stop it) is in `DESIGN.md` §5's evidence with the index state
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
