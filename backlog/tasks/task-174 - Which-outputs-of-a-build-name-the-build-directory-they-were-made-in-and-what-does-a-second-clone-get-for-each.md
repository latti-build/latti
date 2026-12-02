---
id: TASK-174
title: >-
  Which outputs of a build name the build directory they were made in, and what
  does a second clone get for each?
status: To Do
assignee: []
created_date: '2026-12-02T04:01:27Z'
updated_date: '2026-12-02T05:46:47Z'
labels:
  - engine
milestone: m-9
dependencies: []
type: spike
ordinal: 60900
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A second clone that builds from the first clone's store (TASK-12) gets outputs made in another directory, materialised in its own build directory. That is right only for an output that does not say where it was made, and some do. Found by reading the code, not by building twice:

- A stamp (`unit.stamp`, `closure.stamp`) holds the absolute path of each of its inputs beside its digest (`Latti.Build`), and the compiles of every dependent read the stamps of their closure, so two clones never agree on a stamp.
- A shared library and a dynamic executable carry the directories of their dependencies' libraries as absolute rpaths, taken from the providers' records (`Latti.Provider`, `Latti.Analysis.Link`); only an internal library's directory is relative to the file that loads it.
- A Setup-mode unit is configured with an absolute prefix under the project's build directory, and its record is the one its Setup writes.
- A configure script is given absolute paths, and writes them into what it generates.

`Paths_<pkg>` holds directories relative to the project root (TASK-169). What else names the directory is not known: an object's debug information, a source location in an error message, a `LINE` pragma a preprocessor writes.

`DESIGN.md` §9 ("Known limit") has these outputs as not shareable across store roots, and leaves that to TASK-9. It says builds on one machine do not meet the limit, which holds for a store that outputs live in, and not for one whose outputs are materialised in each clone's build directory. So this is a question about `latti`'s build directory, and its answer goes in `latti/README.md`; what it finds is part of what TASK-9 needs.

Blocked: TASK-12, whose criteria cannot say which actions a second clone runs until it is known which outputs it may share. Running the links again is not enough of an answer: a library linked again changes its unit's stamp, and with it the input of every compile downstream, so the second clone would compile everything.

Options, for each kind of output. Make it not name the directory: an rpath relative to the file that loads it, as an internal library's is, and a stamp over rooted paths. Key its action by the checkout, so that it is not shared and the second clone runs it, with what that changes downstream. Or build the units of dependencies in a directory under latti's cache root, one for every project, which is a first part of having no per-project build directory (`DESIGN.md` §9).

A fourth option is to skip the step in between: the outputs of every unit live under latti's cache root, named by their action (`DESIGN.md` §9), and nothing is materialised in a checkout.

What the comparison weighs, for each option: absolute rpaths and registration records; Setup phases and configure scripts; source paths in debug information and in messages; an action whose identity depends on inputs it discovers; an action's logical identity against the path it runs at; how a finished output is published when a build fails or two run at once (TASK-176); the Ninja export, which runs with no `latti`; and how much of the work survives a project having no build directory of its own (`DESIGN.md` §9). A shared place for outputs does not make them independent of the source checkout's path, and says nothing of two store roots, which stays TASK-9's question.

Two-way: the store and the traces are caches, and their format changes with a version.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A fixture with a dynamic executable, a preprocessed module, a Configure unit and a Setup-mode unit is built at two paths, on Linux and on Windows, and the outputs that differ are listed in the notes, each with what in it names the directory
- [ ] #2 `latti/README.md` says, for each kind of output that names its build directory, what a second clone gets: the output made not to name it, an action keyed by its checkout and run again, or a directory shared by every project
- [ ] #3 The answer leaves a second clone compiling no module: it is shown that no input of a compile differs between the two paths
- [ ] #4 Tasks are created for what the answer makes possible, and TASK-12 depends on them
- [ ] #5 The answer says, for what it chooses, how much of the work survives a project having no build directory of its own (`DESIGN.md` §9), and what the Ninja export does
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
