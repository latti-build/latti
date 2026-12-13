---
id: TASK-136
title: >-
  How do a Configure unit's actions take what the `.buildinfo` adds, when the
  script runs as an action?
status: To Do
assignee: []
created_date: '2026-11-30T09:05:07Z'
updated_date: '2026-12-13T09:43:16Z'
labels:
  - graph-constructor
  - setup
dependencies: []
type: spike
ordinal: 183500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
`DESIGN.md` §3 and §8 make a Configure package's script an action: it writes `<pkg>.buildinfo`, "a second input of the unit's compile, link and register nodes", and the unit's provider carries the file as an artifact. They do not say how those nodes take what the file adds. An action's command is a value made when the graph is made (§8, *commands are values*), before the script runs, and a `.buildinfo` may hold any build field (§2): `include-dirs`, `cc-options` and `extra-libraries`, which change a command's arguments, and also `c-sources` or `other-modules`, which would add nodes, where §8 lets a dynamic output add edges and never nodes.

`latti` avoids the question: it runs the script while the graph is made, so that what the `.buildinfo` adds is in the actions (`latti/README.md`, "Is it the design?"). That is what keeps a Configure unit's analysis from being a planning task (TASK-59), and it is the work blocked: a provider that carries the `.buildinfo`, with no run of the script at analysis time, cannot be written until the answer is.

Decided already (§8, "No program runs before the graph exists"): the script is its configure action and nothing else, and no analysis waits for it, so an analysis that fetches the script's output is not an option. Two forms are left. The commands take the fields at run time, from a response file that an action renders from the `.buildinfo`. Or the fields a `.buildinfo` may hold are narrowed to those that change arguments only. One-way for the export, whose commands a committed `build.ninja` holds and Ninja must run with latti absent (§13); two-way within `latti build`.

With either form the spike settles what happens to a field that would add a node, should the count find a template that substitutes one (`c-sources: @EXTRA_SRCS@`, say). Refusing the field, with an error that names it, is one option. §8's rule for a component whose modules an action names (it compiles as a dependency's does, the names in a response file) covers modules and not C sources, each of which is a node whose object reaches a library through `ar`.

Evidence so far, a sample and not the count: the templates of four Configure packages, read from a local cabal cache: `unix` 2.8.8.0 and `resolv` 0.2.0.3, each a `.buildinfo.in`, and `process` 1.6.30.0 and `old-time` 1.1.1.0, each a `.buildinfo` shipped as written. The fields a script substitutes there are `extra-libraries` (`unix`, `resolv`) and `cpp-options` (`resolv`), which change arguments only. `install-includes`, which names a header to install and so a node, is in three of them (`unix`, `process`, `old-time`), each time with a literal value, so known without running the script. `network` 3.2.9.0 ships no template. What it shows: the response-file form would cover these four. What it does not show: how many of the index's Configure packages substitute a field that adds a node, which only the count says; and whether a literal value in a template may be read when the graph is made, since a script need not write its `.buildinfo` from a template.

What settles it: which fields the `.buildinfo` templates of the index's Configure packages set, counted over the index, and whether the Ninja export can run the chosen form.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A document holds the count of the build fields that the `.buildinfo` templates of the index's Configure packages set, and of those a script substitutes, with the index state it was counted at
- [ ] #2 `DESIGN.md` §3 and §8 say how a Configure unit's compile, link and register nodes take what the `.buildinfo` adds, and what happens to a field that would add a node
- [ ] #3 Tasks that build the answer are created in the backlog, and the line of `DESIGN.md` that names this spike is removed
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
A worked form of the response-file option, from how cargo-dyndrv passes a build script's output on (it splits what the script prints into flags for the crate itself and flags for every crate that links it). Not decided; the count this spike asks for still settles whether it is enough. A *buildinfo* action after the configure action reads the `.buildinfo` and writes one response-file fragment per consumer: the fields of the unit's own compiles (`ghc-options`, `cpp-options`, `cc-options`, `include-dirs`), the fields of its own links (`extra-libraries`, `extra-lib-dirs`, `ld-options`, `frameworks`), and the fields the registration record takes. A compile or link command names its fragment as an `@file` input piece (`DESIGN.md` §8, *Commands are values*), so the command is fixed when the graph is made and only the fragment's content waits for the script. The register action merges the record's fragment into the record it writes from the provider, and dependents see what the script added through the record. `latti build` would do the conversion in-process, and the Ninja export would run a generated `sh` script, as it does for the module graph. It answers nothing for a field that would add a node (`c-sources`, `other-modules`, `install-includes`).
<!-- SECTION:NOTES:END -->
