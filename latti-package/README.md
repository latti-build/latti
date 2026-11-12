# latti-package

Lattice's model of a cabal package (`DESIGN.md` §2), and the parser that
makes it from the fields of `latti-parsing`. It depends on GHC's boot
libraries only: no `Cabal-syntax`.

```haskell
readPackage  :: ByteString -> Validation (NonEmpty String) Package
parsePackage :: Text       -> Validation (NonEmpty String) Package
```

A `.cabal` file is text, in UTF-8 (`DESIGN.md` §14). `readPackage` decodes
its bytes and refuses a file that is not UTF-8, saying where it stops being
so; `parsePackage` reads the text. The value parsers read the bytes of that
text in place, and what the model keeps of a value is copied out as bytes.

A `Package` is what a `.cabal` file says of the fields Lattice acts on.
Common stanzas are expanded into the components that import them, and a
file older than sections is given them. Components are by kind and
name, in the order of the file, as cabal keeps them, and two of one
kind with one name are an error. Each component is
a list of guarded blocks, each with the conjunction of the conditions
on its path in the file, and each a `Component a`: the fields of the
component's kind `a` (`LibraryFields`, `ExecutableFields`,
`TestFields`), which files put under conditionals too, and the
`BuildFields` every component has. A common stanza and a `.buildinfo`
have build fields only. Configuring a component joins the blocks that
hold into one `Component a`. The model has no positions and no
warnings. A `Package` has a serialised form, its `Binary` instance,
which `latti` keeps a workspace package's model in between runs
(`DESIGN.md` §11): the generic form of this version of the model, for
a cache, and no format to exchange.

Reading a file and configuring a component report everything wrong,
not only the first thing, with `Validation`: an `Either` that
accumulates its failures. A step that needs the result of the one
before stops where that one failed: no fields, no `cabal-version`, and
nothing else can be read; a test suite's `type` must be read before its
`main-is` is; and a component's `main-is` is checked once its blocks
are joined. Everything else is read apart and its errors gathered: the
header fields, every stanza, every field of a block and every path of
a field, every conditional, every flag a condition needs, and every
name two components of a kind share. A common stanza's errors are
reported once, where it is. `Latti.Package.Validation` is a narrowed
copy of `validation-micro` 1.0.0.0 (BSD-3-Clause, see
`LICENSE.validation-micro`), vendored rather than depended on so that
the package keeps to the boot libraries.

## What it reads

Every field of `DESIGN.md` §2's table. Of the package: its name,
version, `cabal-version` and `build-type`, the `setup-depends` of its
`custom-setup` stanza, its flags, `data-files` and `data-dir`, the
revision Hackage writes as `x-revision`, its `license` and its
descriptive fields (`synopsis`, `description`, `author`, `maintainer`,
`copyright`, `stability`, `homepage`, `package-url`, `category`). Of
its libraries, executables, test suites and benchmarks: a library's
`exposed`, `exposed-modules`, `reexported-modules` and `signatures` and
a sublibrary's `visibility`, an executable's `main-is`, a test suite's
or benchmark's `type` and `main-is`, and every build field:
dependencies, modules, sources and directories, languages and
extensions, options, and libraries. The legacy `hs-source-dir` and
`extensions` join their successors, and so does a legacy `build-tools`
entry that names one of the package's executables or one of the few
tools known to be the executable of a package of that name; any other
is kept apart, as a program on the search path.

A descriptive field is cabal's text, as its UTF-8. Its lines are joined as
cabal joins them for the file's `cabal-version`: from 3.0 each keeps
its indentation beyond the least indented, and a blank line of the
file is one of the text; before it each is trimmed of the white space
Haskell's `isSpace` takes, Unicode's spaces included, and a line of `.`
is an empty one. Those spaces are listed in the parser, so that what a file
means does not follow the Unicode tables of the compiler. A
`license` is kept as written, with which syntax it is in: an SPDX
expression from `cabal-version: 2.2`, one of cabal's own names before.
Reading an SPDX expression needs the license list of the file's
`cabal-version`, which the model does not carry; the registration
record reads it. The revision is the first `x-revision`, read as a
decimal number, and 0 without one, as cabal's `read` gives it.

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
`Cabal-syntax`'s `GenericPackageDescription`, the unknown-field warning
with cabal's, and every component configured by both. With
`--buildinfo` it reads each file's library and executables laid out as
a `.buildinfo`, with both.

```console
$ cd cabal-parsing-description
$ cabal run model-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar

  configured: main-is outside the package: 5
  patched by Cabal-syntax, read as written by the model: 18
  patched by Cabal-syntax, refused by the model: 26
  refused by the model's path rule: 3
  same: 202091
  same, and both warn about a field cabal does not know: 104

$ cabal run model-differential -- ../../cabal

  refused by Cabal-syntax, read by the model: 154
  refused by both: 119
  refused by the model's path rule: 37
  same: 6755
  same, and both warn about a field cabal does not know: 15

$ cabal run model-differential -- --buildinfo --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar

  refused by Cabal-syntax, read by the model: 24648
  refused by both: 642
  same: 176957
```

Every file `Cabal-syntax` reads as published, the model reads the same,
but those with a path outside the package. It reads more: a value
parser takes what any `cabal-version` allows, so a file is not refused
for a construct newer than the version it declares. A field newer than
the file's `cabal-version` is ignored, as cabal ignores it; without
that, 589 revisions of the index would differ.

The model warns about a field whose name no section of cabal's has;
cabal warns about one its section does not have. Both warn about the
same fields once cabal's are narrowed to names no section has, and to
names not starting with `x-`.

Configuring refuses a `main-is` outside the package from every source
directory, under the path rule: the benchmark of `hledger` 0.24 to
0.25.1, at `../tools/simplebench.hs`.

Of the `.buildinfo` files the test makes from the index, `Cabal-syntax`
refuses 24,648 that the model reads, which is accepting more than cabal
(`DESIGN.md` §7); every one both read, they read the same.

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
next, an author in Latin-1. The model has no such table (`DESIGN.md`
§2, *Rejected*): it refuses 27 of them, the one in Latin-1 among them
for not being UTF-8, and reads the others as they were written, which
for 17 is not what cabal reads. For those 17 the
test also reads cabal's patched bytes with the model and requires
cabal's description.

Three things are compared after a translation, because cabal does not
keep what was written. A legacy `build-tools` entry is a build tool
dependency or a program in the model, by Lattice's own rule, which the
test applies to cabal's side too. Before `cabal-version: 3.0` cabal
keeps a `pkg-config` range as intervals, where the model keeps its
operators; the test hands the model's range to cabal for the intervals.
And a `license` is compared as cabal's parser reads the model's text,
at the file's `cabal-version`, with cabal's SPDX `NONE` where the model
has none.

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

Blocks are compared one by one, and then joined: each component is
configured by the model and by cabal's walk of its conditional tree, on
four platforms and compilers, with the default flags and with every
flag negated. The model joins blocks as cabal does, comparing a
dependency in cabal's form of its range, where `foo -any` is
`foo >= 0` and `foo == 1.4.*` is `foo >= 1.4 && < 1.5`, with two
differences. A path is told from another in the model's form, so `src`
and `src/` in two blocks are one directory, and the test drops repeated
paths from both before comparing. And
`extensions` is part of `default-extensions` within a block, so a file
that has both in different blocks joins them in another order than
cabal's, which keeps the two apart until it passes both to the
compiler.

The model's conversion to the solver's types is in `latti`
(`Latti.Package.Solver`), with a differential of its own,
`solver-differential`, which compares what the solver reads of the
converted model with what it reads of `Cabal-syntax`'s description
([`latti/README.md`](../latti/README.md), "The package model at the
solver's boundary").

## Is it faster?

Over the latest version of every package in the index (19,663 files,
54 MB, index of 2026-11-09), `readPackage` takes 1.59 s, of which 0.83 s
is `latti-parsing`'s field layer, decoding included;
`cabal-parsing-description`'s full `GenericPackageDescription` takes
5.35 s on the same files, in the same run. Each figure is the best of
seven runs (three for the description), each run forcing the whole
result, on one core the run was pinned to; the medians are within 1% of
them. Reading the text's bytes in place costs 2% against the same
parser over a `ByteString`, which takes 1.55 s.
