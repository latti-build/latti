# latti-package

Lattice's model of a cabal package (`DESIGN.md` §2), and the parser that
makes it from the fields of `latti-parsing`. It depends on GHC's boot
libraries only: no `Cabal-syntax`.

```haskell
parsePackage :: ByteString -> Either String Package
```

A `Package` is what a `.cabal` file says of the fields Lattice acts on.
Common stanzas are expanded into the components that import them, a
file older than sections is given them, and each component's build
fields are in guarded blocks, each with the conjunction of the
conditions on its path in the file. The model has no positions and no
warnings.

## What it reads

Every field of `DESIGN.md` §2's table. Of the package: its name,
version, `cabal-version` and `build-type`, the `setup-depends` of its
`custom-setup` stanza, its flags, `data-files` and `data-dir`. Of its
libraries, executables, test suites and benchmarks: a library's
`exposed-modules`, `reexported-modules` and `signatures` and a
sublibrary's `visibility`, an executable's `main-is`, a test suite's or
benchmark's `type` and `main-is`, and every build field: dependencies,
modules, sources and directories, languages and extensions, options,
and libraries. The legacy `build-tools`, `hs-source-dir` and
`extensions` join their successors.

A test suite's or benchmark's `type` is what cabal makes of it: the one
given, or from `cabal-version: 3.8` `exitcode-stdio-1.0` where a
`main-is` is, or a test suite's `detailed-0.9` where a `test-module` is.
Its `main-is` is kept for `exitcode-stdio-1.0` only, as cabal keeps it.

A path to a source is below the package (`Latti.Package.Path`): `/` and
`\` both separate, `..` takes away the segment before it, and a path
that is absolute or climbs out is an error naming the field. A search
directory (`include-dirs`, `extra-lib-dirs`, `extra-framework-dirs`)
may also be an absolute directory of the system. `main-is` is below a
source directory and may climb out of it (`main-is: ../tests.hs` beside
`hs-source-dirs: test`); whether it stays in the package is known once
it is joined with the source directories, when a component is
configured.

## Is it the same as cabal?

`model-differential`, in `cabal-parsing-description`, reads every file
with both and compares the model with the same projection of
`Cabal-syntax`'s `GenericPackageDescription`.

```console
$ cd cabal-parsing-description
$ cabal run model-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar

  patched by Cabal-syntax, read as written by the model: 17
  patched by Cabal-syntax, refused by the model: 26
  refused by the model's path rule: 3
  same: 202201

$ cabal run model-differential -- ../../cabal

  refused by Cabal-syntax, read by the model: 154
  refused by both: 119
  refused by the model's path rule: 37
  same: 6770
```

Every file `Cabal-syntax` reads as published, the model reads the same,
but those with a path outside the package. It reads more: a value
parser takes what any `cabal-version` allows, so a file is not refused
for a construct newer than the version it declares. A field newer than
the file's `cabal-version` is ignored, as cabal ignores it; without
that, 589 revisions of the index would differ.

The path rule refuses three old revisions of the index (`HsJudy` 0.1,
`crypto-cipher-types` 0.0.1, `haskell-tools-refactor` 0.2.0.0). In the
cabal repository it refuses its test of denormalised paths, the copies
of GHC's `ghc-boot-th` there, whose `hs-source-dirs` is
`../ghc-boot-th`, and the installed package descriptions among its
parser tests, which `Cabal-syntax` reads as packages and whose
`data-dir` is an absolute directory of the machine that installed them.

`Cabal-syntax` reads 57 revisions only after patching the bytes, by
checksum (`Distribution.PackageDescription.Quirks`): files with a field
name without its dash, a `\DEL` character, an operator glued to the
next. The model has no such table (`DESIGN.md` §2, *Rejected*): it
refuses 26 of them and reads the others as they were written, which for
17 is not what cabal reads. For those 17 the test also reads cabal's
patched bytes with the model and requires cabal's description.

Two things are compared after a translation, because cabal does not keep
what was written. A legacy `build-tools` entry is a build tool
dependency in the model, by Lattice's own rule, which the test applies
to cabal's side too. And before `cabal-version: 3.0` cabal keeps a
`pkg-config` range as intervals, where the model keeps its operators;
the test hands the model's range to cabal for the intervals.

A path is compared in the model's form: cabal keeps it as written, and
the test gives it the model's form by the model's own rule. What is
compared is how each path was split out of the field, not the rule.
cabal keeps a test suite's `main-is` inside its interface, and the main
library's visibility as public, which is not a field there; the test
gives the model's form to both.

cabal refuses a test suite or benchmark unless every path through its
conditionals gives it a `type` cabal knows, and a type it does not know
counts as none; so in a file cabal reads, such a type is only in a
block after one it knows, and the test reaches it there.

Blocks are compared one by one, not joined. The model joins blocks as
cabal does, with two differences. A path is told from another in the
model's form, so `src` and `src/` in two blocks are one directory. And
`extensions` is part of `default-extensions` within a block, so a file
that has both in different blocks joins them in another order than
cabal's, which keeps the two apart until it passes both to the
compiler.

## Is it faster?

Over the latest version of every package in the index (19,663 files,
54 MB), `parsePackage` takes 1.4 s, of which 0.79 s is `latti-parsing`'s
field layer; `cabal-parsing-description`'s full
`GenericPackageDescription` takes 5.3 s on the same files, in the same
run.
