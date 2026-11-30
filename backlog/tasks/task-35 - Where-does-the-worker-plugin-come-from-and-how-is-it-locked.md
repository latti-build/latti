---
id: TASK-35
title: Where does the worker plugin come from, and how is it locked?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:15:06Z'
labels:
  - worker
dependencies: []
type: spike
ordinal: 110000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §10 has a persistent GHC worker for the single-module compiles of workspace packages, after MercuryTechnologies/ghc-persistent-worker: a frontend plugin that turns GHC into a server, reading compile requests on stdin and answering on stdout, with loaded libraries and bytecode kept warm. Lattice owns the pool and speaks the plugin's protocol, and uses neither that project's Unix-socket orchestrator nor its client. The plugin is a GHC-side helper: Haskell code that Lattice builds against the project's GHC into the store on first use (§10, "GHC-side helpers"). Where it comes from, and whether it is a lock entry, is undecided, and §10 names this spike for it.

The options are the two §10 weighs for the dependency plugin. Bundled as source in the `latti` executable: nothing resolves it, it is not in the lock, and its digest is its source's and the toolchain's. That rule holds as it stands only if the plugin's closure is the compiler's boot packages, which has not been checked, and it means keeping a copy compiling across GHC versions. Or a published package, resolved in a namespace of its own: a version, a lock entry, and a release per change of the GHC API for code that only `latti` runs.

One-way: the answer fixes the digest of every compile that goes through a worker (§9), and it meets the export rule that no latti helper appears in a command (§13), which holds today because the export runs one-shot GHC with the same arguments.

ghc-persistent-worker is not checked out beside this repository. Reading it also answers two things the pool cannot be specified without: whether the plugin serves requests with no orchestrator in front of it, and whether it builds for and loads in a static GHC, the usual one on Windows (for the dependency plugin that question is TASK-63).

It blocks the worker pool: workspace modules compiled by requests to workers, where each is a `ghc -c` process of its own.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Answered in `DESIGN.md` §10: the packages the worker plugin depends on, and whether all of them are boot packages of the GHC versions Lattice supports
- [ ] #2 `DESIGN.md` §10 says where the worker plugin comes from, bundled source or a resolved package, and whether it is a lock entry; §9 and §13 follow it for its digest and for the export
- [ ] #3 Answered in `DESIGN.md` §10: whether the plugin's stdin and stdout protocol serves compile requests without that project's orchestrator, and whether the plugin builds for and loads in a static GHC
- [ ] #4 Tasks are created for what the answer makes possible: workspace modules compiled through a worker pool
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
