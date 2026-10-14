# Revision history for latti-parsing

## Unreleased

* The parser builds a lossless syntax tree (`EXACT.md`): `parseDocument`
  returns a typed tree in which whitespace, newlines, comments and the
  byte-order mark are tokens, children of the node that spans them, and
  which renders back byte for byte. `readFields` and `readFields'` are a
  projection of that tree: positions and warnings are read off it in one
  walk, and the lexer records nothing on the side, so the parser is pure.
  Their public API is unchanged.
* Editing (`Latti.Fields.Edit`, `.Optics`, `.Style`): fields, sections,
  value lines and section arguments are added, removed and rewritten in the
  style of the surrounding file, and every result is checked by parsing it
  again. First implemented on 2026-10-09 with trivia attached to tokens and
  the tree reconstructed from positions after the parse; rebuilt on
  2026-10-12 on the tree the parser builds, with trivia as tokens, after
  which the `Latti.Fields.Exact.*` modules became `Latti.Fields.Syntax`,
  `.Edit`, `.Optics` and `.Style`.
* The grammar moved from `Latti.Fields.Parser` to the internal
  `Latti.Fields.Grammar`.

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
