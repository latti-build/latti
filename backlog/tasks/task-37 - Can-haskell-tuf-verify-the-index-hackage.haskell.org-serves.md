---
id: TASK-37
title: Can haskell-tuf verify the index hackage.haskell.org serves?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:12:49Z'
labels:
  - sources
dependencies: []
type: spike
ordinal: 86000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`latti update` verifies the Hackage index with the `hackage-security` library, through the inherited `Distribution.Client.IndexUtils` (1,093 lines); `latti/src/Latti/Update.hs` calls `Hackage.Security.Client.checkForUpdates`. `DESIGN.md` §5 says what is verified: the repository's metadata against the hackage.haskell.org root keys, three signatures of six, and each tarball against the length and hash the verified index gives. The intent for Lattice's own index code is to build it on the sibling checkout `../haskell-tuf` (`tuf-core`, `tuf-repository`, `tuf-client`, `tuf-hackage`; `CLAUDE.md`, "Sibling checkouts"), a TUF client written against specification v1.0.34.

Whether that can work is not known, and three things say it may not as it stands. `haskell-tuf` lists compatibility with hackage-security's wire format as a non-goal (`../haskell-tuf/CLAUDE.md`), while hackage.haskell.org is understood to serve its metadata in that format, which is older than TUF 1.0; that has not been checked against the repository, and the run this spike asks for checks it. `haskell-tuf` has never run against a real repository, and its interoperability with metadata python-tuf wrote is untested (`../haskell-tuf/README.md`, `TODO.md`). And `tuf-hackage` assumes a layout of per-package delegations (`pkg/NAME.json`) rather than one index tarball as a target.

The answers on offer: `haskell-tuf` learns to read the metadata Hackage serves; `hackage-security` stays the verifier and only the reading of the index becomes Lattice's own; or the move waits for Hackage to serve standard TUF. What §5 promises a user (which keys, which threshold, what a tarball is checked against) must not weaken, whichever it is; the library behind it is two-way.

It blocks replacing the inherited index code: which client that code is written over is this answer.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Answered in `DESIGN.md` §5, from a run of `tuf-client` against hackage.haskell.org: whether it verifies the root, timestamp and snapshot metadata the repository serves and the index they sign, and what `haskell-tuf` lacks where it does not
- [ ] #2 `DESIGN.md` §5 names the client that `latti update` verifies the index with, and §7 follows it where a dependency changes
- [ ] #3 The line on `haskell-tuf` in `CLAUDE.md` ("Sibling checkouts") agrees with the answer
- [ ] #4 Tasks are created for what the answer makes possible: the index read and verified by Lattice's own code
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
