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

The package's name, version and `cabal-version`; its flags; its
libraries, executables, test suites and benchmarks; and of their build
fields `build-depends`, `exposed-modules` and `other-modules`. The other
fields of `DESIGN.md` §2 are not read yet (`PLAN.md`, piece 12).

## Is it the same as cabal?

`model-differential`, in `cabal-parsing-description`, reads every file
with both and compares the model with the same projection of
`Cabal-syntax`'s `GenericPackageDescription`.

```console
$ cd cabal-parsing-description
$ cabal run model-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar

  patched by Cabal-syntax, read as written by the model: 5
  patched by Cabal-syntax, refused by the model: 26
  same: 202216

$ cabal run model-differential -- ../../cabal

  refused by Cabal-syntax, read by the model: 175
  refused by both: 98
  same: 6807
```

Every file `Cabal-syntax` reads as published, the model reads the same.
It reads more: a value parser takes what any `cabal-version` allows, so
a file is not refused for a construct newer than the version it
declares.

The 31 that differ are revisions `Cabal-syntax` reads only after
patching the bytes, by checksum
(`Distribution.PackageDescription.Quirks`): files with a field name
without its dash, a `\DEL` character, an operator glued to the next. The
model has no such table, so it refuses 26 of them and reads 5 as they
were written.
