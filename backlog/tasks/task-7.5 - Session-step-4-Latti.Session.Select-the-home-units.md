---
id: TASK-7.5
title: 'Session step 4: Latti.Session.Select, the home units'
status: To Do
assignee: []
created_date: '2026-11-18T08:47:00Z'
updated_date: '2026-11-18T09:28:00Z'
labels: []
dependencies:
  - TASK-7.1
parent_task_id: TASK-7
type: feature
ordinal: 95000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A pure function over the plan's unit graph (an adjacency map and what each unit is, so that its tests need no plan): given the requested components, the home units by GHC's closure rule (every unit on a path between two home units is home), and the reasons a session cannot be made, each naming the unit:

- a unit the rule makes home that has no actions: a pre-existing unit of the compiler's db, or a Custom or Hooks package, which builds through its Setup executable. Such a package of the project is built like a dependency instead, and its own files get no flags (TASK-7.7 says so to the editor);
- for `repl` only, an instantiation of an indefinite unit (code generation fails, `DESIGN.md` §13).

The requested components: for the helper, every component of every project package that builds in-library, test suites and benchmarks included (`DESIGN.md` §6); for `repl`, its targets. A unit from a repository the rule makes home is shown in the plan printout as such ("home: depends on `text`, which is a project package").

It follows what TASK-7.1 found.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Session.Select` is a pure function over an adjacency map and what each unit is: given the requested components, the home units by GHC's closure rule
- [ ] #2 It reports, naming the unit, a home unit that has no actions: a pre-existing unit of the compiler's db, or a Custom or Hooks package
- [ ] #3 For `repl` only, it reports an instantiation of an indefinite unit, naming it
- [ ] #4 Tests cover the `p → q → r` example of GHC's guide, a project override with dependents from a repository, a Custom package on a path between two home units, and Backpack
- [ ] #5 A unit from a repository that the rule makes home is shown as such in the plan printout
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` states what the change makes true: the item's status and, where the prototype departs, §17
<!-- DOD:END -->
