---
id: TASK-41
title: What is the `latti-hooks` protocol, and where does the shim come from?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T14:20:07Z'
labels:
  - setup
dependencies: []
priority: low
type: spike
ordinal: 90000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A Hooks package (`build-type: Hooks`) builds through a Setup executable: Lattice generates a one-line `Setup.hs`, compiles it with `SetupHooks.hs` and runs it like a Custom Setup, so the whole build is one external process, with no per-module build, no worker and no early cutoff inside it (`DESIGN.md` §3, "Hooks"). `latti-hooks` and its protocol take the Setup executable's place: the hooks run in a shim, and configure, build, copy and register are Lattice's, since a Hooks package is a Simple package plus callbacks. It does not bring per-module builds or the worker back: under `latti-hooks` too a Hooks unit's component compiles with one `ghc --make` per way (§10). §3 has it as a sketch and says it is undecided, naming this spike; §15 lists native Hooks as deferred. Until then a Hooks package builds through its Setup, so nothing is blocked but the native path, and it is worth settling when a Hooks package first appears in a real plan.

Lattice owns the wire because Cabal's own hooks protocol exchanges `Data.Binary` encodings of Cabal's records behind a handshake of structure hashes, which a build tool that does not link the same Cabal cannot speak (§3).

Two questions settle with the protocol.

Where `latti-hooks` comes from and how it is locked (§3, §10, §13). It is built against `Cabal` and `Cabal-hooks` from the package's setup namespace, once per Cabal version, and is added to the Setup compile, never named in a `.cabal` file, so no package resolves it. Either its source, and that of `latti-hooks-protocol`, is bundled as the dependency plugin's is: its digest is its source's and that of the `Cabal` unit it is built against, its dependencies are the setup solve's, and it adds no lock entry, at the cost of `MIN_VERSION_Cabal` across every Cabal version that has the Hooks build type. Or it is published and resolved in the setup namespace, at the cost of a version and a lock entry for code only latti runs. One-way: it fixes the export rule (§13) and the digest of every Hooks unit.

Which node calls which hook. The mechanism is decided (`DESIGN.md` §8, "No program runs before the graph exists"), and the protocol may assume it: no hook is called during analysis; the setup compile builds the hooks executable and actions call it; Lattice schedules no rule, the shim running a component's pre-build rules to completion with Cabal's own executor inside one node of the component, so the protocol needs no call per rule; and what the pre-configure hook's diff adds reaches the component's `ghc --make` in a response file. What is left: which node calls each of the other hooks (the package's configure hooks, the post-build and the install hooks); how a library's archive takes the objects of the modules a diff adds, since `ar` on macOS reads no response file (§8); what the unit's provider carries when a diff may add an exposed module or an `extra-libraries` entry, where §8 computes a provider before any action runs; and what the node that runs the rules declares of the files they write (TASK-157). One-way for the protocol, which is public.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §3 has `latti-hooks` and its protocol as the design: the wire types of each hook, the transport and the protocol version, such that a Hooks package builds with no Setup executable
- [ ] #2 `DESIGN.md` §3 says where `latti-hooks` comes from and how it is locked, and §10 and §13 follow it
- [ ] #3 `DESIGN.md` §3 says which node calls which hook, and how a library's archive and the unit's provider take what a diff adds, in agreement with §8
- [ ] #4 Tasks are created for what the answer makes possible
<!-- AC:END -->
