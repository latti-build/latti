# cabal-parsing-description

Everything between `[Field Position]` and a `GenericPackageDescription`, on top
of this repository's `flatparse` field parser.

The field grammars come from `Cabal-syntax` and are used exactly as they are —
`packageDescriptionFieldGrammar`, `libraryFieldGrammar`, and the rest, driven by
`parseFieldGrammar`. What is reimplemented is the plumbing around them, which in
`Cabal-syntax` lives in `Distribution.PackageDescription.Parsec`.

```haskell
parseGenericPackageDescription      :: ByteString -> ParseResult src GenericPackageDescription
parseGenericPackageDescriptionMaybe :: ByteString -> Maybe GenericPackageDescription
parseHookedBuildInfo                :: ByteString -> ParseResult src HookedBuildInfo
```

## The pipeline

`Cabal-syntax` interleaves these; here each is a named step with its own module.

| step | where |
|---|---|
| quirk patching, UTF-8 repair, `cabal-version` scan | `Flat` |
| bytes → fields | `latti-parsing` |
| retype for `Cabal-syntax` | `Flat.Convert` |
| pre-1.2 flat files → sections | `Flat.OldSyntax` |
| header fields → `PackageDescription` | `Cabal-syntax`'s grammar |
| sections → `[Stanza]` | `Flat.Sections` |
| `if` / `elif` / `else` conditions | `Flat.Condition` |
| `[Stanza]` → `GenericPackageDescription` | `Flat` |
| whole-package checks, internal-dependency rewrite | `Flat` |

## What changed, and why

**The section fold carries one thing instead of two.** `Cabal-syntax` folds the
sections into a half-built `GenericPackageDescription` inside a
`StateT SectionS (ParseResult src)`, reaching for a lens at every step
(`stateGpd . L.condTestSuites %= snoc`), and reads back out of that half-built
value to answer questions like *is there already a main library?*. But only one
thing genuinely accumulates left to right — the common stanzas in scope. The
growing description is just the answer, assembled early.

So here the fold produces a plain `[Stanza]` in file order and carries only the
common-stanza environment. Assembling those into a `GenericPackageDescription`
is a separate, total function: no state, no lenses, and the duplicate-main-library
check is a question about a list.

**The five component kinds share their shape.** `library`, `foreign-library`,
`executable`, `test-suite` and `benchmark` all parse a name, then a conditional
tree, then check a required field. The original writes that out five times, with
the "missing required field … in all conditional branches" message spelled out
three times. Here it is one helper and two message shapes.

**Conditions are parsed directly.** `Distribution.Fields.ConfVar` makes
`[SectionArg Position]` an instance of Parsec's `Stream` so it can run a second
Parsec pass over the token list. A list of tokens with no state to thread does
not need that: `Flat.Condition` is a plain recursive-descent parser over the
list, in about the same number of lines and without the instance. Leaf values
(OS names, flag names, version numbers) still go through `Cabal-syntax`'s
`Parsec` instances — those are value-layer grammars, the same family as the
field grammars.

**Names say what they mean.** `sectionizeFields` is `desugar`,
`processImports` is `takeImports`, `postProcessInternalDeps` is
`resolveInternalDependencies`, `checkForUndefinedFlags` is
`checkFlagsAreDefined`, and each one carries a comment saying what the rule is
and, where the rule is strange, why.

Quirk patching, UTF-8 validation, `validateTestSuite` / `validateBenchmark`,
`freeVars` and `transformAllBuildInfos` are reused from `Cabal-syntax`: they are
not plumbing.

## Is it the same parser?

`gpd-differential` runs both implementations and compares the resulting
`GenericPackageDescription` with `==`, the warning list exactly, and the errors
as rendered.

```console
$ cd cabal-parsing-description
$ cabal run gpd-differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
checked 199633 entries

  same: 199633

$ cabal run gpd-differential -- ../../cabal-fields
checking 958 files

  same: 957
  same verdict, different error message: 1
```

Every version of every package ever published to Hackage parses to an identical
description, with identical warnings and identical errors.

The one file that differs is `ParserTests/warnings/gluedop.cabal`, and both
implementations reject it. Only the wording and position of the complaint
differ, because the condition parser is a reimplementation rather than a
transcription of Parsec's error machinery: `Cabal-syntax` reports at the last
token it consumed, this one reports at the token it choked on.

The same applies to a *field-layer* syntax error, which reaches the caller as
`show` of a `ParseError` — and `latti-parsing`'s `ParseError` is not Parsec's.
Hackage has no such files (it validates on upload), so none of the 199,633
exercise this path.

## Is it faster?

No — and it is worth being clear about why.

On the 200 largest cabal files in the cabal repository (375 KB), end to end,
both land between 65 ms and 85 ms depending on the run — the difference is
inside the noise.

That is the expected result, and worth stating plainly. The field layer is about
1.9× faster here (3.9 ms against 7.4 ms), but 3.5 ms is under 5% of the total.
The rest is `FieldGrammar` running `Parsec` value parsers over field contents,
which both implementations do identically. A faster field parser does not make
`.cabal` parsing meaningfully faster; the value layer would have to move too.

## platform-forks

Not part of the parser: a measurement that needs `GenericPackageDescription`
and so lives in the one package allowed to depend on `Cabal-syntax`. It
evaluates each library's conditionals on the tier-1 platforms and on several
GHC versions, and reports how often a universal lock would have to fork. The
figures and the decision they support are in `DESIGN.md` §5.

```console
$ cabal run platform-forks -- ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
$ cabal run platform-forks -- ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar --all-versions
```

## Building

Needs a sibling checkout of the cabal repository for `Cabal-syntax`:

```
<parent>/latti           (this repository)
<parent>/cabal-fields    (a checkout of haskell/cabal)
```

Then `cabal build cabal-parsing-description`, from anywhere in the project.
