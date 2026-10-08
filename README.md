# cabal-parsing

A reimplementation of cabal's file parsers, from the `.cabal` byte stream up
to a `GenericPackageDescription`, checked against the originals file by file.

### [`latti-parsing/`](latti-parsing/README.md)

The field layer: the lexer and parser for the `.cabal` / `cabal.project`
format, up to fields and sections. A reimplementation of
[`Cabal-fields`][cabal-fields] on vendored `flatparse`-style combinators in
place of Alex and Parsec. Needs nothing outside GHC's boot libraries.

### [`cabal-parsing-description/`](cabal-parsing-description/README.md)

Everything between `[Field Position]` and a `GenericPackageDescription`. Uses
`Cabal-syntax`'s `FieldGrammar` unchanged and reimplements the plumbing around
it.

### [`differential/`](differential/)

Runs this repository's field parser and `Cabal-fields` side by side over a
corpus and reports every disagreement. Kept in its own project, because it
needs the reference implementation.

### [`latti/`](latti/README.md)

A prototype `latti` (`build`, `test`, `update`) built on cabal-install's
planner and builder, and the parts of the Cabal library and of
cabal-install-solver they run, carried as source; the rest was cut away. It
depends on `Cabal-syntax` only.

The parsing packages are each verified against the implementation they replace on all 199,633
`.cabal` files in the Hackage index; see its README for what that means and how
to reproduce it.

## Building

`Cabal-syntax` 3.17 is not on Hackage yet, so it and the `Cabal-fields` it
depends on come from a sibling checkout of the cabal repository:

```
<parent>/latti           (this repository)
<parent>/cabal-fields    (a checkout of haskell/cabal)
```

cabal solves a project as a whole, so that checkout is needed to build anything
here -- `latti-parsing` included, even though on its own it needs nothing
outside GHC's boot libraries.

```console
$ cabal build all
$ cabal test all
```

[cabal-fields]: https://github.com/haskell/cabal/tree/master/Cabal-fields
