---
id: TASK-21
title: What is the shape of a toolchain description?
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-30T09:12:38Z'
labels:
  - toolchain
dependencies: []
type: spike
ordinal: 70000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §10 ("Toolchains") sets the direction and leaves the shape undecided. A toolchain is a compiler plus a target platform, described declaratively: how to query version and capabilities, how to compile one module, how to link, the output file extensions, the shape of the package database. GHC native, GHC to JavaScript and GHC to wasm are then one compiler with three targets, a second compiler (MicroHs) is possible, and `impl()` reads its flavour name from the description. Cabal's shape, one hard-coded module per compiler flavour with the compiler conflated with the target, is rejected there.

`latti` has no such description. What it knows of the compiler is Cabal's `Compiler` and `ProgramDb`, probed by inherited `Distribution.Simple.*` code and kept under a fingerprint of the installation (`latti/src/Latti/Toolchain.hs`), and its GHC commands are rendered by `Latti.Analysis.Ghc` in the order of Cabal's `renderGhcOptions`.

What is blocked: Lattice's own toolchain layer in place of the inherited one (the probes, the compile and link invocations), and any target other than native GHC. None of it can be given acceptance criteria while the description they would be written against has no shape. It needs investigation because the description has to cover what the code asks of GHC today, and what a second target and a second compiler would answer differently.

Two-way for the description's internal shape. One-way for what it shows outside: the flavour name `impl()` reads, and what of the toolchain enters an action's digest (`DESIGN.md` §9).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §10, "Toolchains", states the toolchain description: its fields, and which of them a compile, a link, a registration and `impl()` read, in place of the line that leaves the shape undecided
- [ ] #2 The description is checked against what `Latti.Toolchain` and `Latti.Analysis.Ghc` ask of GHC today, and against one other target or compiler (the JavaScript backend or MicroHs); what did not fit is in the notes
- [ ] #3 Tasks are created for what the answer makes possible
<!-- AC:END -->
