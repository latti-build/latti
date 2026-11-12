---
id: TASK-188
title: A file in the fields format is decoded once and read as `Text`
status: Done
assignee:
  - '@claude'
created_date: '2026-12-13T08:55:30Z'
updated_date: '2026-12-13T09:35:37Z'
labels:
  - text-order
dependencies: []
type: enhancement
ordinal: 203500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The field layer (`latti-parsing`) takes any bytes, as `Cabal-syntax`'s does, and has no check that they are UTF-8. Each reader above it therefore carries a rule of its own for bytes that are not: `latti-package` makes a U+FFFD of each in a descriptive field, and a field name is lower-cased byte by byte as Latin-1, which breaks a character outside ASCII apart. The rule is repeated wherever a file is read, and nothing in a type says that it was applied.

`DESIGN.md` §14 (*Paths, text and order*) decides otherwise: a `.cabal` file, a `.buildinfo`, a `cabal.project` and `latti.lock` are decoded once, where their bytes are read, and everything after that takes `Text`. Whoever decodes decides what becomes of bytes that are not UTF-8: Lattice's own readers refuse the file, and `cabal-parsing-description`, which takes what `Cabal-syntax` takes (§7), repairs them as cabal does, so the derived index holds what cabal reads. One revision of the Hackage index is not UTF-8 (`nat` 0.1), and the package model refuses it.

It is a breaking change of `latti-parsing`'s interface, which its changelog records.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `readFields`, `readFields'` and `parseDocument` of `latti-parsing` take `Text`, and its tokens, names, field lines and section arguments hold `Text`
- [x] #2 `latti` refuses a `.cabal` file, a `.buildinfo`, a `cabal.project` and a `latti.lock` that is not UTF-8, with an error that says where the file stops being UTF-8
- [x] #3 `cabal-parsing-description` reads a file that is not UTF-8 as `Cabal-syntax` does: `gpd-differential` reports no disagreement over the Hackage index and the cabal repository
- [x] #4 Given the same text, the field layer and `Cabal-syntax`'s agree: `differential` reports no disagreement over the Hackage index, the cabal repository and both fuzzers
- [x] #5 `model-differential`, `solver-differential` and `description-differential` report no disagreement but on a revision that is not UTF-8, which the model refuses
- [x] #6 The exports do not move: `mise run export-diff -- OLD NEW` passes between a `latti` built before the change and one built after
- [x] #7 `DESIGN.md` §2, §7 and §14 state the decision, its evidence and the alternatives not taken, and `latti-parsing`'s README, grammar and changelog describe a parser of text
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
1. Rebase the change that makes the field layer read `Text` (the vendored flatparse combinators over the array of a `Text`, `Latti.Fields.Decode`, `Latti.Fields.Bytes`) onto main, and port the callers main gained since.
2. `cabal build all`, `cabal test all`, `latti-projects`.
3. Regenerate the bootstrap export for the new modules and run the fixpoint check.
4. Run the five differentials over the Hackage index and the cabal repository, and `export-diff` against a `latti` built from main.
5. Bring `DESIGN.md` §2, §7 and §14 to the decision, with no status on any item.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Rebased onto main; one caller main had gained needed porting (`Latti.Unit.Model.searchDirs`, to the short byte strings `Latti.Package.Path` takes), and `Latti.PackageDescription.readBuildInfo` reads through `latti-package`'s strict reader.

Verification, x86_64 Linux, GHC 9.12.2, Hackage index of 2026-12-07 (203,530 `.cabal` revisions) and a cabal checkout: `cabal build all`; `cabal test all`, 21 suites pass; `cabal run latti-projects`, 9 projects ok; `sh bootstrap/check.sh`, the export is the fixpoint; `sh bootstrap/export-diff.sh` between a `latti` built from main and one built from the change, no difference in the exports of 10 projects.

Differentials. `differential`: 0 disagreements over the 203,530 revisions (one, `nat` 0.1, not UTF-8 and compared after repair), the 13,965 files of the cabal checkout (10 not UTF-8, compared after repair), 200,000 inputs of `--fuzz` and 500,000 of `--fuzz-lines`. `gpd-differential`: 203,530 the same; in the cabal checkout 10,029 the same and 10 with the same verdict and a different error message, the copies of `gluedop.cabal` that `cabal-parsing-description/README.md` documents. `model-differential` over the index: 203,374 the same, 104 the same with a warning for a field cabal does not know, 27 patched by Cabal-syntax and refused by the model (`nat` 0.1 among them), 17 patched and read as written, 3 refused by the path rule, 5 with a `main-is` outside the package; over the cabal checkout, 10 refused for not being UTF-8 (copies of `utf8.cabal`). `solver-differential` and `description-differential` report the classes they had (a foreign library the model leaves out, how a path is spelled, a value repeated within a block, how the ranges of a dependency associate) and one new class, a file refused for not being UTF-8, for the same 10 copies of `utf8.cabal`; neither reports a revision read differently.

What `latti` says, run on a copy of the `configure` fixture with a Latin-1 byte added: `cabal.project:2: not UTF-8 at column 7`; `Error parsing cabal file ./configure.cabal: 19:7: not UTF-8`; `latti.lock:11: not UTF-8 at column 7`; and for a `.buildinfo` the configure script wrote, `configured.buildinfo: 2:7: not UTF-8`. Each exits 1.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The field layer reads `Text`: the vendored flatparse combinators walk an index into the array of the `Text`, and a token, a name, a field line and a section argument are slices of it; offsets and columns still count bytes (`Latti.Fields.Bytes`). `Latti.Fields.Decode` decodes a file and says where it stops being UTF-8. `latti-package` and `latti` decode strictly and refuse a `.cabal` file, a `.buildinfo`, a `cabal.project` or a `latti.lock` that is not UTF-8; `cabal-parsing-description` repairs such bytes as cabal does. A name is lower-cased in `A` to `Z` only. `DESIGN.md` §2, §7 and §14 state the decision. Verified by `cabal test all`, `latti-projects`, the bootstrap fixpoint check, `export-diff` against main, and the five differentials over the Hackage index of 2026-12-07 and a cabal checkout, with no revision read differently; `nat` 0.1, the one revision of the index that is not UTF-8, is refused by the model. The tests of the field layer still make bytes and enumerate no character outside ASCII: TASK-189.
<!-- SECTION:FINAL_SUMMARY:END -->
