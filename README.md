# cabal-parsing

A reimplementation of cabal's file parsers, from the `.cabal` byte stream up
to a `GenericPackageDescription`, checked against the originals file by file.

### [`latti-parsing/`](latti-parsing/README.md)

The field layer: the lexer and parser for the `.cabal` / `cabal.project`
format, up to fields and sections. A reimplementation of the field layer of
[`Cabal-syntax`][cabal-syntax] on vendored `flatparse`-style combinators in
place of Alex and Parsec. Needs nothing outside GHC's boot libraries.

### [`cabal-parsing-description/`](cabal-parsing-description/README.md)

Everything between `[Field Position]` and a `GenericPackageDescription`. Uses
`Cabal-syntax`'s `FieldGrammar` unchanged and reimplements the plumbing around
it.

### [`differential/`](differential/)

Runs this repository's field parser and `Cabal-syntax`'s side by side over a
corpus and reports every disagreement. Also holds the field-layer benchmark.
It has its own `cabal.project`, which says how to run it.

### [`latti/`](latti/README.md)

A prototype `latti` (`build`, `test`, `update`) built on cabal-install's
planner and builder, the parts of the Cabal library they run and the types
of cabal-install-solver, carried as source, and nothing else of
cabal-install. It resolves with PubGrub, and depends on `Cabal-syntax` only.

The parsing packages are each verified against the implementation they replace on all 199,633
`.cabal` files in the Hackage index; see its README for what that means and how
to reproduce it.

## Building

`Cabal-syntax` 3.18 comes from Hackage, so nothing outside the repository is
needed to build it.

```console
$ cabal build all
$ cabal test all
```

[cabal-syntax]: https://hackage.haskell.org/package/Cabal-syntax
