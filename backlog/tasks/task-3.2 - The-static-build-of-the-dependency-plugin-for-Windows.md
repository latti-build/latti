---
id: TASK-3.2
title: Find how the dependency plugin runs on a static GHC, for Windows
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:26:00Z'
labels:
  - module-graph
  - windows
dependencies: []
parent_task_id: TASK-3
priority: high
type: spike
ordinal: 22000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The dependency plugin runs on a dynamic GHC only (`DESIGN.md` §10; `Latti.Plugin.pluginSupported`), and the usual GHC on Windows is static, so a workspace component there gets `ghc -M`. How the plugin is built for, and run by, a static GHC is not known. The per-module split (TASK-15) reads the plugin's JSON, and M0's done-when holds on Windows (TASK-20).

What is expected of the design: the plugin builds against a static GHC 9.12 and runs in it, so that on Windows the discovery edge of a workspace component runs the plugin, not `ghc -M`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `DESIGN.md` §10 says how the dependency plugin is built for and run by a static GHC, as planned
- [ ] #2 Actionable feature tasks that build the design are created in the backlog, and whatever depended on this spike depends on them
<!-- AC:END -->
