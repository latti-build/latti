# latti-parsing

A reimplementation of [`Cabal-fields`][cabal-fields] — the lexer and parser for
the `.cabal` / `cabal.project` file format, up to fields and sections — on top of
[`flatparse`][flatparse]-style parser combinators instead of Alex and Parsec.

The combinators are *vendored*, not depended on: `Cabal-fields` is a candidate
GHC boot package, and boot packages may only depend on boot packages. See
[Vendored, not depended on](#vendored-not-depended-on).

The grammar is unchanged. `GRAMMAR.md` (copied from `Cabal-fields`) is the
specification both implementations follow.

```haskell
readFields  :: ByteString -> Either ParseError [Field Position]
readFields' :: ByteString -> Either ParseError ([Field Position], [LexWarning])
```

## What changed

`Cabal-fields` parses in two passes: an Alex lexer produces located tokens, and a
Parsec parser consumes them through a lazy, co-inductive stream — a design forced
by the fact that the *parser* has to drive the *lexer's* mode when it reaches a
field value.

Here there is one pass. `Latti.Fields.Lexer` is a set of `flatparse`
parsers over the raw bytes, and `Latti.Fields.Parser` calls them directly,
so no token stream is ever materialised. Three things follow:

* **The lexer mode is `flatparse`'s `Int` state.** The parser switches it exactly
  where the original called `setStartCode`. Because that state is threaded
  functionally, it is restored on backtracking for free — which is the property
  the original got by hiding its lexer state inside Parsec's input stream.

* **Positions are computed once, at the end.** Tokens carry raw byte offsets, and
  `Latti.Fields.LineMap` resolves them to `Position`s in one pass. Nothing
  about positions has to be threaded through, or backtracked with, the parser.

* **Commitment is explicit.** `flatparse`'s `<|>` always backtracks, where Parsec
  refuses to backtrack an alternative that consumed input. Every point where the
  original relied on that is marked with an explicit `expect` (a `flatparse`
  `cut`). Without them this parser would be *more permissive* than
  `Cabal-fields`: an unterminated `{` in a field value, for instance, would
  quietly re-parse as literal field text.

Warnings needed a little more care. They cannot live in the `Int` state, so the
list itself sits in an `STRef`, which backtracking cannot roll back — but the
*count* of live warnings is packed into the `Int` state alongside the mode, so a
warning recorded by a branch that later fails is still retracted. This matters
more than it sounds: `Cabal-fields` never reports a warning from a token it
lexed but did not consume (the end-of-file lookahead, most often), and
accumulating them unconditionally reports strictly more than the original does.

## API differences

| | `Cabal-fields` | here |
|---|---|---|
| module names | `Distribution.Fields.*` | `Latti.Fields.*` |
| `ParseError` | Parsec's `Text.Parsec.Error.ParseError` | a local record: position, what was expected, what was found |
| `.LexerMonad` | the `Lex` state monad, the warning types, and `toPWarnings` | gone; `.Parser` exports the warning types (`LexWarning`, `LexWarningType`) |
| `.Warning`, `.Source` | `PWarning`, its 27-way classification, and warning provenance | gone — see below |
| `.Lexer` | exposed; Alex-generated, `lexToken :: Lex LToken` | not exposed — see below |
| `.Exact.*` | — | new: a lossless syntax tree, exact printing and editing; see [Exact printing](#exact-printing) |

Code moving over from `Cabal-fields` renames its imports from
`Distribution.Fields.*` to `Latti.Fields.*`. Beyond that, code that only
rendered a `ParseError` with `show` needs no change; code that took it apart
with `Text.Parsec.Error` does. `Latti.Fields.Field`, `.Position`, `.Pretty`,
the warning types, and the `readFields` / `readFields'` entry points are
unchanged; the warning types are imported from `Latti.Fields.Parser`, next to
the `readFields'` that returns them, because once the `Lex` monad and
`toPWarnings` are gone they are all `.LexerMonad` would hold.

`Distribution.Fields.Warning` and `Distribution.Fields.Source` go away, and so
does `toPWarnings`. They are the package-description layer's warning
machinery: `PWarnType` classifies 27 kinds of warning, of which the field
layer can produce four, and `PSource` records which file a warning came from.
The field layer reports what it saw as `LexWarning`s; classifying and wording
them is done by the layer that defines `PWarning`. In this repository that is
`cabal-parsing-description`, whose `toCabalWarnings` builds `Cabal-syntax`'s
`PWarning`s with the same coalescing and wording `toPWarnings` used.

`Distribution.Fields.Lexer` goes away too. `Cabal-fields` exposes it, but nothing outside that package imports it — within the cabal
tree, only `Cabal-fields`' own `Distribution.Fields.Parser` does. Exposing it
here would mean exposing a good deal more than the reference does, because
there is no separate lexer pass to hide behind: `lexToken :: P s e LToken`
cannot be named without also exposing the parser monad, its reader
environment, the event log the warnings accumulate in, and the mode type. The
exposed modules are therefore the counterparts of the four `Cabal-fields`
modules that describe the fields format — enough to parse a cabal file and
read the result, and nothing else.

Dependency-wise: `alex` and `parsec` are gone and nothing external replaces
them, and `filepath` went with `.Warning`; the rest of the dependency set is
unchanged.

## Vendored, not depended on

`Cabal-fields` is a candidate GHC boot package, and a boot package may only
depend on other boot packages — so it cannot depend on `flatparse`, however
small `flatparse` is.

`Latti.Fields.FlatParse` is therefore an internal module carrying just
the slice of `flatparse` that the lexer and the parser use: the
`FlatParse.Stateful` parser specialised to `ST`, and the two dozen combinators
imported from it. It is a narrowed transcription of `flatparse-0.5.4.4` (© 2021
András Kovács, MIT — see `LICENSE.flatparse`), and the semantics of every
export are meant to be exactly those of the like-named `flatparse` export, down
to the details the two callers rely on:

* `<|>` backtracks the position *and* the `Int` state on failure, never on error;
* `lookahead` rewinds the position but *keeps* the `Int` state;
* `Pos` counts backwards from the end of the input, and its `Ord` is reversed.

Two things in the original are deliberately not reproduced. There is no
`ParserT` abstracted over the state token — only the `ST` instantiation is
needed, so the parser is defined directly over `State#` — and nothing
`unsafeCoerce#`s a failed result to re-tag it; the failure and error cases are
rebuilt explicitly, which costs nothing after inlining.

It is under 500 lines including the Haddocks, and it is not exposed: the module
is `other-modules`, so it is an implementation detail rather than a second
public parser-combinator API inside Cabal. Swapping it back for the real
`flatparse` is a one-line change in each of the two importing modules.

The whole parsing layer therefore needs only `base` and `bytestring`. Building
the identical source against real `flatparse` instead — the one-line swap in
each module, plus the dependency — parses the benchmark corpus in the same
time, to within the measurement noise on this machine, and allocates 0.3%
*more* (102.98 MB against 102.69 MB over 100 runs of the 200-file corpus).
Allocation is deterministic, so that figure is exact; the vendored module is
not paying for itself in speed, but it is not costing anything either.

## Is it the same parser?

`differential/` runs both implementations side by side and compares the parsed
fields and the warning lists exactly (via `Show`, which is derived and identical
on both sides). It needs a checkout of the cabal repository next to this one:

```
<parent>/latti           (this repository)
<parent>/cabal-fields    (a checkout of haskell/cabal)
```

```console
$ cd differential

# Every version of every package ever published to Hackage.
$ cabal run differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
checked 199633 entries, 0 disagreements

# Every .cabal/.project in the cabal repository, including its ParserTests
# directories of deliberately broken and warning-provoking files.
$ cabal run differential -- ../../cabal-fields
checking 1327 files

same: 1327

# Random bytes over an alphabet chosen to hit the lexical corners.
$ cabal run differential -- --fuzz 200000
fuzzed 200000 inputs, 0 disagreements

# Random line-structured inputs, to reach the grammar and not just the lexer.
$ cabal run differential -- --fuzz-lines 500000
  accepted: 50566
  accepted+warnings: 36108
  rejected: 413326
fuzzed 500000 inputs, 0 disagreements
```

The `--tar` corpus is the strongest of these: 199,633 real `.cabal` files,
spanning every quirk two decades of Hackage has accumulated. The byte fuzzer
covers what real files do not — braces, quoted strings and their escapes, both
halves of a UTF-8 non-breaking space, tabs, all three line terminators, and a
control byte no rule accepts — and about 80% of its inputs are rejected by both
implementations, so it exercises the error paths too.

`test/Spec.hs` is a golden suite that runs without the reference installed; its
expectations were generated from `Cabal-fields` by `differential/gen/Gen.hs`.
Two thirds of it is a hand-written list of awkward inputs; the rest is one case
per byte value, each putting that byte between two name characters at the start
of a line in section context.

Those 256 cases exist because none of the corpora above caught a real bug:
`\+` was missing from the transcription of Alex's `$symbol'` class, so `foo+`
lexed as one name here and as `foo` followed by the operator `+` in the
reference — different parses for `a+b`, and this parser *accepting* files like
`x+y: 1` that `Cabal-fields` rejects. No `.cabal` file on Hackage puts a `+` in
a field or section name, and the fuzzer's alphabet did not include one, so
199,633 files and 700k fuzzed inputs all agreed. A character class is a set,
and the only honest way to test a set is to enumerate it.

## Is it faster?

On the 200 largest `.cabal` files in the cabal repository (375 KB), building the
full `[Field Position]`:

```
Cabal-fields (alex + parsec)   7.4 ms
latti-parsing (vendored fp)    3.9 ms
```

About 1.9× faster, and roughly 40% less allocation. Reproduce with
`cd differential && cabal run bench -- ../../cabal-fields`.

## Exact printing

`Latti.Fields.Exact.*` reads a file into a syntax tree that keeps every byte:
each token owns the whitespace and comments around it, by fixed ownership
rules. Rendering an unedited tree gives back the input, byte for byte. Edits
(add or delete a field or section, rewrite or insert value lines, change a
section's arguments) touch only the lines they are about, and new syntax
copies its indentation, alignment, spacing and line endings from the items
around it. Every edited file is parsed again and checked before it is
returned. `EXACT.md` is the design, and says where the implementation
departed from the first draft.

```haskell
editDocument
  (\doc -> L.sectionsNamed "library" []
             (insertItem (inferStyle doc) AfterFields (NewField "build-depends" ["base"])) doc)
  bytes
```

`parseDocument` is not a second parser. The grammar builds one internal tree,
and `readFields` and `parseDocument` are two projections of it, so they
accept and reject exactly the same files, with the same errors.

**Does it round-trip?** The laws of `EXACT.md` §12 are part of every check
`differential/` makes. On all 201,025 `.cabal` files in today's Hackage index,
the cabal repository's 1,327 files, and 700k fuzzed inputs, rendering the
parsed document gives back the input exactly, `parseDocument` agrees with
`readFields`, and the ownership rules are a fixed point. `differential
--edits` then edits every container of every file: it inserts a field and a
section, inserts and deletes a value line in every field, and deletes every
item in turn, and requires each result to parse back to what was built, each
insertion to be undone exactly by the matching deletion, and each new item to
be indented and aligned like its siblings.

```console
$ cd differential
$ cabal run differential -- --edits --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
checked 16881191 edits on 201025 files (54997 not expressible in the layout), 0 files breaking a law
```

The 54,997 edits "not expressible in the layout" are the ones the API refuses
with `NoLayout`: a second line in an inline value, an item in a braced block
written on one line. That run found four real bugs and one wrong law before it
came back clean; `EXACT.md`'s last section lists them. It takes about three
hours, because every check re-renders and re-parses the whole file several
times.

**Is it fast enough?** On the benchmark corpus below, `parseDocument` costs
about 2.9 times `readFields`, and rendering the result back adds a little
more:

```
readFields                  3.1 ms
parseDocument               9.1 ms
parseDocument + render     10.2 ms
```

Recording the extra positions `parseDocument` needs costs `readFields` 0.6%
more allocation and no measurable time (3.10 ms against 3.17 ms before the
change, back to back, within the run-to-run noise).

## Above the field layer

The sibling package `cabal-parsing-description` builds a full
`GenericPackageDescription` parser on top of this one, using `Cabal-syntax`'s
`FieldGrammar` unchanged and reimplementing everything between the fields and
the finished description. It parses all 199,633 Hackage
`.cabal` files to a description identical to `Cabal-syntax`'s own parser, with
identical warnings and errors. See [its README](../cabal-parsing-description/README.md).

[cabal-fields]: https://github.com/haskell/cabal/tree/master/Cabal-fields
[flatparse]: https://hackage.haskell.org/package/flatparse
