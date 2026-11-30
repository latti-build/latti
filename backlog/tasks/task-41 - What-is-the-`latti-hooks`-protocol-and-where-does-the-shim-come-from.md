---
id: TASK-41
title: What is the `latti-hooks` protocol, and where does the shim come from?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:15:07Z'
labels:
  - setup
dependencies: []
priority: low
type: spike
ordinal: 90000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A Hooks package (`build-type: Hooks`) builds through a Setup executable: Lattice generates a one-line `Setup.hs`, compiles it with `SetupHooks.hs` and runs it like a Custom Setup, so the whole build is one external process, with no per-module build, no worker and no early cutoff inside it (`DESIGN.md` §3, "Hooks"). `latti-hooks` and its protocol take the Setup executable's place: the hooks run in a shim, and configure, build, copy and register are Lattice's, since a Hooks package is a Simple package plus callbacks. §3 has it as a sketch and says it is undecided, naming this spike; §15 lists native Hooks as deferred. Until then a Hooks package builds through its Setup, so nothing is blocked but the native path, and it is worth settling when a Hooks package first appears in a real plan.

Lattice owns the wire because Cabal's own hooks protocol exchanges `Data.Binary` encodings of Cabal's records behind a handshake of structure hashes, which a build tool that does not link the same Cabal cannot speak (§3).

Two questions settle with the protocol.

Where `latti-hooks` comes from and how it is locked (§3, §10, §13). It is built against `Cabal` and `Cabal-hooks` from the package's setup namespace, once per Cabal version, and is added to the Setup compile, never named in a `.cabal` file, so no package resolves it. Either its source, and that of `latti-hooks-protocol`, is bundled as the dependency plugin's is: its digest is its source's and that of the `Cabal` unit it is built against, its dependencies are the setup solve's, and it adds no lock entry, at the cost of `MIN_VERSION_Cabal` across every Cabal version that has the Hooks build type. Or it is published and resolved in the setup namespace, at the cost of a version and a lock entry for code only latti runs. One-way: it fixes the export rule (§13) and the digest of every Hooks unit.

When each hook is called relative to analysis. The pre-configure hook and the pre-build rules produce nodes, so they run before the graph exists; when such programs are built and run is its own question (TASK-96), and it is one-way for this protocol, which is public.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §3 has `latti-hooks` and its protocol as the design: the wire types of each hook, the transport and the protocol version, such that a Hooks package builds with no Setup executable
- [ ] #2 `DESIGN.md` §3 says where `latti-hooks` comes from and how it is locked, and §10 and §13 follow it
- [ ] #3 `DESIGN.md` §3 says when each hook is called relative to analysis, in agreement with §8
- [ ] #4 Tasks are created for what the answer makes possible
<!-- AC:END -->
