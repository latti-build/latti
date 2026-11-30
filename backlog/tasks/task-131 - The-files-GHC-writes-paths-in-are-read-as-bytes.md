---
id: TASK-131
title: The files GHC writes paths in are read as bytes
status: To Do
assignee: []
created_date: '2026-11-30T09:05:06Z'
updated_date: '2026-11-30T09:12:46Z'
labels:
  - graph-constructor
dependencies: []
type: enhancement
ordinal: 116500
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The build reads back files that name other files: the module graph's makefile (`ghc -M`'s, or the dependency plugin's), which the dyndep file of a component's compiles is made from; the C compiler's dependency file; a compile's interface dumps, which name what Template Haskell read; and the dyndep file itself. A file name is bytes on POSIX and UTF-16 code units on Windows, and neither is a `String` (`DESIGN.md` §14, *Paths, text and order*). `Latti.Build` reads the makefiles as text by the locale's encoding (`readFile'`), decodes an interface dump's lines as lenient UTF-8, and writes the dyndep file as UTF-8 and reads it back by the locale; `Latti.Depfile` parses `String`s.

So under a locale that is not UTF-8, or for a source whose name is not valid in the locale's encoding, a discovered input is recorded in the trace under a path that is not the file's: its change is not seen, or the build stops on an input that does not exist.

`Latti.Depfile` takes bytes and gives `OsPath`s whatever the rest of the graph holds, so this waits for nothing.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 `Latti.Depfile` parses the bytes of a makefile, a C dependency file, an interface dump and a dyndep file, and gives `OsPath`s; `Latti.Build` decodes none of them by the locale or as lenient UTF-8
- [ ] #2 The `depfile` suite shows, on POSIX, that a makefile and an interface dump naming a file whose name is not valid UTF-8 give the path that names that file
- [ ] #3 On Windows a name in these files is decoded by the encoding GHC and the C compiler write it in, and the code says which that is
- [ ] #4 The exports are byte-identical (`mise run export-diff -- OLD NEW`)
<!-- AC:END -->

## Definition of Done
<!-- DOD:BEGIN -->
- [ ] #1 `cabal build all` and `cabal test all` pass
- [ ] #2 `cabal run latti-projects` passes, when the change touches `latti/` or `latti-engine/`
- [ ] #3 `mise run bootstrap-check` passes; a change to the plan, the lock or the exporter rewrites the committed export in the same commit
- [ ] #4 `DESIGN.md` is changed only where the design changed; `latti/README.md` says what `latti` does differently from it
<!-- DOD:END -->
