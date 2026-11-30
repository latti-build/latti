---
id: TASK-55
title: A second run reads the workspace from its traces
status: Done
assignee:
  - '@claude'
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T13:57:34Z'
labels:
  - planning
dependencies:
  - TASK-54
priority: high
type: enhancement
ordinal: 123000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Planning's first stage, the workspace, is planning tasks (`Latti.Workspace`): the project file and each workspace `.cabal` file are read through the engine. `latti` runs them in a session that nothing outlives, so the project file and every workspace `.cabal` file are parsed on every invocation, and nothing in `latti` uses the engine's traces of planning tasks.

This is the first stage brought up to date and not made: `latti` keeps the planning session between runs, and a run whose project file and `.cabal` files stand computes no task of the stage. It is also where the oracle of `DESIGN.md` §8 starts ("The oracle is a plan made from nothing"): once a plan is brought up to date, something has to check that it is the plan a run with no traces makes. `latti-projects` holds that check, and each later stage that becomes tasks adds the inputs it reads to it.

`latti`'s own version is an input of every planning task (`DESIGN.md` §11), so a new `latti` plans from nothing.

Depends on TASK-54: the traces and the kept values of planning tasks are the engine's.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `latti` keeps the planning session between runs, and a second run over an unchanged project computes no task of the workspace stage
- [x] #2 An edit to one workspace `.cabal` file reads that package again and no other
- [x] #3 A run by a `latti` of another version computes every task
- [x] #4 `latti-projects` edits the project file and a workspace `.cabal` file, and compares the JSON and Ninja exports of the plan brought up to date with those of a plan made with no traces
- [x] #5 A difference fails the suite and names the input that was edited
- [x] #6 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [x] #1 `cabal build all` and `cabal test all` pass
- [x] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [x] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [x] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. `latti-engine`: `Latti.Engine.Task` gains the file of a `TaskDatabase`, as `Latti.Engine.Trace` has the file of the actions' (`loadTaskDatabase`, `saveTaskDatabase`: a format number, written to a temporary name and renamed, a file that does not decode is `Left`), and `Eq`, so that a session that changed nothing writes nothing.
2. Codecs for the workspace stage's values, with `binary`, a boot library: `Generic` and `Binary` for the package model in `latti-package` (as `latti-parsing` has for `Position`), for the project file in `Latti.ProjectFile`, and for the stage's own values in `Latti.Workspace`, whose tasks become `Kept`.
3. Inputs with fixed meaning in `Latti.Workspace`, so that a task is the same task in every session. `ProjectFileContents`: the project file the invocation names, under a fixed name, so that a trace made over one project file never stands over another. `Latti`: the register of the running latti (DESIGN.md §11), needed by every task in its first round; its content is a parameter of `workspaceTasks`. `CabalFiles` in place of a directory's whole listing: the build directory latti makes in the project root changed the listing between the first run and the second.
4. `Latti.Planning` (new): where the planning database is (`.latti/cache/planning`), reading it (a file that does not read is dropped with a warning) and writing it, and the register of the running latti: its version line with its executable's path, size and modification time, since every development build has one version number; the executable is not read (hashing it cost 0.35 s on the first run of each new executable in a project).
5. `readWorkspace` resumes the session from the database, and writes it back when the workspace was read and the session changed it; a debug line names the tasks computed.
6. `latti`'s `workspace` suite: a second session computes nothing; an edit to one `.cabal` file computes that package and the workspace; another latti computes every task; every task's first round names the register; values read back are the values computed; a copy of a project with what it kept reads its own project file.
7. `latti-projects`: a step that edits an input and compares `latti plan` as JSON and as Ninja, brought up to date from the session kept before the edit, with the plan made with the planning database removed; it also requires the edit to move the plan, names the edited file when the two differ, and puts the file back. In `with-split`, for the `.cabal` file and for the project file.
8. READMEs (`latti`, `latti-engine`, `latti-package`, `latti/test/projects`), then `cabal build -j2 all`, `cabal test -j2 all`, `bootstrap/export-diff.sh OLD NEW`, `latti-projects`.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Decisions made while building, each recorded in `latti/README.md` ("Planning runs whole on every invocation"):
- The register of the running latti is its version line with its executable's path, size and modification time, where `DESIGN.md` §11 says its version: every development build is 0.1.0.0, and a rebuilt latti has to plan from nothing. A digest of the executable was tried first and cost 0.35 s on the first run of each new executable in a project (54 MB through SHA-256).
- The project file is an input with a fixed name. Its key was `file <absolute path>`, so a project copied with its `.latti` would have had its trace checked against the project file of the original.
- A package's location needs the `.cabal` files of its directory, not the whole listing: `.latti` appearing in the project root made the second run compute `location .`.
- The database is a file of its own, `.latti/cache/planning`, written only when the workspace was read and the session changed it.
- The model's serialised form is `Binary` instances in `latti-package`, which gains `binary`, a boot library.

Measured on a copy of this repository, `latti plan --locked --offline latti:exe:latti`: 1,653 MB allocated before, 1,647 MB with the workspace read back, the time the same within noise (0.9 to 1.0 s).

Not run: `bootstrap/check.sh`. The committed export under `bootstrap/` is not rewritten, and the plan changes: `latti` gains the module `Latti.Planning` and `latti-package` depends on `binary`.

Integrated on one line with the other changes of the day and checked there: `cabal build all` and `cabal test all` pass (16 suites), `latti-projects` passes on its nine projects with the two oracle steps, and `bootstrap/check.sh` reports the export, rewritten for the new module and the new dependency in the same commit, is the fixpoint. Found on the way and filed: the database keeps the keys of a package that has left the project (TASK-153).
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
`latti` keeps planning's session between runs, and the workspace stage is brought up to date from it.

- `Latti.Workspace`: every task is `Kept`, with its value in the form `binary` gives it. The package model has `Binary` instances in `latti-package`, which gains `binary`, a boot library; the project file's types have them in `Latti.ProjectFile`.
- So that a task is the same task in every session, the stage has three inputs it had not: the project file under a fixed name (`ProjectFileContents`), where its key held the file's absolute path; the `.cabal` files of a directory (`CabalFiles`) in place of its whole listing, which the build directory `latti` makes changed between the first run and the second; and the register of the running `latti` (`Latti`), which every task needs in its first round.
- `Latti.Planning` (new): the database in `.latti/cache/planning`, read where planning starts and written when the workspace was read and the session changed it, a file that does not read dropped with a warning; and the running `latti`'s register, its version line with its executable's path, size and modification time.
- `Latti.Engine.Task`: `loadTaskDatabase` and `saveTaskDatabase`, a format number and a rename over the old file as the actions' database has, and `Eq` on the database.
- `latti-projects`: the step `PlanAfterEdit` edits a file, writes `latti plan` as JSON and as a Ninja build from what planning kept before the edit and with nothing kept, and requires the two to be the same and not the plan before the edit; in `with-split`, for the `.cabal` file and for the project file.

Verified:
- `cabal build -j2 all` and `cabal test -j2 all`: 15 suites pass. `latti`'s `workspace` suite has the session cases (nothing computed over an unchanged project, an edit's reach, a copied project, another latti, a second `.cabal` file), `latti-engine`'s `task` suite the database as a file.
- With the executable, `-v` naming the tasks computed: in a copy of this repository a first `latti plan` computes 14 tasks, a second none, and after an edit to `latti-engine/latti-engine.cabal` `package-file latti-engine/latti-engine.cabal` and `workspace`; a copy of the executable computes every task.
- `bootstrap/export-diff.sh OLD NEW`: no difference in the exports of 10 projects.
- `latti-projects`: 9 projects pass. Against a `latti` built with the file inputs' digests made constant, it fails at `with-split`, naming `with-split.cabal`.

Not verified: a `latti` whose version line differs was not built; the register's reach is shown with a named latti in the `workspace` suite and with a copy of the executable. The oracle's failure was seen for the `.cabal` edit only, since a project stops at its first failed step. `bootstrap/check.sh` was not run, and the committed export is not rewritten though the plan changes (a new module, `latti-package` on `binary`).

Left as they are: the database never forgets a task nothing asks for any more, and the workspace's value holds every model a second time. Reading the workspace back saves nothing measurable (6 MB of 1.65 GB allocated). `DESIGN.md` is unchanged: §11 says latti's version is the input, and what `latti` takes for it is in `latti/README.md`.
<!-- SECTION:FINAL_SUMMARY:END -->
