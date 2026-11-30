---
id: TASK-63
title: How is the dependency plugin built for and run by a static GHC?
status: To Do
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T09:19:06Z'
labels:
  - plugin
  - module-graph
  - windows
milestone: m-5
dependencies: []
priority: high
type: spike
ordinal: 131000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The dependency plugin runs on a dynamic GHC only (`DESIGN.md` §10; `Latti.Plugin.pluginSupported` asks `ghc --info` for `GHC Dynamic`), and the usual GHC on Windows is static, so a workspace component there gets `ghc -M`. `DESIGN.md` §10 has the plugin compiled "in the compiler's own way", but how a static GHC builds and loads it has not been tried, so no criteria can be written for doing it.

What is blocked: the milestone "Per-module builds from a shared store" has `latti-parsing` build module by module on Windows as on Linux, in CI, and the per-module split of a workspace component (TASK-15) is made from the plugin's JSON. `ghc -M` gives the import and CPP edges without per-module options, package dependencies or preprocessor (`DESIGN.md` §10), so whether the split can be made from it, where the plugin cannot run, is part of the question.

A static GHC is not Windows' alone: a GHC on Linux whose `ghc --info` says `GHC Dynamic: NO` may answer most of it without a Windows machine.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §10 says how the dependency plugin is built for and run by a static GHC 9.12, or that it cannot be and why
- [ ] #2 `DESIGN.md` §10 says what the discovery edge of a workspace component is on a static GHC, and whether the per-module split is made from it there
- [ ] #3 Actionable tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
