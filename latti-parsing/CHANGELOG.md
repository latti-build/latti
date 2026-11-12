# Revision history for latti-parsing

## Unreleased

* The parser reads `Text`, not `ByteString`: `readFields`, `readFields'` and
  `parseDocument` take one, and a token, a name, a field line and a section
  argument hold one, a slice of the input. A `Text` is UTF-8 by construction,
  so the parser cannot be given bytes that are not, where `Cabal-syntax`'s
  takes them and passes them through. `Latti.Fields.Decode` decodes a file's
  bytes and says where they stop being UTF-8; `Latti.Fields.Bytes` has the
  byte-level operations on a `Text` that offsets and columns, which still
  count bytes, are used with. `fieldLineBS` is `fieldLineText`.
* `mkName` lower-cases the letters `A` to `Z` only. `Cabal-syntax` lower-cases
  each byte read as Latin-1, which breaks a character outside ASCII apart;
  the two agree on every ASCII name.
* The parser builds a lossless syntax tree (`EXACT.md`): `parseDocument`
  returns a typed tree in which whitespace, newlines, comments and the
  byte-order mark are tokens, children of the node that spans them, and
  which renders back byte for byte. `readFields` and `readFields'` are a
  projection of that tree: positions and warnings are read off it in one
  walk, and the lexer records nothing on the side, so the parser is pure.
  Their public API is unchanged.
* New exposed modules: `Latti.Fields.Syntax` (the tree), `Latti.Fields.Edit`,
  `Latti.Fields.Optics` and `Latti.Fields.Style` (editing), and
  `Latti.Fields.Cursor` (a zipper over the tree, with XPath-style paths).
  Fields, sections, value lines and section arguments are added, removed and
  rewritten in the style of the surrounding file, and every result is checked
  by parsing it again.
* The grammar is in the internal module `Latti.Fields.Grammar`;
  `Latti.Fields.Parser` keeps the entry points.

## 0.1.0.0

* A reimplementation of the field layer of `Cabal-syntax` on top of
  `flatparse`-style parser combinators, in place of Alex and Parsec. Single
  pass, no token stream; the lexer mode lives in the parser's `Int` state and
  positions are resolved from byte offsets at the end.
* No dependency on `flatparse`: the slice of it that the lexer and parser use is
  vendored as the internal module `Latti.Fields.FlatParse`, so the parsing
  layer needs only `base` and `bytestring` and the package stays eligible to
  be a GHC boot package. That module is a narrowed transcription of
  `flatparse-0.5.4.4` (© 2021 András Kovács, MIT), hence the second licence
  file.
* Verified against the reference implementation on all 199,633 `.cabal` files in
  the Hackage index, on the cabal repository's 1327 `.cabal`/`.project` files,
  and on 700k fuzzed inputs: identical fields and identical warnings in every
  case. See `differential/`. The golden suite additionally pins one case per
  byte value, which is what caught `\+` missing from the transcription of
  Alex's `$symbol'` character class — a divergence none of the corpora reached.
* The modules are named `Latti.Fields.*` where `Cabal-syntax` has
  `Distribution.Fields.*`.
* `ParseError` is a local type rather than Parsec's; see README.md for the full
  list of API differences.
* `Latti.Fields.Lexer` is not exposed. `Cabal-syntax` exposes its counterpart,
  but nothing outside that package imports it, and exposing the lexer here would
  mean exposing the parser monad and its internals along with it.
* `Latti.Fields.Warning`, `Latti.Fields.Source` and `toPWarnings` are gone.
  `PWarning`, its classification and its provenance belong to the
  package-description layer; this package reports `LexWarning`s only.
* `Latti.Fields.LexerMonad` is gone too: `LexWarning` and `LexWarningType`
  are exported from `Latti.Fields.Parser`. The exposed modules are the
  counterparts of the four `Cabal-syntax` modules that describe the fields
  format.
* Requires `base >= 4.18`, so `Foldable1` instances need no CPP. The `@since`
  annotations inherited from `Cabal-syntax` are gone: they gave Cabal
  versions, which mean nothing for a new package.
