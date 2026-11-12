# cabal-parsing-description

Everything between `[Field Position]` and a `GenericPackageDescription`, on top
of this repository's field parser, `latti-parsing`.

The field grammars come from `Cabal-syntax` — `packageDescriptionFieldGrammar`,
`libraryFieldGrammar`, and the rest, driven by `parseFieldGrammar`. What is
reimplemented is the plumbing around them, which in `Cabal-syntax` lives in
`Distribution.PackageDescription.Parsec`, and the value parsers of the fields
that hold most of a file's bytes: `build-depends`, the module lists, the
extension lists and the option lists.

```haskell
parseGenericPackageDescription      :: ByteString -> ParseResult src GenericPackageDescription
parseGenericPackageDescriptionMaybe :: ByteString -> Maybe GenericPackageDescription
parseHookedBuildInfo                :: ByteString -> ParseResult src HookedBuildInfo
```

## The pipeline

`Cabal-syntax` interleaves these; here each is a named step with its own module.

| step | where |
|---|---|
| quirk patching, UTF-8 repair, `cabal-version` scan, decoding to text | `Flat` |
| text → fields | `latti-parsing` |
| retype for `Cabal-syntax`, every text as its UTF-8 bytes | `Flat.Convert` |
| pre-1.2 flat files → sections | `Flat.OldSyntax` |
| header fields → `PackageDescription` | `Cabal-syntax`'s grammar |
| sections → `[Stanza]` | `Flat.Sections` |
| values of `build-depends`, module, extension and option lists | `Flat.Values` |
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
`executable`, `test-suite` and `benchmark` all parse a name (the main library
has none) and then a conditional tree; `foreign-library`, `test-suite` and
`benchmark` then check that a required field is set on every branch. The original writes that out five times, with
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

**The largest fields have value parsers of their own.** `Cabal-syntax` parses a
field's value with Parsec, one `Char` at a time, through parsers that are
polymorphic in the parsing monad, and that is where the time of parsing a
`.cabal` file goes: about 200 to 500 ns per byte of value, whatever the field.
Most of those bytes are in a few fields, so `Flat.Values` parses these
directly from the `ByteString`, into the same `Cabal-syntax` types:
`build-depends`; `exposed-modules` and `other-modules`; `default-extensions`
and `other-extensions`; `ghc-options`, `ghc-prof-options`,
`ghc-shared-options`, `cpp-options`, `cc-options` and `ld-options`.

Each parser recognises a subset of what `Cabal-syntax` accepts: the syntax
that means the same at the file's `cabal-version` and raises no warning. For
anything else (text outside ASCII, quoted names, `-any`, version sets, version
tags, `pkg:{a,b}`, a lone `--` among options, a construct newer than the
file's `cabal-version`) it
declines, and the field stays in the stanza for `Cabal-syntax`'s grammar, which
then produces the value, the warning or the error, in its usual place among
the others. On the latest revision of every sixth package of the index, the
parsers take 98% of the `build-depends` values and 99% of the module lists.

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
checked 202247 entries

  same: 202247

$ cabal run gpd-differential -- ../../cabal
checking 7080 files

  same: 7073
  same verdict, different error message: 7
```

Every version of every package ever published to Hackage parses to an identical
description, with identical warnings and identical errors.

The file that differs is `ParserTests/warnings/gluedop.cabal`, which the
checkout holds seven copies of, and both implementations reject it. Only the wording and position of the complaint
differ, because the condition parser is a reimplementation rather than a
transcription of Parsec's error machinery: `Cabal-syntax` reports at the last
token it consumed, this one reports at the token it choked on.

The same applies to a *field-layer* syntax error, which reaches the caller as
`show` of a `ParseError` — and `latti-parsing`'s `ParseError` is not Parsec's.
Hackage has no such files (it validates on upload), so none of the 202,247
exercise this path.

## Is it faster?

Yes, by as much as the fields with parsers of their own weigh in the file.

```console
$ cd cabal-parsing-description
$ taskset -c 2 cabal run --enable-benchmarks gpd-bench -- ../../cabal
```

On the 200 largest cabal files in the cabal repository (1.8 MB), end to end
and pinned to one core, `Cabal-syntax` takes 317 ms and this package 216 ms.
On the latest revision of every sixth package of the Hackage index (3,278
files, 9.0 MB), which is closer to what a build tool reads, it is 1.62 s
against 0.87 s.

On their own values the parsers of `Flat.Values` are 20 to 40 times faster
than the Parsec ones: 9 ms against 335 ms for the `build-depends` of that
index sample, and 9 ms against 180 ms for its module lists.

What remains of this package's time is spread thin. The field layer is
about 15% of it; how its speed compares with `Cabal-syntax`'s is measured in
`latti-parsing`'s README. The rest is `Cabal-syntax`'s: the header grammar,
most of it free text; each stanza's grammar walking its eighty fields
whether the stanza has them or not; and Parsec over the many small values
left, among them `source-repository` and `tested-with`.

## platform-forks

Not part of the parser: a measurement that needs `GenericPackageDescription`
and so lives in the one package that parses with `Cabal-syntax`. It
evaluates each library's conditionals on the tier-1 platforms and on several
GHC versions, and reports how often a universal lock would have to fork. The
figures and the decision they support are in `DESIGN.md` §5.

```console
$ cabal run platform-forks -- ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
$ cabal run platform-forks -- ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar --all-versions
```

## Building

`Cabal-syntax` 3.18 comes from Hackage, so `cabal build
cabal-parsing-description`, from anywhere in the project, needs nothing else.
