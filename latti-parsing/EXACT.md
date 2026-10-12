# Exact printing and editing

Status: **implemented** (2026-10-09), **rebuilt** (2026-10-12). Proposed and
implemented the same day. Decided the same day: the default indentation step
is four spaces (§9), names carry no meaning at this layer (below), and lexer
warnings play no part in this API. Editing the entries of a list value was
first placed in this package and moved out the same day, because it needs
value syntax that the fields format does not define (see Non-goals).
A cursor (zipper) API with XPath-style paths was proposed and implemented
the same day (2026-10-12, §15).

**Rebuilt 2026-10-12.** The first implementation attached trivia to tokens
(each token carried its leading and trailing whitespace as bytes, the model
of SwiftSyntax and Roslyn) and built the lossless tree after the parse, from
positions. It was decided that the grammar should build the lossless tree
directly and that trivia should be tokens in the tree, as in rowan. This
document now describes that model; [Changes made while
implementing](#changes-made-while-implementing) lists what each round of
implementation settled differently from its draft, and why.

This document designs an API for editing `.cabal` and `cabal.project` files
without changing any byte the edit did not ask to change. It sits on the
field layer that `GRAMMAR.md` specifies, and it is what the parser produces.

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
3. [The model: trivia are tokens](#the-model-trivia-are-tokens)
4. [Placement rules](#placement-rules)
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
15. [Cursors and paths](#cursors-and-paths)
16. [Changes made while implementing](#changes-made-while-implementing)

---

## Goals and non-goals

**Goals.**

- **Exact printing.** Parsing a file and rendering it without edits gives back
  the input byte for byte. That includes the BOM, CR and CRLF line endings,
  tabs, non-breaking spaces, comments, blank lines, trailing whitespace, the
  original case of field names, and quotes around section arguments.
- **One tree.** The parser builds the lossless tree and nothing else.
  `readFields`, which `Cabal-fields` code expects, is a projection of it.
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
  `readFields` rejects, with the same error. Error-tolerant trees with error
  nodes, which rowan trees are, are out of scope: a recovery mode for an
  editor can be added later as an extra constructor, which the typed tree
  makes visible at every match.
- **Warnings.** Nothing here returns or checks lexer warnings. `readFields'`
  remains the way to get them.
- **Positions.** The tree carries no `Position`s, which an edit would make
  stale. `readFields` computes them from the tree when they are needed.

## Prior art

| tool | approach | fit for `.cabal` |
|---|---|---|
| `cabal-add` (used by the HLS "add dependency" action) | splices bytes into the original file at positions from `readFields` | edits do not compose; style is inferred by ad hoc rules on positions |
| `cabal-fmt` | parses, reprints everything in one style, recovers comments by position | reformats the whole file |
| `toml_edit` (`cargo add`, `uv add`) | lossless tree; every item carries raw prefix/suffix trivia and its original spelling; new items copy style from their neighbours | the editing model followed here |
| Go `modfile`, `buildozer` | comments attached to a syntax tree; reprinted in the one canonical style | relies on a canonical format, which `.cabal` does not have |
| rowan (rust-analyzer) | lossless concrete syntax tree built by the parser; whitespace and comments are tokens in the tree, children of the node that spans them | **the tree model followed here** |
| SwiftSyntax, Roslyn | lossless tree built by the parser; trivia attached to tokens, split into leading and trailing at the end of the line | the model of the first implementation (2026-10-09) |

rowan and SwiftSyntax both put a homogeneous, kind-tagged tree underneath
typed accessors. That layer serves incremental reparse, error-tolerant
nesting and a tree builder shared across grammars, none of which Lattice
needs. The tree here is typed throughout: in Haskell the typed tree already
gives what the untyped layer gives them, and going untyped would make every
accessor partial.

## The model: trivia are tokens

The lexer of `GRAMMAR.md` splits the input into two kinds of bytes:

- **Syntax:** names, section arguments, `:`, `{`, `}`, and field lines.
- **Trivia:** horizontal whitespace (space, tab, the UTF-8 non-breaking
  space), newlines, comments, and the BOM.

Both are tokens. Where the Alex lexer skips whitespace, a newline or a
comment, this lexer returns it, and the grammar puts it in the tree, in
sequence with the syntax tokens, as a child of the node that spans it:

```haskell
data Token = Token
  { tokenKind :: !Kind
  , tokenText :: !ByteString  -- the token's exact source bytes
  }
```

Every byte of the input belongs to exactly one token, every constructor
lists its fields in source order, and the derived `Foldable` visits tokens
in source order, so:

```haskell
render = B.concat . map tokenText . toList
```

Every token's text is a slice of the input, so parsing copies nothing.
Indentation and end-of-file are tokens to the parser, but they consume no
bytes of their own beyond whitespace, so here they are not tokens at all:
indentation is a `Space` that follows a `Newline`, and the file ends where
the document's children end. There are no zero-width tokens.

## Placement rules

Exact printing works whatever node holds a trivia token. Editing does not:
which node holds a comment decides whether deleting the node deletes the
comment. The placement is therefore fixed once, by two rules. The grammar
applies them as it builds the tree, and `normalise` (§10) applies them again
after edits.

**Rule 1: a node spans from its first syntax token to its last; an item also
holds the whitespace in front of its name, and runs on to the end of its last
line.** Every other token is a child of the innermost node whose span
contains it, so trivia between two sibling nodes belongs to their parent. In
a layout block an item is therefore tight: the newline in front of it, the
comment lines above it and the blank lines between it and its neighbours are
its siblings, each a whole line. Within a section, the header holds what lies
between the name and the body, and a layout body starts at the newline that
ends the header line.

The two exceptions let an item be edited on its own. The whitespace directly
in front of the name is the item's indentation, which the edits of §8 and the
style inference of §9 read off the item rather than off its parent. The
trivia after an item on its last line goes with the item: the whitespace
after an empty value (`Extensions:     `) and a comment after a header
(`library -- main`) are inside the item whether or not anything is under it,
in the value and the header, and what follows a closing brace on its line
(`}   `) is in `bracedAfter`; so an edit that fills the value or the body, or
adds a line after the item, has the line to itself. A run of trivia with no
newline in it is in front of an enclosing brace, and is the enclosing block's.
The newline is the parent's.

Nodes are deliberately not given the comment lines directly above them, as
rust-analyzer's tree builder does for doc comments. The deletion rule of §8
reads them from the siblings instead.

**Rule 2: comment lines at the end of a layout block belong to the block.**
Some comment lines sit after the last syntax token of a layout section body
or a layout field value and before the next syntax token. Those indented
further than the section's or the field's name extend the block: the block
ends at its last such comment, and the newline after it is the parent's.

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
whitespace, counting a tab or a non-breaking space as one. A comment line is
recognised only after spaces and tabs, as the lexer recognises it: a line
that starts with a non-breaking space and then `--` is a field line inside a
field value, and a parse error elsewhere. When several layout blocks end at
the same point, the innermost one claims first, taking the longest run of
lines indented further than its own name. Blank lines are claimed only when a
claimed comment line follows them. A comment on the block's last line, before
any newline, goes with the first claimed comment line. A final comment line
is claimed whether or not a newline follows it. Whatever is left goes to the
enclosing block.

There is no third rule: the document holds everything, so what follows the
last item of a file is the document's last children, and the BOM, when
present, is its first.

## Types

```haskell
-- Latti.Fields.Syntax

data Token = Token { tokenKind :: !Kind, tokenText :: !ByteString }

data Kind
  -- syntax
  = Name                              -- a field or section name, as spelled
  | ArgName | ArgString | ArgOther    -- a section argument; ArgString keeps its quotes
  | Colon | OpenBrace | CloseBrace
  | Line                              -- a field line, as the lexer takes it
  -- trivia
  | Space                             -- a run of spaces, tabs and non-breaking spaces
  | Newline                           -- one line ending: \n, \r\n or \r
  | Comment                           -- from "--" to the end of the line, newline excluded
  | Bom                               -- the three bytes of the byte-order mark

isTrivia :: Kind -> Bool

-- | A whole file: everything in it.
newtype Document tok = Document [Child tok (Item tok)]

-- | One child of a sequence: a trivia token, or a node.
data Child tok a = Trivia tok | Node a

data Item tok = ItemField (FieldItem tok) | ItemSection (SectionItem tok)

data FieldItem tok = FieldItem
  { fieldItemIndent      :: [tok]        -- the Space in front of the name, if any
  , fieldItemName        :: tok          -- Name
  , fieldItemBeforeColon :: [tok]        -- Space tokens; usually none
  , fieldItemColon       :: tok          -- Colon
  , fieldItemValue       :: Value tok    -- everything after the colon
  }

data Value tok
  = LayoutValue [tok]                      -- Line and trivia tokens, any number of lines
  | BracedValue [tok] (Braced tok [tok])   -- trivia before '{'; '{', Line and trivia tokens, '}'
  | InlineValue [tok]                      -- non-layout context: Space tokens and at most one Line

data Braced tok a = Braced
  { bracedOpen   :: tok                    -- OpenBrace
  , bracedInside :: a
  , bracedClose  :: tok                    -- CloseBrace
  , bracedAfter  :: [tok]                  -- the trivia after '}' on its line
  }

data SectionItem tok = SectionItem
  { sectionItemIndent :: [tok]       -- the Space in front of the name, if any
  , sectionItemName   :: tok         -- Name
  , sectionItemHeader :: [tok]       -- the argument tokens and the trivia among and after them, up to the body
  , sectionItemBody   :: Body tok
  }

data Body tok
  = LayoutBody [Child tok (Item tok)]
  | BracedBody (Braced tok [Child tok (Item tok)])
```

Every type derives `Eq` and `Show`; `Document`, `Item`, `FieldItem`,
`Value`, `SectionItem` and `Body` are `Functor`, `Foldable` and `Traversable`
over the token type, and every constructor lists its fields in source order.
That is a documented invariant, because `render` depends on it. `Child` and
`Braced` hold tokens on both sides of their other parameter, so they have no
instances of their own; the tree's instances go through `traverseChild` and
`traverseBraced`.

The names deliberately differ from `Latti.Fields.Field`'s `Field`, `Name`
and `FieldLine`, so both modules can be imported together.

Why each shape:

- **Colon, braces and quotes are tokens.** Deleting or replacing a neighbour
  can therefore never take them along. The experiment in
  `cabal-fields-experiments` showed that it does otherwise: deleting a field
  with an empty value moved its colon onto the previous field's value.
- **Sequences are lists of children.** A block, a value and a header are
  each one list, trivia and syntax in source order. Where only tokens occur
  the list is `[tok]` and the kind tells them apart; where nodes occur it is
  `[Child tok (Item tok)]`.
- **`InlineValue` is its own constructor.** In a non-layout context
  (`library { exposed-modules: Foo }`) a field value runs to the next brace
  and cannot take a second line. Edits need to know that without
  re-deriving it from trivia.
- **Items hold their indentation.** It is what an edit on the item alone
  needs most, and what a sibling copies (§9).

**Token invariants.** These hold for anything `parseDocument` or `normalise`
returns:

- No token is empty, and only a `Newline` contains a newline.
- A `Space` is a maximal run: two are never adjacent.
- A `Comment` starts with `--` and runs to the end of its line.
- Indentation is a `Space` that follows a `Newline`, the `Bom`, or the start
  of the file. A blank line is a `Newline` preceded by a `Newline`, with at
  most a `Space` between. A comment line is `Space`? `Comment` `Newline`?.
- The token sequence of a document is exactly what the lexer produces for
  its rendering, trivia included, and every slot holds the kinds it is meant
  to: a name where a name goes, lines and trivia in a value, arguments and
  trivia in a header, trivia alone among children.

## Parsing and rendering

```haskell
-- Latti.Fields.Parser
parseDocument :: ByteString -> Either ParseError (Document Token)
readFields    :: ByteString -> Either ParseError [Field Position]
readFields'   :: ByteString -> Either ParseError ([Field Position], [LexWarning])

-- Latti.Fields.Syntax
render       :: Document Token -> ByteString
renderTokens :: Foldable t => t Token -> ByteString
```

`parseDocument` is the grammar's output. `readFields'` is a projection of it
(`Latti.Fields.Project`): names are lower-cased with `mkName`, quoted
arguments lose their quotes, `Line` tokens become `FieldLine`s. Positions
come from one walk over the tokens, counting bytes and newlines, with the
column correction the Alex lexer applies after a run of indentation holding
non-breaking spaces. The same walk derives every warning: the BOM from the
`Bom` token, non-breaking spaces and tabs from the indentation `Space`
tokens, brace syntax from the `OpenBrace` tokens, and inconsistent
indentation from the fields. Which runs count as indentation, and where a
brace at a line start is reported, follow the lexer's start-of-line rules;
the walk replays them over the trivia. There is one grammar and no second
parser, so `readFields` cannot drift from `parseDocument`.

Projections without positions are in `Latti.Fields.Syntax`, for code that
has the tree already:

```haskell
documentFields :: Document Token -> [Field ()]
itemField      :: Item Token -> Field ()
itemName       :: Item Token -> FieldName    -- lower-cased exactly as mkName does
itemIndent     :: Item Token -> ByteString   -- the Space in front of the name, or nothing
argSectionArg  :: Token -> SectionArg ()     -- ArgString loses its quotes
```

## Navigation

The optics are van Laarhoven style, with the `forall` written out in each
signature. No type synonyms are exported, so nothing clashes with `lens` or
`optics`. Like `Cabal-syntax`'s `*.Lens` modules, the module is meant to be
imported qualified, usually as `L`.

```haskell
-- Latti.Fields.Optics  (import qualified ... as L)

-- Something that holds a sequence of items: the document, or a section. The
-- sequence comes last among a container's tokens; edits rely on that.
class Traversable c => Container c where
  block           :: Functor f => ([Child ann (Item ann)] -> f [Child ann (Item ann)]) -> c ann -> f (c ann)
  blockStartsLine :: c ann -> Bool   -- a document's sequence starts a line; a section's follows its header
  blockBraced     :: c ann -> Bool

instance Container Document
instance Container SectionItem   -- either body kind

items          :: (Container c, Applicative f) => (Item ann -> f (Item ann)) -> c ann -> f (c ann)
fields         :: (Container c, Applicative f) => (FieldItem ann -> f (FieldItem ann)) -> c ann -> f (c ann)
sections       :: (Container c, Applicative f) => (SectionItem ann -> f (SectionItem ann)) -> c ann -> f (c ann)
trivia         :: (Container c, Applicative f) => (ann -> f ann) -> c ann -> f (c ann)   -- the trivia among the items

-- Direct children only, matched by name (case-insensitive, as mkName) and,
-- for sections, by the projected argument bytes (quotes stripped).
fieldsNamed    :: (Container c, Applicative f) => FieldName -> (FieldItem Token -> f (FieldItem Token)) -> c Token -> f (c Token)
sectionsNamed  :: (Container c, Applicative f) => FieldName -> [ByteString] -> (SectionItem Token -> f (SectionItem Token)) -> c Token -> f (c Token)
sectionsWhere  :: (Container c, Applicative f) => (SectionItem Token -> Bool) -> (SectionItem Token -> f (SectionItem Token)) -> c Token -> f (c Token)

-- Tokens.
itemNameToken    :: Functor f => (ann -> f ann) -> Item ann -> f (Item ann)
fieldNameToken   :: Functor f => (ann -> f ann) -> FieldItem ann -> f (FieldItem ann)
sectionNameToken :: Functor f => (ann -> f ann) -> SectionItem ann -> f (SectionItem ann)
valueLines       :: Applicative f => (Token -> f Token) -> FieldItem Token -> f (FieldItem Token)   -- the Line tokens
valueLineAt      :: Applicative f => Int -> (Token -> f Token) -> FieldItem Token -> f (FieldItem Token)
sectionArgs      :: Applicative f => (Token -> f Token) -> SectionItem Token -> f (SectionItem Token) -- the argument tokens
text             :: Functor f => (ByteString -> f ByteString) -> Token -> f Token
kind             :: Functor f => (Kind -> f Kind) -> Token -> f Token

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
- **`block` exposes the raw children.** Editing that list directly bypasses
  all trivia handling. It is there for the cases §8 does not cover.

## Editing

All editing functions are pure. A function that can meet a layout it cannot
write into returns `Either EditError`, and composes through a traversal in
the `Either` applicative: `L.sectionsNamed "library" [] (insertItem …) doc`.
Deletion never fails.

Edits work on lines. An item's indentation is its own, but the newline in
front of it, the comment lines above it and the blank lines between it and
its neighbours are its siblings in the container, so the edits that add or
remove items take the container; the edits to the lines of a field's value
take the field, which holds every token of its value.

### What callers describe

Callers describe new syntax without any whitespace. Style inference (§9)
supplies it.

```haskell
data NewItem
  = NewField FieldName [ByteString]        -- name, value lines
  | NewSection FieldName [NewArg] [NewItem]
  | Commented [ByteString] NewItem         -- comment lines above, without "-- "

data NewArg = NewArg Kind ByteString       -- ArgName, ArgString or ArgOther; ArgString: unquoted, escapes not interpreted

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
  after the lines that are not that item's (everything up to its last blank
  line: a file header, a comment about a group) and before the comment lines
  that are. At the end of a block, it goes in front of the lines that end
  the block, so comments that Rule 2 gave to the block stay with the block.
- **Newline before.** Every line of the tree begins with its newline, so a
  new item at the end of a file without a final newline gets one in front
  of it and none after, and the file still ends without one. In front of
  an item whose line is shared with the one before it (`} else {`), the
  insertion fails with `NoLayout`.
- **Into a braced block.** This works only if every existing item and the
  closing `}` start their own lines. Otherwise it fails with
  `NoLayout`. A braced block written on one line has no layout to copy, and
  putting a layout line in front of `}` would make the brace part of a field
  value.
- **Into an empty layout section.** The section's own indentation plus the
  style's indentation step.

**Deletion** removes each matching item and decides what happens to the
lines around it:

- **Comment lines directly above the item,** with no blank line between,
  belong to it and are deleted with it. So are the newline in front of it,
  its indentation, and the trivia after it on its last line (a comment after
  a closing brace).
- **Everything up to and including the last blank line** above it is not
  the item's: typically a file header, or a comment about the group. It is
  kept, and moved in front of the next item in the block, or to the end of
  the block.
- **Blank lines collapse.** Where kept lines meet the lines above the next
  item, the number of blank lines between them is the larger of the two
  counts, not their sum. Deleting a section between two blank-line-separated
  sections therefore leaves one blank line, not two. On a tie the next
  item's own blank lines are kept, byte for byte.
- **Blank lines in front of the block end go.** They separated the deleted
  item from the one before it, and nothing follows them any more.
- **A shared line is handed on.** An item that shares the deleted item's
  last line (`else { … }` after `if … { … }`) takes over the deleted item's
  line start and indentation; otherwise it would move to the column of
  whatever precedes, which can be a different section. The other way round,
  deleting an item that shares its first line with the one before it
  (`else { … }`) leaves that line its newline, and takes the space in front
  of its own name.
- **A deeper next item is narrowed.** If the item after a deleted one is
  indented further than the deleted one, it takes the deleted item's
  indentation. Its own indentation may have been valid only because the
  deleted item ended the field before it: `   else { … }` at indent 3 after
  `  if … { … }` would otherwise become a value line of a field at indent 2.
  Narrowing a sibling never moves it out of its block, and its children stay
  indented past it.
- **Newline after.** The newline after an item belongs to the line that
  follows, so deleting the item that ends a file without a final newline
  leaves the file ending without one. This mirrors insertion.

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
- **The whitespace after the colon of an empty value** is kept as the
  padding before the new first line; it is often alignment.

`insertValueLine` inserts before index `i`, clamped to the line count:

- **Indentation** copies the adjacent continuation line: the previous one,
  else the next.
- **Only an inline first line exists:** the new line is aligned under the
  first line's column with spaces. If tabs or NBSPs make that column
  ambiguous, it uses the name's indentation plus the indentation step
  instead.
- **In front of an inline first line** the new line takes the name's line,
  and the old first line moves under it as a continuation line.
- **An `InlineValue` that already has a line** fails with `NoLayout`.

`deleteValueLines` follows the item deletion rules:

- **Comment lines directly above** a deleted line go with it.
- **Blank-line-separated comments** stay.
- **Deleting a first line on the name's line** gives its line to the colon;
  the lines after it, if any, stay on their own lines.
- **Deleting every line of a layout value** leaves `name:` with no value. That
  is valid syntax, and whether it is meaningful is the caller's business.

### Sections and tokens

```haskell
setSectionArgs :: [NewArg] -> SectionItem Token -> SectionItem Token
```

- **Spacing.** The first argument keeps the spacing the old first argument
  had after the name (one space if there were no arguments). The rest are
  separated by one space. Whatever ended the header line (a comment, the
  space before a brace) still ends it.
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
-- Latti.Fields.Style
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
  at the top level. A section holds its own indentation (Rule 1), so this
  works on a section reached through a traversal.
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

`normalise` re-applies the placement rules of §4 to a whole document. It
cannot change the rendered bytes; it only moves trivia tokens between nodes:

```haskell
normalise :: Document Token -> Document Token
-- render . normalise == render
-- normalise . normalise == normalise
```

The editing functions of §8 only promise to leave trivia in *some* node.
Rule 2 depends on what follows an item, which an edit on the item alone
cannot see, and an edit on a container leaves what it took from a deleted
item at the end of the container, where the enclosing block may claim it.
`normalise` is what restores the canonical placement, and the checked entry
points below run it. It loosens every item (the whitespace in front of the
name becomes its indentation, the trivia after its last syntax token goes
back to the sequence), and then places that trivia as the grammar would have,
with the same function the grammar uses (§13).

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

Each example here is a golden test.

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
2. **Same parser.** `readFields` is a projection of `parseDocument`, so the
   two accept and reject the same inputs with the same error by
   construction. What is checked is that `documentFields` equals `map void`
   of `readFields`, and that the fields and warnings of `readFields'` are
   those of `Cabal-fields`.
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
6. **Token and shape invariants.** The invariants of §5, on every parsed
   document.

The test plan follows the repository's rule: test a set by enumerating it.

- **Laws 1, 2, 4 and 6** run on:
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
  - insert and delete a value line in every field, the same way;
  - delete every item, one at a time, and require `checkedRender` to succeed.

  That is a few million further parses, which is minutes, not hours. Any
  failure of the direct check is a style-inference bug.
- **Golden tests:** the examples of §11, plus one per placement rule, each
  pinning the shape of a document: which node holds which token.

Where they run: laws 1, 2, 4 and 6 are part of every `differential` check,
so `--tar`, a directory, `--fuzz` and `--fuzz-lines` all cover them;
`test/ExactSpec.hs` runs them on every golden input, including the 256 byte
cases. `differential --edits` runs laws 3 and 5 and the style checks, and
also inserts and deletes a value line in every field. The golden tests are
in `test/ExactSpec.hs`.

## Implementation in the parser

1. **The lexer reports trivia instead of skipping it.** Every place the Alex
   rules swallow whitespace, a newline or a comment line, `Latti.Fields.Lexer`
   returns a trivia token. The rules themselves do not change, and neither
   does `GRAMMAR.md`. The indentation of a line comes with the lexeme that
   reports it, because which rule fires depends on the whole run: a run
   holding a non-breaking space is always indentation, never the whitespace
   before a comment or a brace. The lexer records nothing on the side: no
   warnings, no positions, so the parser is pure.
2. **The grammar collects each node's children in order.** Each token
   consumer returns the trivia in front of its token along with it, and each
   `many` that builds a list builds it with the trivia in place. The grammar
   returns `Document Token` and nothing else. This is what SwiftSyntax's
   parser does with its raw layout; rowan's parser emits events into a
   separate builder, which exists for incremental reparse and error
   recovery, neither of which Lattice needs.
3. **Trailing trivia is placed after the fact, by the enclosing block.** The
   trivia after an item is lexed by whatever follows the item, as in the
   original, so that nothing is consumed out of turn and error positions
   stay those of `Cabal-fields`: a parse that fails later fails at the same
   place. Once a block's children are collected, `absorbAll` hands each item
   the trivia after it, as far as Rule 1 (the rest of its header line) and
   Rule 2 (the comment lines indented past its name) say it is the item's,
   innermost block first; inside a section, the trivia after the last item
   is left for the enclosing block, which sees it together with what
   follows. Absorbing in two steps is not the same as absorbing once, so the
   last item of a nested block is never absorbed early. `normalise` uses the
   same function.
4. **`readFields` projects the tree** in one walk (`Latti.Fields.Project`):
   positions from counting bytes and newlines, warnings from replaying the
   lexer's start-of-line rules over the trivia, with one subtlety: the
   original reports nothing for the trivia after the last syntax token of a
   file, because it only ever lexes that in a lookahead it then discards, so
   neither does the projection.

**Measured** (2026-10-12): see the README's "Is it faster?". On the
benchmark corpus `parseDocument` costs about 1.3 times the first
implementation's `readFields`, and `readFields`, now a projection of it,
about 1.6 times; `parseDocument` itself is 1.7 times faster than the first
implementation's, which reconstructed the trivia from positions in three
passes.

## Modules

| module | exposed | contents |
|---|---|---|
| `Latti.Fields.Syntax` | yes | `Token`, `Kind`, the tree types, `render`, the projections without positions |
| `Latti.Fields.Parser` | yes | `parseDocument`, `readFields`, `readFields'`, `ParseError`, the warning types |
| `Latti.Fields.Optics` | yes | `Container`, lenses and traversals, `over`, `set`, `toListOf` |
| `Latti.Fields.Style` | yes | `Style`, `inferStyle`, `defaultStyle`; per-container inference |
| `Latti.Fields.Edit` | yes | `NewItem`, `Placement`, item and line edits, `normalise`, `checkedRender`, `editDocument`, `newDocument` |
| `Latti.Fields.Cursor` | yes | `Cursor`, the moves and axes, `offset`, `extent`, `cursorAt`, `Path` and its evaluators, the cursor edits (§15) |
| `Latti.Fields.Placement` | no | the placement rules: Rule 2's claim, `absorbAll`, `normalise`; the line-level view of a sequence that `Edit` and `Style` share |
| `Latti.Fields.Project` | no | the projection to `[Field Position]` and the warnings |
| `Latti.Fields.Grammar` | no | the grammar, returning `Document Token`; `ParseError` |

All are `Haskell2010` with the extensions spelled out (`RankNTypes` for the
optics). `Latti.Fields.Field`, `.Position` and `.Pretty` mirror
`Cabal-fields` and are unchanged. The README's "API differences" table has a
row for the additions.

## Cursors and paths

Status: **implemented** (2026-10-12). Proposed and implemented the same
day. Decided the same day: cursors focus items only, positions are
zero-based and in document order, the predicate set is closed, and cursor
edits delegate to the container edits of §8 (below). What implementation
settled differently from the draft is in §16.

The traversals of §7 edit every match at once, which is what a traversal
means, and the edits of §8 take a container and place a new item by a
predicate. Four things fall between them:

- **One of several matches.** Names repeat, so "the second `build-depends`
  in `library`" is a legitimate target. The only way to reach it today is
  the raw `block` list.
- **Edits relative to a position.** Insert after this item, delete this
  item, without re-finding it by a predicate that might match another.
- **Keeping hold of what an edit produced.** `insertItem` returns the
  container; finding the new item again means a second lookup by name.
  rowan needs annotations and a mapping for this (`SyntaxEditor`,
  rust-analyzer); a zipper gets it for free, since the new item is the focus.
- **Offsets on demand.** The tree carries no positions, because an edit
  would make them stale (§1). A cursor computes the focus's offset from its
  context when asked, so "the item at this byte" and "the field on line n"
  are answered without storing anything. This is what `cabal-add` and the
  HLS cabal plugin work from.

A cursor is a zipper over the tree: an item in focus, and everything around
it. rowan's red tree is the same structure, and its own source describes it
as a zipper; this is the pure version. It is small here because the tree has
two kinds of container (the document, and a section with either body) and
fields are leaves.

### The model: a path selects items

If you squint, the fields format is XML without mixed content: items with
names that repeat freely, sections holding items, fields holding text, and
comments as nodes, in one document order. XPath is the query language for
that shape, and its semantics are borrowed here:

- **A step yields a sequence of items, in document order, without
  duplicates.** A step is `Cursor -> [Cursor]`; a path is their composition
  in the list monad.
- **A step is an axis, a test and predicates.** The axis says where to
  look, the test which items count, the predicates which of those to keep.
- **The traversals of §7 are this language restricted to the child axis.**
  `L.sectionsNamed "library" [] . L.fieldsNamed "build-depends"` is
  `/library/build-depends`. The same path evaluates two ways: to cursors
  (any axis) or to a traversal (child axis only; see Evaluation).

What is not borrowed: one-based positions, and the reversed counting XPath
uses on backward axes; attributes and namespaces, since section arguments
are positional; the XPath 2 type system and string functions. Section
arguments are matched as `sectionsNamed` matches them, by their projected
bytes.

### Types

```haskell
-- Latti.Fields.Cursor

-- | An item, and everything around it. Abstract.
data Cursor

-- Entering and leaving.
toCursor   :: Document Token -> Maybe Cursor   -- the first item, if there is one
fromCursor :: Cursor -> Document Token         -- zip up; the tree, edits included
focus      :: Cursor -> Item Token
indexPath  :: Cursor -> [Int]                  -- the focus's place as indices from the root

-- Moves, one step.
up, down, left, right :: Cursor -> Maybe Cursor   -- the enclosing section; the first item in the focus; the previous and next item at the same level

-- Axes. Each yields its items in document order.
self, parent, ancestor, child, descendant,
  followingSibling, precedingSibling :: Cursor -> [Cursor]

-- Offsets, in bytes of the rendered document.
offset   :: Cursor -> Int                         -- where the focus's indentation starts
extent   :: Cursor -> (Int, Int)                  -- offset, and where its last line ends
cursorAt :: Int -> Document Token -> Maybe Cursor -- the innermost item whose extent holds the byte

-- Paths.
data Path = Path [Step]
data Step = Step Axis Test [Pred]
data Axis = Child | Descendant | Parent | Ancestor | FollowingSibling | PrecedingSibling | Self
data Test
  = AnyItem                    -- *
  | AnyField                   -- field()
  | AnySection                 -- section()
  | Named FieldName            -- a field or section with this name, compared as mkName compares
  | FieldNamed FieldName       -- field(name)
  | SectionNamed FieldName     -- section(name)
data Pred
  = At Int                     -- [i]: the i-th of the step's items, zero-based, in document order
  | AtLast                     -- [last()]
  | Has Path                   -- [path]: the path, from the item, yields something
  | Args [ByteString]          -- [args = …]: a section whose projected arguments are exactly these
  | Where (Item Token -> Bool) -- the escape hatch; prints as [?]

select     :: Path -> Document Token -> [Cursor]
selectFrom :: Path -> Cursor -> [Cursor]
showPath   :: Path -> String                     -- /library/build-depends[1]
traversal  :: Path -> Maybe (forall f. Applicative f => (Item Token -> f (Item Token)) -> Document Token -> f (Document Token))
```

Internally the cursor is the focus, its left siblings reversed, its right
siblings, and a frame: the top, or a section minus its children together
with that section's own siblings and frame. Siblings are the raw children
of the container, trivia and items; a move skips the trivia, and an edit
through the cursor rebuilds the container and lets `Edit` decompose it.

The document is the context of a path's first step, and it is not an item.
So `parent` of a top-level item is empty, `ancestor` stops at top-level
items, and `Child` from the document yields the top-level items.

Why these shapes:

- **Items only.** The focus is always an item. The trivia between items is
  reachable as the gaps on either side of the focus, and every consumer so
  far wants an item. Comments are nodes in this model, as they are in XPath
  (`comment()`), so a comment focus can be added later without changing the
  shape of what exists.
- **An AST, not bare functions.** A `Path` value can be printed, which gives
  error messages their location ("no field at `/library/build-depends`"),
  can be evaluated as a traversal when that is lawful, and can be given a
  parser later if a command-line surface wants one. Bare `Cursor ->
  [Cursor]` functions compose but cannot be shown. The one function-valued
  predicate, `Where`, is the escape hatch, and prints as such.
- **Zero-based, document-order positions.** Consistent with `valueLineAt`,
  and one rule instead of XPath's two. On a backward axis `At 0` is
  therefore the first in the file and `AtLast` the nearest to the focus.
- **`cursorAt` finds the innermost item.** An item's extent is its own
  lines (Rule 1), so a blank line between two fields of a section is in
  neither field; `cursorAt` then yields the section, or `Nothing` at the
  top level. Offsets are bytes because that is what an editor hands over;
  a line and column come from the same walk `readFields` uses (§6), should
  a caller want them.

### Evaluation

`select` evaluates a path from the document, step by step, each step from
every cursor the previous one yielded, in document order and without
duplicates. A `Descendant` or `Ancestor` step from two cursors can reach
the same item twice; the duplicate is dropped, as XPath's node-set
semantics drop it.

`traversal` gives the same path as a §7 traversal, so that an edit can be
applied to every match in one pass. It is defined only for paths whose
axes, in `Has` predicates too, are all `Child`: any other axis can reach
one item from two contexts, and a traversal that visits a focus twice is
not lawful. For such paths it returns `Nothing`. As with `fieldsNamed`, a
traversal with predicates is lawful only if the update keeps the match
(§7).

The two agree where both exist:

```haskell
map focus (select p d) == L.toListOf t d    -- whenever traversal p == Just t
```

### Editing through a cursor

```haskell
insertBefore, insertAfter :: Style -> NewItem -> Cursor -> Either EditError Cursor  -- the focus moves to the new item
insertFirst,  insertLast  :: Style -> NewItem -> Cursor -> Either EditError Cursor  -- into the focused section
delete :: Cursor -> Either (Document Token) Cursor  -- the focus moves to the following sibling, else the preceding, else the parent
modify  :: (Item Token -> Item Token) -> Cursor -> Cursor
modifyM :: Functor f => (Item Token -> f (Item Token)) -> Cursor -> f Cursor
modifyField   :: Applicative f => (FieldItem Token -> f (FieldItem Token)) -> Cursor -> f Cursor      -- a section is left alone
modifySection :: Applicative f => (SectionItem Token -> f (SectionItem Token)) -> Cursor -> f Cursor  -- a field is left alone
```

**The rule: cursor edits delegate to the container edits.** Everything hard
about an edit is in §8 and §9, and it is implemented once, in `insertItem`
and `deleteItems`, which take a container. A cursor edit rebuilds the
focused item's container from its frame and siblings, applies the
container edit, and focuses the result by index. Two additions to §8 make
that possible, both small:

```haskell
data Placement = … | AtIndex Int                       -- among the container's items; clamped
deleteItemAt :: Container c => Int -> c Token -> c Token
```

Consequences:

- `insertFirst` and `insertLast` on a field fail with `NoLayout`, since a
  field has no block to lay items out in.
- `modify` and `modifyM` are for the token lenses; `modifyField` and
  `modifySection` for the line edits of §8 and `setSectionArgs`, which take
  the item at its own type: `modifyField (insertValueLine s 2 "Foo.Baz")` on
  a field focus. None of them can change how many items there are.
- `delete` returns the document when it deleted the last item, since no
  item is left to focus.
- Laws 3 and 5 of §12 hold for cursor edits because a cursor edit is a
  container edit. `checkedRender` and `editDocument` are unchanged: a caller
  zips up and checks as before.

**One edit per cursor.** A cursor holds the whole rest of the tree as its
context, so after an edit through one cursor, every other cursor from the
same `select` is stale: zipping it up gives a document without the edit.
The rule is to re-select after each edit. That is what `latti add` needs,
and what the worked example below does. XQuery Update's pending update
list, and rust-analyzer's `SyntaxEditor`, solve the general problem by
collecting edits against a snapshot and applying them at once, with
conflict rules; a cursor reduces to a path of indices from the root, which
is what such a batch would key on. Not built until something needs it.

### Worked example

Add a line to a field, creating the field if there is none, in every
`library` section, through cursors:

```haskell
addLine :: Style -> FieldName -> ByteString -> Document Token -> Either EditError (Document Token)
addLine s name line = go 0
  where
    libraries i = Path [Step Child (SectionNamed "library") [Args [], At i]]
    go i doc = case select (libraries i) doc of
      [] -> Right doc
      lib : _ -> do
        doc' <- fromCursor <$> case selectFrom (Path [Step Child (FieldNamed name) []]) lib of
          f : _ -> modifyField (insertValueLine s maxBound line) f
          [] -> insertLast s (NewField name [line]) lib
        go (i + 1) doc'
```

Compared with §11's traversal version, this chooses the first field of the
name where there are several, and re-selects between edits. The traversal
version edits every field of the name at once in one pass. Both are
correct; they mean different things.

### Laws and tests

7. **Zipping is the identity.** `fromCursor <$> toCursor d == Just d` for
   any document with an item, and `fromCursor (m c) == fromCursor c` for
   every cursor `m` reaches from `c` along any axis.
8. **Paths agree with traversals.** `map focus (select p d) == L.toListOf t
   d` whenever `traversal p == Just t`.
9. **Offsets round-trip.** `cursorAt (offset c) (fromCursor c) == Just c`
   for every item cursor `c`, and `render (fromCursor c)` sliced at
   `extent c` is `renderTokens (focus c)`.
10. **Cursor edits are container edits.** `fromCursor <$> insertAfter s n c`
    equals the document with `insertItem s (AtIndex (k + 1)) n` applied to
    the focus's container, where `k` is the focus's index among that
    container's items; likewise `insertBefore` with `k`, and `delete` with
    `deleteItemAt k`.

Where they run: laws 7, 8 and 9 on every item of every input `differential`
checks (the Hackage index, the cabal corpus, both fuzzers) and on every
golden input in `test/ExactSpec.hs`; law 10 alongside law 5 in
`differential --edits`, for every item of every container, and
`insertFirst` and `insertLast` against `First` and `Last` on every section;
golden tests in `test/ExactSpec.hs` for `showPath` and `select` on each
axis and predicate over a small nested document, for `cursorAt` at a byte
inside an item, in a gap between items, on a header line's newline, and in
the trivia at the end of a file, and for each cursor edit, including where
the focus lands.

### Prior art

| tool | what it is | what is taken |
|---|---|---|
| rowan's red tree (`cursor.rs`) | a zipper over the immutable green tree; parent pointers and offsets computed on the way down | the structure; here pure, and typed |
| XPath 1.0 | axes, node tests, predicates; a step yields a node set in document order | the semantics of a step, the axis names, positional and existence predicates |
| `xmlstarlet ed` | update, insert before, insert after, append child, delete, at every match of a path | the shape of a path-driven edit command, should `latti` grow one |
| XQuery Update Facility; rust-analyzer's `SyntaxEditor` | edits collected against a snapshot, applied at once, with conflict rules | the model for batching, deferred; `before`, `after`, `as first into`, `as last into` are the placements of §8 |
| `toml_edit`, Go `modfile`, `buildozer` | lookup by key path | not applicable: names repeat, so a path is positions or a walk |
| `zippers`, `Control.Zipper` | generic zippers over lenses | not used: no dependencies, and two container kinds make a hand-written one about a hundred lines |

### Not in this proposal

- **A string syntax for paths.** `showPath` prints; nothing parses. A
  parser is a small addition if a command-line surface wants
  `/library/build-depends[1]`, and the AST is shaped so that the two would
  correspond one to one.
- **Batched edits** (above).
- **A comment focus**, and **a cursor over value lines.** `valueLineAt` and
  the line edits already take the focused field through `modifyM`.
- **Positions as lines and columns.** Bytes are what an editor gives; the
  conversion exists in the projection (§6) and can be exposed when needed.

### Module

| module | exposed | contents |
|---|---|---|
| `Latti.Fields.Cursor` | yes | `Cursor`, the axes, `offset`, `extent`, `cursorAt`, `Path` and its evaluators, the cursor edits |

It depends on `Syntax`, `Optics` (for `Container`), `Edit` and `Style`, and
on nothing new. `Edit` gained `AtIndex` and `deleteItemAt` for it.

## Changes made while implementing

### 2026-10-12: cursors and paths

Settled while implementing §15, the same day it was drafted:

- **`AtLast`, not `Last` (§15).** `Last` is a `Placement` in `Edit`, and the
  two modules are meant to be imported together.
- **`traversal` is for `Child` alone (§15).** The draft allowed `Self` too.
  A `Self` step at the start of a path would select the document, which is
  not an item, and anywhere else it says nothing a predicate cannot; it was
  not worth a special case in the traversal. `Has` predicates are held to
  the same rule, since the traversal evaluates them without the item's
  surroundings.
- **`traversal` chooses its applicative at the call (§15).** A rank-2 type
  inside `Maybe` would need a wrapper type to unwrap at every use; the
  applicative is a type variable of `traversal` instead, which fixes it for
  the one use the result typically has.
- **The moves and `indexPath` are exported (§15).** The axes are defined by
  the moves, and callers want `right` more often than `followingSibling`.
  `indexPath` is how `select` sorts and deduplicates, and what a batch of
  edits would key on; it is also how the tests say where a focus is.
- **`modifyField` and `modifySection` (§15).** The line edits take a
  `FieldItem`, not an `Item`; the draft's example did not type-check.
- **Siblings are raw children, not gaps (§15).** The gap form needs the
  whole container to know whether a gap starts a line, and `insertItem`
  decomposes the container again anyway. Raw children keep the cursor
  simple; a move costs the trivia it skips.
- **`delete` on an item a cursor cannot reach again.** When the deleted
  item was the last in the document, no item is left to focus; the document
  comes back as the `Left`, rather than a `Maybe` that loses it.

### 2026-10-12: the parser builds the tree, and trivia are tokens

Decided before implementing: the grammar builds the lossless tree directly,
rather than reconstructing it from positions after the parse, and trivia are
tokens in the tree rather than bytes attached to tokens. The tree stays
typed. Settled while implementing:

- **Items hold their indentation (§4, §5).** The draft made nodes tight,
  with the indentation among the siblings. An edit on a section or a field
  reached through a traversal then could not know its own indentation,
  which `inferLocal` needs for an empty body and `insertValueLine` for a
  continuation line. The whitespace directly in front of the name is now the
  item's, mid-line too.
- **An item runs to the end of its last line (§4).** With tight nodes, the
  whitespace after `Extensions:     ` and the comment after `library --
  main` with nothing under it sat in the parent, after the item, and filling
  the value or the body put them after the new text. The same held for the
  spaces after a closing brace (`}   `): inserting an item after the braced
  one put them after the new item. Found by `differential --edits` on
  Hackage (happstack-data 6.0.0), hence `bracedAfter`.
- **Trailing trivia is absorbed, not consumed (§13).** The draft had the
  grammar claim Rule 2's comment lines and the rest of a header line as it
  went. The line fuzzer found that this moves error positions: a parse that
  fails after the claim reports the failure past what the original never
  consumed. `absorbAll` places the trivia after the enclosing block has
  lexed it. Found by `differential --fuzz-lines`.
- **Absorbing in two steps is not absorbing once (§13).** A first version
  absorbed the last item of a nested block inside the block and again from
  outside, and a blank line left behind by the first step cut a comment
  line from the second step's claim. The line fuzzer found it as a failure
  of law 4.
- **Nothing after the last syntax token is warned about (§6).** The
  original lexes the trivia at the end of a file only in lookaheads it
  discards, so a blank line with a non-breaking space there is not warned
  about. Found by `differential --fuzz-lines`.
- **A final comment line is claimed without a newline after it (§4).** The
  first implementation only claimed whole lines, so a commented-out last
  line of a file went to the end-of-file token. There is no such token any
  more, and the comment belongs with the block.
- **Deleting a mid-line item takes the space before its name (§8).** With
  the item's indentation its own, `} else {` loses the space with `else`,
  where the first implementation left it on the brace's line.
- **The projection is one walk (§6, §13).** A first version annotated the
  tree with offsets, rendered it to build a line map, and flattened it to
  scan the trivia: four passes, and six times the cost of the parse. One walk
  that counts bytes and lines and replays the start-of-line rules costs
  about a fifth of the parse.
- **`render` concatenates** rather than going through a `Builder`; most
  tokens are a few bytes, and the builder's per-chunk cost dominated.

### 2026-10-09: the first implementation

Each settled on 2026-10-09, while implementing the attached-trivia model.
Those that concern layout still hold.

- **Blank lines before a new item (§8).** The draft said they copy the item
  that will follow the new one. §11's first example contradicts that: the
  `if` that follows has a blank line above it, and the new field gets none.
  They now copy the nearest item of the same kind, starting with the one that
  follows, and never exceed the following item's count. The cap is also what
  makes law 5 hold: deleting the new item collapses its blank lines into the
  following item's, which only gives back the original if they were no more.
- **Where an inserted item goes among the trivia (§8),** which the draft left
  open: after what is not the following item's, before what is, and in front
  of a block's end comments. Law 5 forces both: anything else would make a
  later deletion take comments that were not the new item's.
- **Deletion drops blank lines in front of a block end, and mirrors the
  final-newline rule of insertion (§8).** Without either, deleting what was
  just inserted last would leave blank lines, or a final newline, behind.
- **`Container` has `Traversable` as a superclass (§7).** Edits walk the
  container's own tokens to decide whether the insertion point starts a line.
- **`fieldNameToken` and `sectionNameToken` (§7).** `fieldsNamed` focuses a
  `FieldItem`, not an `Item`, so renaming one needs a lens at that type.
- **`Local` and `inferLocal` are exported (§9).** They are the per-container
  half of style inference, and the tests check new items against them.
- **Non-breaking-space indentation of comments (§4).** The lexer never
  treats such a line as a comment, so Rule 2 never meets one; the golden test
  for indentation width uses tabs instead.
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
