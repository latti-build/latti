---
id: TASK-114
title: Preferred versions first in resolution, a deprecated one as a last resort
status: To Do
assignee: []
created_date: '2026-11-24T08:54:50Z'
updated_date: '2026-11-30T09:19:08Z'
labels:
  - solver
milestone: m-6
dependencies: []
type: feature
ordinal: 186000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §5 has the solver take the newest release inside a package's preferred range that the constraints admit, and one outside it only when they admit none, with a warning that names the package, the version and the range. A maintainer deprecates a version on Hackage to say it should not be used, and `latti` undoes that for every user of the package: the index reader parses each package's `preferred-versions` into `packagePreferences` (`Distribution.Client.IndexUtils`), nothing reads that field, and `pubgrub-cabal` chooses a deprecated version like any other. On the `hls` harness that is the one difference from cabal-install's plan, `open-browser` 0.4.0.0 for 0.3.0.1.

The work starts in `pubgrub-cabal` (on Hackage, from `../pubgrub-hs`): its `Preference` names one version of a package, and this needs an order over a package's releases, and a way for the provider to say that it fell back. `latti` takes it from a release. A held package, a namespace's preference for the main plan's choice and an installed package still come first.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Among the source releases the constraints admit, the solver takes the newest inside the package's preferred range, and one outside it only when none inside it is admitted
- [ ] #2 The range is read at the solve's index state, and the same solve gives the same resolution on another machine
- [ ] #3 A solve that chooses a version outside its range warns, naming the package, the version and the range, and says how to move to another
- [ ] #4 On the `hls` harness `open-browser` resolves to 0.3.0.1, as cabal-install resolves it
- [ ] #5 A test resolves a package whose newest release is deprecated, once where an older one fits and once where a constraint asks for the deprecated one
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
