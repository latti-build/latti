# latti-parsing

A reimplementation of the field layer of [`Cabal-syntax`][cabal-syntax] — the
lexer and parser for the `.cabal` / `cabal.project` file format, up to fields and
sections — on top of [`flatparse`][flatparse]-style parser combinators instead of
Alex and Parsec.

The combinators are *vendored*, not depended on: the field layer is part of
`Cabal-syntax`, a GHC boot package, and boot packages may only depend on boot
packages. See [Vendored, not depended on](#vendored-not-depended-on).

The grammar is unchanged. `GRAMMAR.md` is the specification both
implementations follow.

```haskell
readFields  :: Text -> Either ParseError [Field Position]
readFields' :: Text -> Either ParseError ([Field Position], [LexWarning])
```

The input is `Text`, where `Cabal-syntax` takes a `ByteString`. A `Text` is
UTF-8 by construction, so the parser cannot be handed bytes that are not, and
nothing in it has a rule for them. Whoever reads the file decodes it:
`Latti.Fields.Decode.decode` refuses bytes that are not UTF-8 and says where
they start. Read the file as bytes and decode them; `Data.Text.IO` decodes in
the locale's encoding and translates line endings.

## What changed

`Cabal-syntax` parses in two passes: an Alex lexer produces located tokens, and a
Parsec parser consumes them through a lazy, co-inductive stream — a design forced
by the fact that the *parser* has to drive the *lexer's* mode when it reaches a
field value.

Here there is one pass. `Latti.Fields.Lexer` is a set of `flatparse`
parsers over the bytes of the text, and the grammar (`Latti.Fields.Grammar`, behind
`Latti.Fields.Parser`) calls them directly, so no token stream is ever
materialised. Three things follow:

* **The lexer mode is `flatparse`'s `Int` state.** The parser switches it exactly
  where the original called `setStartCode`. Because that state is threaded
  functionally, it is restored on backtracking for free — which is the property
  the original got by hiding its lexer state inside Parsec's input stream.

* **Positions are computed once, at the end.** The parser builds a tree that
  holds every byte of the file, whitespace and comments included (see [Exact
  printing](#exact-printing)), and `readFields` walks it once to give each
  name, argument and line its `Position`. Nothing about positions has to be
  threaded through, or backtracked with, the parser.

* **Commitment is explicit.** `flatparse`'s `<|>` always backtracks, where Parsec
  refuses to backtrack an alternative that consumed input. Every point where the
  original relied on that is marked with an explicit `expect` (a `flatparse`
  `cut`). Without them this parser would be *more permissive* than
  `Cabal-syntax`: an unterminated `{` in a field value, for instance, would
  quietly re-parse as literal field text.

Warnings come from the same walk. The lexer records nothing on the side, so
the parser is pure; the tabs, non-breaking spaces, blank lines and braces
that `Cabal-syntax` warns about are all in the tree, and the walk replays the
lexer's start-of-line rules over the trivia to find them. One subtlety is
reproduced on purpose: `Cabal-syntax` never reports a warning from a token it
lexed but did not consume (the end-of-file lookahead, most often), so nothing
after the last syntax token of a file is warned about here either.

## API differences

| | `Cabal-syntax` | here |
|---|---|---|
| module names | `Distribution.Fields.*`, and `Distribution.Parsec.Position` | `Latti.Fields.*` |
| `ParseError` | Parsec's `Text.Parsec.Error.ParseError` | a local record: position, what was expected, what was found |
| `.LexerMonad` | the `Lex` state monad, the warning types, and `toPWarnings` | gone; `.Parser` exports the warning types (`LexWarning`, `LexWarningType`) |
| `Distribution.Parsec.Warning`, `.Source` | `PWarning`, its 27-way classification, and warning provenance | gone — see below |
| `.ConfVar`, `.ParseResult` | the condition parser and the package-description parser's monad | not here: they belong to the package-description layer |
| `.Lexer` | exposed; Alex-generated, `lexToken :: Lex LToken` | not exposed — see below |
| `.Syntax`, `.Edit`, `.Optics`, `.Style`; `parseDocument` in `.Parser` | — | new: the lossless syntax tree the parser builds, exact printing and editing; see [Exact printing](#exact-printing) |
| `.Cursor` | — | new: a zipper over that tree, with XPath-style paths; see [Cursors and paths](#cursors-and-paths) |

Code moving over from `Cabal-syntax`'s field layer renames its imports from
`Distribution.Fields.*` and `Distribution.Parsec.Position` to `Latti.Fields.*`. Beyond that, code that only
rendered a `ParseError` with `show` needs no change; code that took it apart
with `Text.Parsec.Error` does. `Latti.Fields.Field`, `.Position`, `.Pretty`
and the warning types are unchanged, and so are the `readFields` /
`readFields'` entry points apart from the `ParseError` they return; the warning types are imported from `Latti.Fields.Parser`, next to
the `readFields'` that returns them, because once the `Lex` monad and
`toPWarnings` are gone they are all `.LexerMonad` would hold.

`Distribution.Parsec.Warning` and `Distribution.Parsec.Source` have no
counterpart here, and neither does `toPWarnings`. They are the package-description layer's warning
machinery: `PWarnType` classifies 27 kinds of warning, of which the field
layer can produce four, and `PSource` records which file a warning came from.
The field layer reports what it saw as `LexWarning`s; classifying and wording
them is done by the layer that defines `PWarning`. In this repository that is
`cabal-parsing-description`, whose `toCabalWarnings` builds `Cabal-syntax`'s
`PWarning`s with the same coalescing and wording `toPWarnings` used.

`Distribution.Fields.Lexer` goes away too. `Cabal-syntax` exposes it, but
nothing outside that package imports it — within the cabal tree, only
`Cabal-syntax`'s own `Distribution.Fields.Parser` does. Exposing it
here would mean exposing a good deal more than the reference does, because
there is no separate lexer pass to hide behind: `lexToken :: P s e Lexeme`
cannot be named without also exposing the vendored parser monad, the
`Lexeme` type and the mode type. Of the exposed modules, `.Field`, `.Parser`,
`.Position` and `.Pretty` are therefore the counterparts of the four
`Cabal-syntax` modules that describe the fields format; the others are the
syntax-tree modules in the table above.

Dependency-wise: `alex` and `parsec` are gone and nothing external replaces
them. `directory`, `filepath`, `mtl`, `time` and `transformers`, which the
rest of `Cabal-syntax` needs, are not needed here either.

## Vendored, not depended on

The field layer is part of `Cabal-syntax`, a GHC boot package, and a boot
package may only depend on other boot packages — so a replacement for it
cannot depend on `flatparse`, however small `flatparse` is.

`Latti.Fields.FlatParse` is therefore an internal module carrying just
the slice of `flatparse` that the lexer and the parser use: the
`FlatParse.Stateful` parser specialised to `ST`, and the two dozen combinators
imported from it. It is a narrowed transcription of `flatparse-0.5.4.4` (© 2021
András Kovács, MIT — see `LICENSE.flatparse`), and the semantics of every
export are meant to be exactly those of the like-named `flatparse` export, with
one difference underneath: it reads a `Text`, walking an index into the text's
array, where `flatparse` reads a `ByteString`, walking an address into a pinned
buffer, and a slice of the input is a `Text` sharing that array. The details
the two callers rely on are the same:

* `<|>` backtracks the position *and* the `Int` state on failure, never on error;
* `lookahead` rewinds the position but *keeps* the `Int` state;
* `Pos` counts backwards from the end of the input, and its `Ord` is reversed.

Two things in the original are deliberately not reproduced. There is no
`ParserT` abstracted over the state token — only the `ST` instantiation is
needed, so the parser is defined directly over `State#` — and nothing
`unsafeCoerce#`s a failed result to re-tag it; the failure and error cases are
constructed explicitly, which costs nothing after inlining.

It is under 500 lines including the Haddocks, and it is not exposed: the module
is `other-modules`, so it is an implementation detail rather than a second
public parser-combinator API inside Cabal. The real `flatparse` cannot be
swapped back in: it parses a `ByteString`.

The parser therefore needs only GHC boot packages: `base`, `text`,
`bytestring`, `array` for the line index behind error positions, and `binary`
and `deepseq` for the instances `Position` carries over from `Cabal-syntax`.

## Is it the same parser?

It differs from `Cabal-syntax`'s in two ways, both on purpose (`DESIGN.md`
§14), and in nothing else:

* **It reads text.** Bytes that are not UTF-8 cannot be given to it.
  `Cabal-syntax`'s field parser takes them and passes them through.
* **A name is lower-cased in the letters `A` to `Z` only.** `Cabal-syntax`
  lower-cases each byte read as Latin-1, which breaks a character outside
  ASCII apart. The two agree on every ASCII name, and no field or section
  name on Hackage has anything else (7,735,857 names, index of 2026-11-09).

`differential/` runs both implementations side by side and compares the parsed
fields and the warning lists exactly (via `Show`, which is derived and identical
on both sides). The reference gets the UTF-8 bytes of the text this parser
gets. An input that is not UTF-8 is repaired first, each byte that starts no
well-formed sequence becoming U+FFFD, and both get the repaired input. This
parser's names are compared through the reference's lower-casing, and are
checked to have no upper-case ASCII letter left. The reference is `Cabal-syntax` from Hackage, at whichever
version the `differential` project resolves: its `cabal.project` does not pin
one. The second corpus is a checkout of the cabal repository next to this one:

```
<parent>/latti   (this repository)
<parent>/cabal   (a checkout of haskell/cabal)
```

```console
$ cd differential

# Every version of every package ever published to Hackage (index of 2026-11-09).
$ cabal run differential -- --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
checked 202247 entries, 0 disagreements
  not UTF-8, compared after repair: nat/0.1/nat.cabal

# Every .cabal/.project in the cabal repository, including its ParserTests
# directories of deliberately broken and warning-provoking files.
$ cabal run differential -- ../../cabal
checking 11212 files

not UTF-8, compared after repair: 8
same: 11212

# Random bytes over an alphabet chosen to hit the lexical corners.
$ cabal run differential -- --fuzz 200000
fuzzed 200000 inputs, 0 disagreements

# Random line-structured inputs, to reach the grammar and not just the lexer.
$ cabal run differential -- --fuzz-lines 500000
  accepted: 50060
  accepted+warnings: 23546
  accepted+warnings, not UTF-8 and repaired: 12562
  accepted, not UTF-8 and repaired: 506
  rejected: 280179
  rejected, not UTF-8 and repaired: 133147
fuzzed 500000 inputs, 0 disagreements
```

The `--tar` corpus is the strongest of these: 202,247 real `.cabal` files
(index of 2026-11-09),
spanning every quirk two decades of Hackage has accumulated. The byte fuzzer
covers what real files do not — braces, quoted strings and their escapes, both
halves of a UTF-8 non-breaking space, tabs, all three line terminators, and a
control byte no rule accepts — and about 80% of its inputs are rejected by both
implementations, so it exercises the error paths too. It makes bytes, not
text: nine in ten of its random-byte inputs are not UTF-8, and are compared
after repair.

`test/Cases.hs` is a golden suite, run by `test/Spec.hs` without the reference
installed; `differential/gen/Gen.hs` generates it from `Cabal-syntax`. 37 of
its 293 cases are a hand-written list of awkward inputs; the other 256 are one
per byte value, each putting that byte between two name characters at the
start of a line in section context. 131 of the 293 are not UTF-8, a lone byte
above 0x7F among name characters, and cannot be given to a parser of text:
the suite runs the other 162 and says how many it left out. The characters
outside ASCII are therefore not enumerated yet (`PLAN.md`).

Those 256 cases exist because a byte missing from a character class changes
the parse only where that byte sits in a name. Without `\+` in Alex's
`$symbol'` class, `foo+` lexes as one name instead of `foo` followed by the
operator `+`, so `a+b` parses differently and `x+y: 1`, which `Cabal-syntax`
rejects, is accepted. No `.cabal` file on Hackage puts a `+` in a field or
section name, and a fuzzer reaches such a byte only if its alphabet happens
to hold it. A character class is a set, and the only honest way to test a set
is to enumerate it.

## Is it faster?

On the 200 largest `.cabal` files under a checkout of the cabal repository
(1.98 MB), building the full `[Field Position]`:

```
Cabal-syntax (alex + parsec)        26.3 ms
latti-parsing (flatparse)           17.4 ms
decoding the bytes to text first     0.13 ms
```

A third faster. Most of the time is the tree: `readFields` parses the whole
file into the lossless tree below, which holds every token where the fields
alone are a third of them, and then projects the fields out of it. The parse
is 16.8 ms of the 17.4 and the projection the rest.

Reading text costs little against reading bytes. The same parser over a
`ByteString` executes 1.8% fewer instructions on this corpus (214.0 against
218.0 million a pass), and the time spent in the garbage collector is the
same, with the text's array pinned or not. Decoding is under 1% of the parse.

The times are from one core the benchmark was pinned to, on a machine with a
load average of 3: four runs of the three `latti-parsing` benchmarks agree to
within 1%, and one run of `Cabal-syntax` and of decoding. Reproduce with
`cd differential && cabal run bench -- ../../cabal`.

## Exact printing

`parseDocument` reads a file into a syntax tree that keeps every byte: the
whitespace, newlines, comments and byte-order mark are tokens in the tree,
children of the node that spans them, placed by two rules (`EXACT.md` §4).
Rendering an unedited tree gives back the input, byte for byte. Edits
(`Latti.Fields.Edit`: add or delete a field or section, rewrite or insert
value lines, change a section's arguments) touch only the lines they are
about, and new syntax copies its indentation, alignment, spacing and line
endings from the items around it (`Latti.Fields.Style`). Every edited file
is parsed again and checked before it is returned. `EXACT.md` is the design.

```haskell
editDocument
  (\doc -> L.sectionsNamed "library" []
             (insertItem (inferStyle doc) AfterFields (NewField "build-depends" ["base"])) doc)
  bytes
```

`readFields` is not a second parser: it is a projection of the tree
`parseDocument` builds, so the two accept and reject exactly the same files,
with the same errors.

### Cursors and paths

The traversals edit every match at once. `Latti.Fields.Cursor` is for what
falls between them and the container edits: one of several items with the
same name, an edit relative to a position, keeping hold of what an edit
produced, and the byte offset of an item, which the tree does not store. A
`Cursor` is a zipper with one item in focus; a `Path` is a sequence of
XPath-style steps (axis, test, predicates) that selects cursors in document
order, or, when it uses only the child axis, doubles as a traversal.
Positions are zero-based. Cursor edits delegate to the container edits, so
the whitespace rules have one implementation (`EXACT.md` §15).

```haskell
-- the second build-depends in library, then a field after it, in focus
case select (Path [Step Child (Named "library") [], Step Child (Named "build-depends") [At 1]]) doc of
  c : _ -> fromCursor <$> insertAfter (inferStyle doc) (NewField "ghc-options" ["-Wall"]) c
  [] -> Right doc
```

**Does it round-trip?** The laws of `EXACT.md` §12 are part of every check
`differential/` makes. On all 201,135 `.cabal` files in the Hackage index of 2026-10-12,
the cabal repository's 1,363 files, and 700k fuzzed inputs, rendering the
parsed document gives back the input exactly, the fields and warnings are
those of `Cabal-syntax`, and the placement rules are a fixed point. The same
runs check the cursor laws of §15 on every item: zipping a cursor up after
any move gives the document back, a child-axis path agrees with its
traversal, and every item's offset finds it again.
`differential --edits` then edits every container of every file: it inserts
a field and a section, inserts and deletes a value line in every field, and
deletes every item in turn, and requires each result to parse back to what
was built, each insertion to be undone exactly by the matching deletion, and
each new item to be indented and aligned like its siblings; for every item
it also checks that the cursor edits are the container edits at that index.

```console
$ cd differential
$ cabal run differential -- --edits ../../cabal
checked 32224 edits on 1363 files (3 not expressible in the layout), 0 files breaking a law
$ cabal run differential -- --edits --tar ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar
checked 16894013 edits on 201135 files (54997 not expressible in the layout), 0 files breaking a law
```

The edits "not expressible in the layout" are the ones the API refuses
with `NoLayout`: a second line in an inline value, an item in a braced block
written on one line. The run over the index is the one that reaches the hard
layouts: an `else { … }` sharing a line with the `if … { … }` before it, an
`else` indented deeper than the `if` before it (lvish 1.1.1.1), spaces after
a closing brace (happstack-data 6.0.0), and dozens of old files with
whitespace after the colon of an empty field, which is why law 5 has an
exception. `EXACT.md` §8 and §12 state the rule for each. The run
over the whole index takes about an hour and three quarters, because every
check re-renders and re-parses the whole file several times. The run above,
with the cursor laws included, is on the index of 2026-10-12.

**Is it fast enough?** On the benchmark corpus above, `parseDocument` is the
parse, `readFields` adds the projection, and rendering the tree back costs
about as much again:

```
parseDocument               16.8 ms
readFields                  17.4 ms
parseDocument + render      21.0 ms
```

## Above the field layer

The sibling package `cabal-parsing-description` builds a full
`GenericPackageDescription` parser on top of this one, using `Cabal-syntax`'s
`FieldGrammar` unchanged and reimplementing everything between the fields and
the finished description. It parses every `.cabal` file of the Hackage index
it was measured on (199,633 files) to a description identical to `Cabal-syntax`'s own parser, with
identical warnings and errors. See [its README](../cabal-parsing-description/README.md).

[cabal-syntax]: https://hackage.haskell.org/package/Cabal-syntax
[flatparse]: https://hackage.haskell.org/package/flatparse
