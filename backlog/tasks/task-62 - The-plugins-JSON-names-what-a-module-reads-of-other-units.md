---
id: TASK-62
title: The plugin's JSON names what a module reads of other units
status: Done
assignee: []
created_date: '2026-11-18T09:40:00Z'
updated_date: '2026-11-30T13:23:40Z'
labels:
  - plugin
  - module-graph
dependencies: []
priority: high
type: feature
ordinal: 130000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The dependency plugin writes a module graph as JSON beside the makefile, and `DESIGN.md` §10 has it name what crosses a unit's boundary: per module, the modules of other units it imports with the interface each is read from, and whether `TemplateHaskell` or `QuasiQuotes` is on for it. Those decide what a module's compile reads of the units it depends on (`DESIGN.md` §8, "What a dependent reads of a unit"): the interfaces it imports, and the units' stamps only when it runs splices.

The bundled plugin (`latti/helpers/Latti/Plugin/MakeDeps.hs`) says neither. Its `packages` field maps a package to the names of the modules imported from it, with no interface, and only under `-include-pkg-deps`; it has no field for the extensions; and `packages` is empty for a module that imports a package of which only the record exists, which is the state a module graph is extracted in, before the units of the closure are built. So a per-module compile of a component with dependencies has nothing to take its cross-unit inputs from, and would read every unit of its closure whole.

Nothing reads the JSON yet, so the check is a suite over the JSON of a fixture. The export carries the plugin's source, so the committed export moves with it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The JSON names, per module, the modules of other units it imports, with the interface each is read from
- [x] #2 The JSON says, per module, whether `TemplateHaskell` or `QuasiQuotes` is on for it
- [x] #3 The `packages` field is right for a module that imports a package of which only the record exists
- [x] #4 A suite checks the JSON of a fixture that has a dependency and a module with a splice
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
1. Plugin (`latti/helpers/Latti/Plugin/MakeDeps.hs`): the JSON's `packages` field is written whatever `-include-pkg-deps` says (the flag keeps deciding the makefile alone, so the discovery edge's command line and its makefile do not move); each entry's `modules` becomes a list of objects, the module's name and the interface GHC's finder reads it from (the path the makefile names under `-include-pkg-deps`: the vanilla way's, as the session resolves it from the unit's record). A new per-module field, `splices`, is GHC's own `isTemplateHaskellOrQQNonBoot` on the module's summary, so pragmas in the file count.
2. Check by hand that the result is right against a package db holding only a record (nothing of the package compiled), with the plugin loaded the way the discovery edge loads it (closure flags in a frontend option `@FILE`).
3. Suite `modulegraph` (`latti/test/ModuleGraph.hs`, in `latti/latti.cabal`): builds the plugin from `Latti.Plugin.pluginSource` with the GHC that compiled the suite, as `Latti.Export.pluginActions` builds it; registers a record for the fixture's dependency with nothing compiled; runs the plugin over the fixture's component and compares the JSON's fields. Offline, GHC and ghc-pkg only; says so and passes on a compiler the plugin does not run on. Fixture under `latti/test/module-graph/`: a dependency (record only), a module that imports it, a module with a splice, one without.
4. Docs: `latti/README.md` (the sentence that says the JSON names neither; the test list; the plugin's row), `latti/test/projects/README.md` only if a fixture is added there. `DESIGN.md` §10 already states this; it changes only if the design does.
5. `cabal build -j2 all`, `cabal test -j2 all`; `bootstrap/export-diff.sh OLD NEW` to show the exports move by the plugin's source alone.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Found: `packages` was empty for every module, not only for one that imports a record-only package. The plugin wrote it only under `-include-pkg-deps`, which the discovery edge does not pass; with the flag it was already right for a package of which only the record exists, but the makefile then names the same interfaces, which the dyndep file would give the `--make` compile as inputs.

Decisions, none of them the design's (`DESIGN.md` §10 already says what the JSON names; it is unchanged):
- `packages` is written whatever `-include-pkg-deps` says. The flag decides the makefile alone, so the discovery edge's command line and its makefile do not move, and no plan changes.
- Shape: an entry's `modules` is a list of objects, `name` and `interface`, in place of a list of names, so a module and its interface are said once. The interface is the path GHC's finder gives in the plugin's session, which has no way: the plain `.hi`, as the makefile has it; a compile in another way reads the file with its way's suffix. Paths are rendered as `sources` and `cpp` are: relative to the package's directory where the command line's `-package-db` is, absolute for an installed unit.
- `splices` is one boolean per module, GHC's `isTemplateHaskellOrQQNonBoot` on the module's summary: on by a pragma or by the command line, never for an `.hs-boot` file. Named for what the reader asks (may the compile run code), since it is true for `QuasiQuotes` alone too.
- `Latti.Plugin.pluginRunsOn` is `pluginSupported` without the `Compiler` record, so the suite asks latti's own question of the `ghc` it finds.
- The fixture is `latti/test/module-graph`, not under `test/projects`: `latti-projects` and `export-diff.sh` do not see it. It is a project latti builds (checked by hand).

Checked by hand, with the built `latti` on a copy of the fixture: with `dep` made not to compile, `latti build --keep-going` still wrote `app`'s `modules.json`, naming `../.latti/build/dep-0.1-ccd1354954990f7b/build/Dep/Greeting.hi`, absent then; with `dep` restored the build finished, wrote that file, and a second run was up to date.

`bootstrap/export-diff.sh OLD NEW`: every export with a discovery edge differs, by the plugin's source alone: one file of each Ninja export (`helpers/latti-make-deps/Latti/Plugin/MakeDeps.hs`, `build.ninja` the same) and one value of each JSON export (`helpers[0].commands[0].contents`). The committed export's copy of that file is not rewritten in this change.

Integrated on one line with the other changes of the day and checked there: `cabal build all` and `cabal test all` pass (16 suites), `latti-projects` passes on its nine projects, and `bootstrap/check.sh` reports the committed export is the fixpoint. The committed bootstrap export was rewritten for the plugin's source in the same commit.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The dependency plugin's JSON now names what a module reads of other units (`DESIGN.md` §10). Each `packages` entry lists the modules imported from that unit with the interface GHC's finder reads each from, whatever `-include-pkg-deps` says (the discovery edge does not pass it, so the field was empty for every module), and a `splices` field says whether `TemplateHaskell` or `QuasiQuotes` is on for the module. The makefile and the discovery edge's command line are unchanged. Nothing reads the new fields: that is TASK-15 and TASK-119.

A new suite, `modulegraph`, builds the plugin from the source latti carries with the `ghc` on the `PATH`, runs it as a discovery edge does over `latti/test/module-graph` against a package db that holds only the dependency's record, and checks the fields (7 cases). It works offline, and says so and checks nothing on a compiler the plugin does not run on. `latti/README.md` describes the JSON and no longer says it lacks these.

Verified: `cabal build -j2 all` and `cabal test -j2 all` pass (16 suites). Not run here: `latti-projects`, `bootstrap/check.sh`. The committed export's copy of the plugin source (`bootstrap/x86_64-linux-ghc-9.12.2/helpers/latti-make-deps/Latti/Plugin/MakeDeps.hs`) must be rewritten with `mise run bootstrap-export` before `bootstrap-check` can pass; `export-diff.sh` shows the exports differ by that source alone.
<!-- SECTION:FINAL_SUMMARY:END -->
