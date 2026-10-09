# Exact printing and editing

Status: **implemented** (2026-10-09). Proposed and implemented the same day.
Decided the same day: the default indentation step is four spaces (§9), names
carry no meaning at this layer (below), and lexer warnings play no part in
this API. Editing the entries of a list value was first placed in this package
and moved out the same day, because it needs value syntax that the fields
format does not define (see Non-goals). Where the implementation settled a
detail differently from the first draft, this document now says what was
built; [Changes made while implementing](#changes-made-while-implementing)
lists each one and why.

This document designs an API for editing `.cabal` and `cabal.project` files
without changing any byte the edit did not ask to change. It sits on top of the
field layer that `GRAMMAR.md` specifies, and it uses the same parser.

**Scope: the fields format only.** At this layer a file is a sequence of
fields and sections, and a field is a name and a list of lines. Field and
section names repeat freely, and the format gives no meaning to a name, to a
repetition, or to the lines of a value. Nothing here assumes a name occurs
once, and nothing here knows what a package description is.

Exact printing of a `GenericPackageDescription` is a separate, later step,
built on top of this one. `latti add` and `latti remove` (`DESIGN.md` §13)
belong to that step, not to this document.

## Contents

1. [Goals and non-goals](#goals-and-non-goals)
2. [Prior art](#prior-art)
3. [The model: tokens own trivia](#the-model-tokens-own-trivia)
4. [Ownership rules](#ownership-rules)
5. [Types](#types)
6. [Parsing and rendering](#parsing-and-rendering)
7. [Navigation](#navigation)
8. [Editing](#editing)
9. [Style inference](#style-inference)
10. [Checked edits](#checked-edits)
11. [Worked examples](#worked-examples)
12. [Laws and tests](#laws-and-tests)
13. [Implementation in the parser](#implementation-in-the-parser)
14. [Modules](#modules)
15. [Changes made while implementing](#changes-made-while-implementing)

---

## Goals and non-goals

**Goals.**

- **Exact printing.** Parsing a file and rendering it without edits gives back
  the input byte for byte. That includes the BOM, CR and CRLF line endings,
  tabs, non-breaking spaces, comments, blank lines, trailing whitespace, the
  original case of field names, and quotes around section arguments.
- **Local edits.** An edit changes only the lines it is about. Everything
  else, comments included, is untouched.
- **Structural edits.** Fields and sections can be added and removed, not just
  rewritten in place. The same holds for lines within a field value.
- **Edits look like their neighbours.** New items copy their indentation,
  value alignment, line endings and blank-line spacing from the items around
  them. The caller never writes whitespace.
- **Safe failure.** An edit that cannot be expressed in the file's layout is
  reported as an error, never written. Every rendered result is parsed again
  and checked before it is returned (§10).
- **No new dependencies.** Like the rest of `latti-parsing`, only GHC boot
  packages. Optics are van Laarhoven style, so they need only `base`, and
  they work unchanged with `lens`, or with `optics` through `traversalVL`.

**Non-goals.**

- **Reformatting.** A `latti fmt` could be built on this tree, but nothing
  here normalises style.
- **Meaning.** Field names such as `build-depends` and section names such as
  `if` are just names here. A value is lines of bytes.
- **Value syntax.** Splitting a value into list entries, its separators
  (commas or whitespace, leading or trailing), what nests (brackets, quoted
  strings), and keeping a list sorted are all defined by the grammar of a
  particular field, not by the fields format. Editing list entries therefore
  belongs to the package-description step, which knows each field's grammar
  and can check an edited value against it. It builds on the line operations
  of §8 and on `valueLineAt` (§7).
- **Files that do not parse.** `parseDocument` rejects exactly the inputs
  `readFields` rejects, with the same error.
- **Warnings.** Nothing here returns or checks lexer warnings. `readFields'`
  remains the way to get them.
- **Positions.** The tree carries no `Position`s, which an edit would make
  stale. Render the result and run `readFields` on it when positions are
  needed.

## Prior art

| tool | approach | fit for `.cabal` |
|---|---|---|
| `cabal-add` (used by the HLS "add dependency" action) | splices bytes into the original file at positions from `readFields` | edits do not compose; style is inferred by ad hoc rules on positions |
| `cabal-fmt` | parses, reprints everything in one style, recovers comments by position | reformats the whole file |
| `toml_edit` (`cargo add`, `uv add`) | lossless tree; every item carries raw prefix/suffix trivia and its original spelling; new items copy style from their neighbours | **the model followed here** |
| Go `modfile`, `buildozer` | comments attached to a syntax tree; reprinted in the one canonical style | relies on a canonical format, which `.cabal` does not have |
| rust-analyzer (`rowan`), Roslyn | lossless concrete syntax tree; trivia attached to tokens; Roslyn splits it into leading and trailing at the end of the line | the ownership rule used here |

## The model: tokens own trivia

The lexer of `GRAMMAR.md` splits the input into two kinds of bytes:

- **Tokens:** names, section arguments, `:`, `{`, `}`, and field lines.
- **Trivia:** horizontal whitespace (space, tab, the UTF-8 non-breaking
  space), newlines, comments, and the BOM.

Indentation and end-of-file are tokens to the parser, but they consume no
bytes of their own beyond whitespace, so here they are trivia.

The trivia between two tokens is fully determined by their byte spans: it is
exactly the bytes from the end of one token to the start of the next.
`latti-parsing`'s parser already locates every token by a byte offset into a
single buffer. Recording each token's end offset as well is enough to recover
all of it, with no re-lexing (§13).

Every token stores its own text and the trivia it owns:

```haskell
data Token = Token
  { tokenLeading  :: !ByteString  -- whole trivia lines above, then the indentation
  , tokenText     :: !ByteString  -- the token's exact source bytes
  , tokenTrailing :: !ByteString  -- rest of its line, through the newline
  }
```

The tree's node types take the token type as a parameter, and the derived
`Foldable` visits tokens in source order. Every byte of the input belongs to
exactly one token, so:

```haskell
render = toStrict . toLazyByteString . foldMap renderToken
```

All three `ByteString`s are slices of the input, so parsing copies nothing.

## Ownership rules

Exact printing works with any split of the trivia between neighbouring
tokens. Editing does not: which token owns a comment decides whether deleting
an item deletes the comment. The split is therefore fixed once, by three
rules. The parser applies them, and `normalise` (§10) applies them again
after edits.

**Rule 1: split at the end of the line.** Take the gap between two
consecutive tokens `a` and `b`:

- If the gap contains a newline, `a`'s trailing trivia is the gap up to and
  including the first newline. `b`'s leading trivia is the rest.
- If it contains no newline, the whole gap is `a`'s trailing trivia.

So a trailing comment on a section header (`library -- main`) belongs to the
header, and alignment padding after a colon belongs to the colon.

A token's leading trivia is then zero or more whole lines (blank lines and
comment lines), followed by the token's indentation. A layout item owns a run
of whole lines: the comment lines directly above it, and its own lines.

**Rule 2: comments at the end of a block belong to the block.** Some comment
lines sit after the last line of a layout section or layout field value and
before the next token. Those indented further than the section's or field's
name belong to that section or field, not to the next token. They are stored
in the block's *end token*, a zero-width token (empty text, empty trailing
trivia) whose leading trivia holds them.

This keeps commented-out lines with the field or section they were commented
out of:

```
build-depends:
    base,
    text
    -- , containers        <- belongs to build-depends
exposed-modules: Foo
```

Indentation is measured as the lexer measures it: characters of leading
whitespace, counting a tab or a non-breaking space as one. In practice a
trivia comment line is indented with spaces and tabs only: the lexer
recognises a comment line only after spaces and tabs, so a line that starts
with a non-breaking space and then `--` is a field line inside a field value,
and a parse error elsewhere. When several layout blocks
end at the same point, the innermost one claims first, taking the longest run
of lines indented further than its own name. Blank lines are claimed only
when a claimed comment line follows them. Whatever is left goes to the next
token.

**Rule 3: what's left at the end of the file goes to the EOF token.** The
document ends with a zero-width EOF token. Its leading trivia is whatever
follows the last token's trailing trivia. It is the only token whose leading
trivia may end in a partial line: a comment, or whitespace, with no final
newline.

The BOM, when present, is a token of its own whose text is the three BOM
bytes.

## Types

```haskell
-- Latti.Fields.Exact.Syntax

data Token = Token
  { tokenLeading  :: !ByteString
  , tokenText     :: !ByteString
  , tokenTrailing :: !ByteString
  }
  deriving (Eq, Show)

-- | A whole file.
data Document ann = Document
  { documentBom   :: !(Maybe ann)
  , documentBlock :: !(Block ann)  -- ends in the EOF token
  }

-- | A list of items and the token that closes it: the zero-width end of a
-- layout body, the '}' of a braced one, or EOF at the top level.
data Block ann = Block
  { blockItems :: [Item ann]
  , blockEnd   :: ann
  }

data Item ann
  = ItemField   !(FieldItem ann)
  | ItemSection !(SectionItem ann)

data FieldItem ann = FieldItem
  { fieldItemName  :: ann
  , fieldItemColon :: ann
  , fieldItemValue :: Value ann
  }

data Value ann
  = LayoutValue (Lines ann)       -- the field starts its own line; any number of lines
  | BracedValue ann (Lines ann)   -- '{', lines ending in '}'
  | InlineValue (Maybe ann)       -- non-layout context: at most one line

-- | Field lines and the token that closes them: zero-width for a layout
-- value, '}' for a braced one.
data Lines ann = Lines
  { linesTokens :: [ann]
  , linesEnd    :: ann
  }

data SectionItem ann = SectionItem
  { sectionItemName :: ann
  , sectionItemArgs :: [Arg ann]
  , sectionItemBody :: Body ann
  }

data Body ann
  = LayoutBody (Block ann)        -- block ends in a zero-width token
  | BracedBody ann (Block ann)    -- '{', block ending in '}'

data Arg ann = Arg !ArgKind ann   -- ArgString keeps its quotes in the token text

data ArgKind = ArgName | ArgString | ArgOther
```

Every type with an `ann` parameter derives `Eq`, `Show`, `Functor`,
`Foldable` and `Traversable`. Every constructor lists its fields in source
order. That is a documented invariant, because `render` depends on it.

The names deliberately differ from `Latti.Fields.Field`'s `Field`, `Name` and
`FieldLine`, so both modules can be imported together.

Why each shape:

- **Colon, braces and quotes are tokens.** Deleting or replacing a neighbour
  can therefore never take them along. The experiment in
  `cabal-fields-experiments` showed that it does otherwise: deleting a field
  with an empty value moved its colon onto the previous field's value.
- **`Lines` and `Block` carry their closing token.** That gives Rule 2 a
  token to put trivia in, and gives a deletion a place to leave comments it
  must not delete.
- **`InlineValue` is its own constructor.** In a non-layout context
  (`library { exposed-modules: Foo }`) a field value runs to the next brace
  and cannot take a second line. Edits need to know that without
  re-deriving it from trivia.

**Token invariants.** These hold for anything `parseDocument` or `normalise`
returns:

- `tokenText` contains no newline. It is empty exactly for zero-width tokens
  (block ends, value ends, EOF).
- `tokenTrailing` is horizontal whitespace, then optionally a comment, then
  optionally one newline. Nothing follows the newline.
- `tokenLeading` is zero or more whole trivia lines, then horizontal
  whitespace. The EOF token is the exception: its leading trivia may end in a
  partial line. Zero-width tokens other than EOF have no partial line at all.

## Parsing and rendering

```haskell
-- Latti.Fields.Exact.Parse
parseDocument :: ByteString -> Either ParseError (Document Token)

-- Latti.Fields.Exact.Syntax
render      :: Document Token -> ByteString
renderToken :: Token -> Builder
```

`parseDocument` runs the same parser as `readFields`. It fails exactly when
`readFields` fails, with the same `ParseError`.

Projections forget the layout and give back what `readFields` would have
produced, minus positions:

```haskell
documentFields :: Document Token -> [Field ()]
itemField      :: Item Token -> Field ()
itemName       :: Item Token -> FieldName    -- lower-cased exactly as mkName does
argSectionArg  :: Arg Token -> SectionArg () -- ArgString loses its quotes
lineBytes      :: Token -> ByteString        -- tokenText
```

Trivia is stored as raw bytes. A structured view is a total function on
those bytes, needed only by code that has to look inside trivia:

```haskell
-- Latti.Fields.Exact.Trivia
data TriviaLine = TriviaLine
  { triviaIndent  :: !ByteString         -- spaces, tabs, NBSP
  , triviaComment :: !(Maybe ByteString) -- from "--" to the end of the line
  , triviaNewline :: !ByteString         -- "\n", "\r\n", "\r", or "" at EOF
  }

data Leading  = Leading  { leadingLines :: [TriviaLine], leadingIndent :: !ByteString }
data Trailing = Trailing { trailingSpace :: !ByteString
                         , trailingComment :: !(Maybe ByteString)
                         , trailingNewline :: !ByteString }

viewLeading    :: ByteString -> Leading
viewTrailing   :: ByteString -> Trailing
renderLeading  :: Leading -> ByteString   -- renderLeading . viewLeading == id
renderTrailing :: Trailing -> ByteString  -- renderTrailing . viewTrailing == id
indentWidth    :: ByteString -> Int       -- characters, NBSP counted as one
```

## Navigation

The optics are van Laarhoven style, with the `forall` written out in each
signature. No type synonyms are exported, so nothing clashes with `lens` or
`optics`. Like `Cabal-syntax`'s `*.Lens` modules, the module is meant to be
imported qualified, usually as `L`.

```haskell
-- Latti.Fields.Exact.Optics  (import qualified ... as L)

-- Something that holds a block of items: the document, or a section. The
-- block comes last among a container's tokens; edits rely on that.
class Traversable c => Container c where
  block :: Functor f => (Block ann -> f (Block ann)) -> c ann -> f (c ann)

instance Container Document
instance Container SectionItem   -- either body kind

items          :: (Container c, Applicative f) => (Item ann -> f (Item ann)) -> c ann -> f (c ann)
fields         :: (Container c, Applicative f) => (FieldItem ann -> f (FieldItem ann)) -> c ann -> f (c ann)
sections       :: (Container c, Applicative f) => (SectionItem ann -> f (SectionItem ann)) -> c ann -> f (c ann)

-- Direct children only, matched by name (case-insensitive, as mkName) and,
-- for sections, by the projected argument bytes (quotes stripped).
fieldsNamed    :: (Container c, Applicative f) => FieldName -> (FieldItem Token -> f (FieldItem Token)) -> c Token -> f (c Token)
sectionsNamed  :: (Container c, Applicative f) => FieldName -> [ByteString] -> (SectionItem Token -> f (SectionItem Token)) -> c Token -> f (c Token)
sectionsWhere  :: (Container c, Applicative f) => (SectionItem Token -> Bool) -> (SectionItem Token -> f (SectionItem Token)) -> c Token -> f (c Token)

-- Tokens.
itemNameToken  :: Functor f => (ann -> f ann) -> Item ann -> f (Item ann)
fieldNameToken :: Functor f => (ann -> f ann) -> FieldItem ann -> f (FieldItem ann)
sectionNameToken :: Functor f => (ann -> f ann) -> SectionItem ann -> f (SectionItem ann)
valueLines     :: Applicative f => (ann -> f ann) -> FieldItem ann -> f (FieldItem ann)
valueLineAt    :: Applicative f => Int -> (ann -> f ann) -> FieldItem ann -> f (FieldItem ann)
sectionArgs    :: Applicative f => (Arg ann -> f (Arg ann)) -> SectionItem ann -> f (SectionItem ann)
text, leading, trailing :: Functor f => (ByteString -> f ByteString) -> Token -> f Token

-- The three helpers Lattice needs without depending on lens. Effectful
-- updates need none: a traversal applied to an Either-returning function
-- is the effectful update.
over      :: ((a -> Identity b) -> s -> Identity t) -> (a -> b) -> s -> t
set       :: ((a -> Identity b) -> s -> Identity t) -> b -> s -> t
toListOf  :: ((a -> Const (Endo [a]) a) -> s -> Const (Endo [a]) s) -> s -> [a]
```

Notes:

- **Every match, in source order.** Names repeat freely, so a lookup by name
  is a filter, never a key. `L.sectionsNamed "library" [] . L.fieldsNamed
  "build-depends"` visits every field named `build-depends` directly inside
  every section named `library` with no arguments.
- **Direct children only.** A field inside a nested section (one named `if`,
  say) is not a direct child of the outer section. Reach it through the
  nested section, with `L.sectionsNamed` or `L.sectionsWhere`. A traversal
  over every item at every depth would overlap with itself, which is not
  lawful. `universe :: Container c => c Token -> [Item Token]` covers
  read-only walks instead.
- **Filtering traversals are lawful only if the update keeps the match.**
  As with `filtered`, an update must not change a matched item's name or
  arguments. Renaming goes through `itemNameToken` on the item itself.
- **A traversal that matches nothing does nothing.** Callers that require a
  match check `toListOf` first. The examples in §11 do.
- **`valueLines` and `valueLineAt` rewrite lines in place.** `valueLineAt i`
  focuses the line at index `i`, if there is one; it is how a layer above
  rewrites a single line, such as the neighbour of a line it inserts. Neither
  can change how many lines a field has. Changing the number of lines goes
  through §8.
- **`block` exposes the raw `[Item]`.** Editing that list directly bypasses
  all trivia handling. It is there for the cases §8 does not cover.

## Editing

All editing functions are pure. A function that can meet a layout it cannot
write into returns `Either EditError`, and composes through a traversal in
the `Either` applicative: `L.sectionsNamed "library" [] (insertItem …) doc`.
Deletion never fails.

### What callers describe

Callers describe new syntax without any whitespace. Style inference (§9)
supplies it.

```haskell
data NewItem
  = NewField FieldName [ByteString]        -- name, value lines
  | NewSection FieldName [NewArg] [NewItem]
  | Commented [ByteString] NewItem         -- comment lines above, without "-- "

data NewArg = NewArg ArgKind ByteString    -- ArgString: unquoted, escapes not interpreted

data Placement
  = First
  | Last
  | AfterFields                    -- after the last field that precedes the first section;
                                   -- Last if there are no sections
  | Before (Item Token -> Bool)    -- before the first match; Last if none matches
  | After  (Item Token -> Bool)    -- after the last match; Last if none matches
```

### Items in a container

```haskell
insertItem  :: Container c => Style -> Placement -> NewItem -> c Token -> Either EditError (c Token)
deleteItems :: Container c => (Item Token -> Bool) -> c Token -> c Token
```

There is deliberately no `Map`-style `alterField`. A name may occur any
number of times at one level, so "the field called `x`" is not defined at
this layer. Callers combine a traversal, which updates every match, with
`insertItem`, used when `toListOf` finds none (§11). Choosing one of several
matches is a decision for the layer that knows what the fields mean.

**Insertion** produces whole lines:

- **Indentation and alignment** come from §9.
- **Preceding blank lines** copy the nearest item of the same kind, looking
  first at the item that will follow the new one, then the one before it,
  then outwards. The first item of a block does not count: its blank lines
  separate it from what precedes the block, not from a sibling. With nothing
  to copy, a section that is not first gets one blank line and anything else
  none. The new item never gets more blank lines than the item it goes in
  front of has, so a tight group stays tight.
- **Where the new item goes among the trivia.** In front of an item, it goes
  after the trivia that is not that item's (everything up to its last blank
  line: a file header, a comment about a group) and before the comments that
  are. At the end of a block, it goes in front of the block end's trivia, so
  comments that Rule 2 gave to the block stay with the block.
- **Newline before.** If the token before the insertion point has no newline
  in its trailing trivia (the last line of a file without a final newline),
  the newline moves. The previous token gains one, and the new item's last
  token goes without one, so the file still ends without a newline. This can
  only be the end of a file: anywhere else, a token before the insertion
  point without a newline means the following item shares its line, and the
  insertion fails with `NoLayout`.
- **Into a braced block.** This works only if every existing item and the
  closing `}` start their own lines. Otherwise it fails with
  `NoLayout`. A braced block written on one line has no layout to copy, and
  putting a layout line in front of `}` would make the brace part of a field
  value.
- **Into an empty layout section.** The section's own indentation plus the
  style's indentation step.

**Deletion** removes each matching item's tokens and decides what happens to
its leading trivia:

- **Comment lines directly above the item,** with no blank line between,
  belong to it and are deleted with it.
- **Everything up to and including the last blank line** of its leading
  trivia is not the item's: typically a file header, or a comment about the group. It is kept,
  and moved to the leading trivia of the next token in the block (the next
  item or the block's end token).
- **Blank lines collapse.** Where kept lines meet the next token's own leading
  trivia, the number of blank lines between them is the larger of the two
  counts, not their sum. Deleting a section between two blank-line-separated
  sections therefore leaves one blank line, not two. On a tie the next
  token's own blank lines are kept, byte for byte.
- **Blank lines in front of the block end go.** They separated the deleted
  item from the one before it, and nothing follows them any more.
- **Trailing trivia goes with the item.** That includes a comment after a
  section header.
- **A shared line is handed on.** An item that shares the deleted item's
  last line (`else { … }` after `if … { … }`) takes over the deleted item's
  line start and indentation; otherwise it would move to the column of
  whatever precedes, which can be a different section. The other way round,
  deleting an item that shares its first line with the one before it
  (`else { … }`) leaves that line its newline.
- **A deeper next item is narrowed.** If the item after a deleted one is
  indented further than the deleted one, it takes the deleted item's
  indentation. Its own indentation may have been valid only because the
  deleted item ended the field before it: `   else { … }` at indent 3 after
  `  if … { … }` would otherwise become a value line of a field at indent 2.
  Narrowing a sibling never moves it out of its block, and its children stay
  indented past it.
- **Newline after.** Deleting the item that ends a file without a final
  newline takes the newline from the token now before the end, so the file
  still ends without one. This mirrors insertion.

### Lines in a field value

```haskell
setValueLines    :: Style -> [ByteString] -> FieldItem Token -> Either EditError (FieldItem Token)
insertValueLine  :: Style -> Int -> ByteString -> FieldItem Token -> Either EditError (FieldItem Token)
deleteValueLines :: (ByteString -> Bool) -> FieldItem Token -> FieldItem Token
```

`setValueLines` replaces the whole value:

- **Shape is kept.** A first line on the name's line stays there;
  continuation lines keep their indentation.
- **An empty value takes the §9 shape.**
- **Comments between the old lines are dropped,** because there is no old
  line left to attach them to. The value's end comments (Rule 2) are kept. To
  keep interior comments, edit line by line.
- **`InlineValue` takes zero or one line.** More fails with `NoLayout`.

`insertValueLine` inserts before index `i`, clamped to the line count:

- **Indentation** copies the adjacent continuation line: the previous one,
  else the next.
- **Only an inline first line exists:** the new line is aligned under the
  first line's column with spaces. If tabs or NBSPs make that column
  ambiguous, it uses the name's indentation plus the indentation step
  instead.
- **An `InlineValue` that already has a line** fails with `NoLayout`.

`deleteValueLines` follows the item deletion rules:

- **Comment lines directly above** a deleted line go with it.
- **Blank-line-separated comments** stay.
- **Deleting a first line on the name's line** gives its newline to the
  colon; the lines after it, if any, stay on their own lines.
- **Deleting every line of a layout value** leaves `name:` with no value. That
  is valid syntax, and whether it is meaningful is the caller's business.

### Sections and tokens

```haskell
setSectionArgs :: [NewArg] -> SectionItem Token -> SectionItem Token
```

- **Spacing.** The first argument keeps the spacing the old first argument
  had after the name (one space if there were no arguments). The rest are
  separated by one space. Whatever ended the header line (a comment, the
  newline, the space before a brace) still ends it.
- **One argument, one token.** Each `NewArg` must lex as one token:
  `NewArg ArgName "os(windows)"` lexes as four, so the check of §10 rejects
  it with `ResultDiffers`. Spelling conditions is the job of the layer that
  knows what they mean.
- **Renaming** an item, or rewriting one token, goes through the token lenses.
  Validity is left to §10.

### New files

```haskell
newDocument :: Style -> [NewItem] -> Document Token
```

`latti new` and `latti init` can build their files through the same printer
that edits use. One code path then decides what Lattice's output looks like:
`newDocument` inserts each item last into an empty document.

## Style inference

```haskell
-- Latti.Fields.Exact.Style
data Style = Style
  { styleNewline    :: !ByteString  -- most frequent line ending; "\n" if the file has none
  , styleIndentStep :: !ByteString  -- most frequent child-minus-parent indentation; four spaces if none
  , styleNameCase   :: !NameCase    -- TitleCase if most field names start upper-case
  , styleValueShape :: !ValueShape  -- for multi-line values when no sibling shows one
  }

data NameCase   = AsGiven | TitleCase                 -- TitleCase: Build-Depends
data ValueShape = FirstLineInline | FirstLineBelow

inferStyle   :: Document Token -> Style
defaultStyle :: Style    -- for newDocument: LF, four spaces, AsGiven, FirstLineBelow

-- What one container shows: decided per edit, exported for tests and callers.
data Local = Local
  { localIndent :: !ByteString                       -- for a new item
  , localAlign  :: !(Maybe Int)                      -- the column siblings align values to
  , localShape  :: !(Maybe (ValueShape, ByteString)) -- a sibling's multi-line value
  }
inferLocal :: Container c => Style -> Maybe ByteString -> Int -> c Token -> Local
```

`Style` holds what is decided once per document. Each edit decides the rest
locally, from the container it edits:

- **Indentation of a new item** copies the indentation bytes of a sibling
  that starts its own line: the item at the insertion point, else the one
  before it, else the nearest.
  Bytes, not a width, so tab-indented files stay tab-indented. With no
  sibling, it is the container's indentation plus `styleIndentStep`, or none
  at the top level.
- **Value alignment.** Some sibling fields have their first value line on the
  name's line, and their colons padded so the values start at the same
  column. If at least two share the most common column, and at least one of
  those is padded (more than one space after the colon), the new field is
  padded to that column, or given one space if its name is too long.
  Otherwise one space. Two unpadded fields whose names happen to be the same
  length are not an alignment. The column is
  measured in characters, as `indentWidth` measures. A line containing a tab
  before the value counts as unaligned.
- **Multi-line values** copy a sibling multi-line field's shape: whether its
  first line is inline, and the indentation bytes of its continuation lines.
  Failing that, they use `styleValueShape` with the name's indentation plus
  `styleIndentStep`.
- **Line endings** of every inserted line are `styleNewline`. A CRLF file
  therefore stays CRLF, which matters because Windows is tier 1.

## Checked edits

`normalise` re-applies the ownership rules of §4 to a whole document. It
cannot change the rendered bytes; it only re-splits trivia between tokens:

```haskell
normalise :: Document Token -> Document Token
-- render . normalise == render
-- normalise . normalise == normalise
```

The editing functions of §8 only promise to leave trivia in *some* gap. Rule 2
depends on the indentation of an enclosing section that a single container
cannot see. `normalise` is what restores the canonical split, and the checked
entry points below run it.

Types cannot prevent every broken edit:

- a new line beginning with `--` is a comment, not a value line;
- a newline inside a token splits it;
- `}` in a layout field line becomes part of the value;
- a section argument may need quoting.

So every result is rendered, parsed again and compared:

```haskell
data EditError
  = NoLayout String              -- the edit needs lines of its own and the target has none
  | InputUnparseable ParseError  -- editDocument only
  | ResultUnparseable ParseError -- the rendered result does not parse
  | ResultDiffers                -- it parses, but not to the structure the edit built

-- | Render and verify.
checkedRender :: Document Token -> Either EditError ByteString

-- | Parse, edit, verify.
editDocument :: (Document Token -> Either EditError (Document Token))
             -> ByteString -> Either EditError ByteString
```

`checkedRender d` renders `normalise d`, parses the result again, and requires
its `documentFields` to equal `documentFields d`. The extra parse costs about
20 µs for a typical file.

`render` without a check stays exported, for tests and for callers that check
in some other way.

## Worked examples

Each example here becomes a golden test.

**Inserting a field: alignment, and placement after the fields.**

```haskell
L.sectionsNamed "test-suite" ["spec"]
  (insertItem s AfterFields (NewField "build-depends" ["base"])) doc
```

```diff
 test-suite spec
     type:             exitcode-stdio-1.0
     main-is:          Spec.hs
     hs-source-dirs:   test
+    build-depends:    base

     if os(windows)
         ghc-options: -threaded
```

The siblings pad their values to column 23, so the new field does too.
`AfterFields` puts it before the `if` block.

**Deleting a field: its comment goes, the next group's comment stays.**

```haskell
deleteItems ((== "build-depends") . itemName)
```

```diff
 library
   exposed-modules: Foo
-  -- needed for the JSON instances
-  build-depends: aeson

   -- TODO: drop once we require GHC 9.8
   other-extensions: TypeAbstractions
```

**Deleting the first item: a file header separated by a blank line is kept.**

```diff
 -- Copyright header

-cabal-version: 3.0
 name: foo
```

**Inserting a value line: indentation copied from its neighbours.**

```haskell
(L.sectionsNamed "library" [] . L.fieldsNamed "exposed-modules")
  (insertValueLine s 2 "Foo.Baz") doc
```

```diff
   exposed-modules:
       Foo
       Foo.Bar
+      Foo.Baz
```

**Composing: add a line to a field, creating the field if there is none.**

```haskell
addLine :: Style -> FieldName -> ByteString -> SectionItem Token
        -> Either EditError (SectionItem Token)
addLine s name line sec
  | null (L.toListOf (L.fieldsNamed name) sec) =
      insertItem s AfterFields (NewField name [line]) sec
  | otherwise =
      L.fieldsNamed name (insertValueLine s maxBound line) sec  -- the index is clamped

example :: ByteString -> Either EditError ByteString
example = editDocument $ \doc ->
  L.sectionsNamed "library" [] (addLine (inferStyle doc) "exposed-modules" "Foo.Baz") doc
```

If the section has two fields of that name, both gain the line; if the
document has two matching sections, so do both. That is what a traversal
means. A caller that wants one of them chooses it before calling.

## Laws and tests

The laws, each checked by the test plan below:

1. **Round trip.** `render <$> parseDocument bs == Right bs`, whenever
   `readFields bs` succeeds.
2. **Same parser.** `parseDocument bs` fails exactly when `readFields bs`
   does, with the same error. Otherwise `documentFields` equals `map void` of
   `readFields`.
3. **Canonical form.** For any document `d` obtained from `parseDocument`
   followed by any sequence of edits, `parseDocument (render d) ==
   Right (normalise d)`. In words: what an edit builds is what you get back
   when you read the file again, so edits behave the same whether or not the
   file was saved in between.
4. **`normalise` preserves bytes, and is idempotent.** It is the identity on
   anything `parseDocument` returns.
5. **Insert then delete is the identity.** If no item named `n` exists, then
   `deleteItems ((== n) . itemName) <$> insertItem s p (NewField n ls) c ==
   Right c`, up to `normalise`. The same holds for value lines, with one
   exception: whitespace after the colon of an empty value becomes the
   padding of the first line inserted into it, and deleting that line does
   not put it back. `foo:` and `foo: ` both become `foo: x`, so no deletion
   could tell which to restore, and restoring trailing whitespace in the
   common case would be worse than dropping it in this one.
6. **Trivia views round-trip.** `renderLeading . viewLeading == id`, and the
   same for `Trailing`.

The test plan follows the repository's rule: test a set by enumerating it.

- **Laws 1, 2 and 4** run on:
  - every file in the Hackage index;
  - the cabal repository's corpus;
  - both fuzzers in `differential/`;
  - the 256 byte-value golden cases.

  The round trip is total, so any byte lost or duplicated anywhere is a
  disagreement.
- **Laws 3 and 5, and style inference,** are run on every file of the index.
  For every container in the file:
  - insert a field and a section, check law 5, require `checkedRender` to
    succeed, and check directly that the new item is indented and aligned
    like its siblings;
  - delete every item, one at a time, and require `checkedRender` to succeed.

  That is a few million further parses, which is minutes, not hours. Any
  failure of the direct check is a style-inference bug.
- **Golden tests:** the examples of §11, plus one per ownership rule.

Where they run: laws 1, 2 and 4, and the token invariants of §5, are part of
every `differential` check, so `--tar`, a directory, `--fuzz` and
`--fuzz-lines` all cover them; `test/ExactSpec.hs` runs them on every golden
input, including the 256 byte cases. `differential --edits` runs laws 3 and 5
and the style checks, and also inserts and deletes a value line in every
field. The golden tests are in `test/ExactSpec.hs`.

## Implementation in the parser

The lexer does not change. The parser changes as follows:

1. **Every token consumer returns its span.** That includes those that
   currently return `()`: `tokColon`, `openBrace` and `closeBrace`. A brace at
   the start of a line is reported at the line start (`GRAMMAR.md`), so its
   span is the one byte before the position after the token.
2. **The grammar functions build one internal tree.** It carries every
   token's start and the shape `Document` needs: which values and bodies were
   layout, braced or inline, as constructors of the element type so that the
   tree costs one node per element. Ends need not be stored: names, field
   lines and arguments are exact slices of the input (a quoted argument is
   its contents and two quotes), and colons and braces are one byte. The
   grammar moved from `Parser` to the internal module `Grammar`, because both
   entry points have to run it and `Parser` is exposed.
3. **`readFields'` projects that tree** to `[Field Position]`, as today.
   `parseDocument` projects it to `Document Token`: slice the token texts,
   split the gaps by Rule 1, then apply Rules 2 and 3. The trivia rules sit
   in their own module, `Ownership`, which `normalise` reuses on a document
   flattened back to tokens and gaps.

There is one grammar and no second parser, so `parseDocument` cannot drift
from `readFields`.

**Requirement:** `cabal run bench` shows no regression in `readFields` beyond
measurement noise. If recording spans costs a measurable amount, the grammar
functions get a builder parameter that is specialised away (`INLINE`) for
`readFields`. The README reports `parseDocument`'s own cost, measured.

**Measured** (2026-10-09): see the README's "Is it faster?". Recording the
colon and brace positions costs 0.6% more allocation for `readFields`.

## Modules

| module | exposed | contents |
|---|---|---|
| `Latti.Fields.Exact.Syntax` | yes | `Token`, the tree types, `render`, projections |
| `Latti.Fields.Exact.Parse` | yes | `parseDocument` |
| `Latti.Fields.Exact.Trivia` | yes | structured views of trivia |
| `Latti.Fields.Exact.Optics` | yes | `Container`, lenses and traversals, `over`, `set`, `toListOf` |
| `Latti.Fields.Exact.Style` | yes | `Style`, `inferStyle`, `defaultStyle`; per-container inference |
| `Latti.Fields.Exact.Edit` | yes | `NewItem`, `Placement`, item and line edits, `normalise`, `checkedRender`, `editDocument`, `newDocument` |
| `Latti.Fields.Exact.Ownership` | no | Rules 1–3, shared by parsing and `normalise` |
| `Latti.Fields.SpanTree` | no | the parser's internal tree and both projections |
| `Latti.Fields.Grammar` | no | the grammar, moved out of `Parser` so that both entry points can run it; `ParseError` |

All are `Haskell2010` with the extensions spelled out, like `Parser.hs`
(`RankNTypes` for the optics). Nothing here touches the four modules that
mirror `Cabal-fields`. The README's "API differences" table gains a row for
the additions.

## Changes made while implementing

Each settled on 2026-10-09, while implementing; the sections above already
say what was built.

- **Blank lines before a new item (§8).** The draft said they copy the item
  that will follow the new one. §11's first example contradicts that: the
  `if` that follows has a blank line above it, and the new field gets none.
  They now copy the nearest item of the same kind, starting with the one that
  follows, and never exceed the following item's count. The cap is also what
  makes law 5 hold: deleting the new item collapses its blank lines into the
  following item's, which only gives back the original if they were no more.
- **Where an inserted item goes among the trivia (§8),** which the draft left
  open: after what is not the following item's, before what is, and in front
  of a block end's trivia. Law 5 forces both: anything else would make a
  later deletion take comments that were not the new item's.
- **Deletion drops blank lines in front of a block end, and mirrors the
  final-newline rule of insertion (§8).** Without either, deleting what was
  just inserted last would leave blank lines, or a final newline, behind.
- **`Container` has `Traversable` as a superclass (§7).** Edits walk the
  container's own tokens (a section's header, a document's byte-order mark)
  to decide whether the insertion point starts a line.
- **`fieldNameToken` and `sectionNameToken` (§7).** `fieldsNamed` focuses a
  `FieldItem`, not an `Item`, so renaming one needs a lens at that type.
- **`Local` and `inferLocal` are exported (§9).** They are the per-container
  half of style inference, and the tests check new items against them.
- **Non-breaking-space indentation of comments (§4).** The lexer never
  treats such a line as a comment, so Rule 2 never meets one; the golden test
  for indentation width uses tabs instead.
- **A `Grammar` module (§13, §14).** Not in the draft's table; see §13.
- **Deletion hands a shared line on (§8).** Found by `differential --edits`
  on Hackage: deleting `if … { … }` left the `else { … }` that followed it on
  the same line at column 0, outside its section.
- **Deletion narrows a deeper next item (§8).** Found by `differential
  --edits` on Hackage (lvish 1.1.1.1): deleting an `if` let the `else` after
  it, indented one space more, become part of the field before.
- **Law 5 has one exception (§12).** Found by `differential --edits` on
  Hackage: dozens of old files leave whitespace after the colon of an empty
  field (`Extensions: `). Inserting a value line there cannot be undone
  exactly; see law 5. The whitespace is kept as the new line's padding,
  which is often alignment.
