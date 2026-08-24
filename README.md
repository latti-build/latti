# cabal-parsing

A reimplementation of the `.cabal` / `cabal.project` field parser, checked
against the original file by file.

### [`cabal-parsing/`](cabal-parsing/README.md)

The field layer: the lexer and parser for the `.cabal` / `cabal.project`
format, up to fields and sections. A reimplementation of
[`Cabal-fields`][cabal-fields] on vendored `flatparse`-style combinators in
place of Alex and Parsec. Needs nothing outside GHC's boot libraries.

### [`differential/`](differential/)

Runs this repository's field parser and `Cabal-fields` side by side over a
corpus and reports every disagreement. Kept in its own project, because it
needs the reference implementation.

Each package is verified against the implementation it replaces on all 199,633
`.cabal` files in the Hackage index; see its README for what that means and how
to reproduce it.

## Building

```console
$ cabal build all
$ cabal test all
```

[cabal-fields]: https://github.com/haskell/cabal/tree/master/Cabal-fields
