
-----------------------------------------------------------------------------

-- |
-- Module      :  Latti.Fields.Parser
-- License     :  BSD3
--
-- Maintainer  :  cabal-devel@haskell.org
-- Portability :  portable
--
-- Parse a cabal-style file into @['Field' 'Position']@.
--
-- This is a @flatparse@ reimplementation of @Cabal-fields@' Parsec parser. The
-- grammar is unchanged — it is reproduced in the @\$grammar@ section below, and
-- specified in full in @GRAMMAR.md@. The parser itself is in the internal
-- module "Latti.Fields.Grammar", which says what changed underneath; it builds
-- a tree that records every token, and 'readFields' projects that tree to
-- 'Field's. "Latti.Fields.Exact.Parse" projects the same tree to a lossless
-- document, so the two cannot disagree about what a file means.
module Latti.Fields.Parser
  ( -- * Types
    -- | The cabal-file AST, re-exported from "Latti.Fields.Field" for
    -- convenience so that reading fields needs only this one import.
    Field (..)
  , Name (..)
  , FieldLine (..)
  , SectionArg (..)

    -- * Errors
  , ParseError (..)

    -- * Warnings
    -- | The warnings 'readFields'' reports, defined alongside the lexer that
    -- produces them.
  , LexWarning (..)
  , LexWarningType (..)

    -- * Grammar and parsing
    -- $grammar

    -- ** Entry points
  , readFields
  , readFields'
  ) where

import qualified Data.ByteString as B
import Latti.Fields.Field
import Latti.Fields.Grammar
import Latti.Fields.Lexer (Event (..), LexWarning (..), LexWarningType (..), lineMapOf, positionOf)
import Latti.Fields.Position (Position (..), positionCol)
import Latti.Fields.SpanTree (toField)

-- $setup
-- >>> :set -XOverloadedStrings
-- >>> import Data.Either (isLeft)

-------------------------------------------------------------------------------
-- Cabal file grammar
-------------------------------------------------------------------------------

-- $grammar
--
-- @
-- CabalStyleFile ::= SecElems
--
-- SecElems       ::= SecElem* '\\n'?
-- SecElem        ::= '\\n' SecElemLayout | SecElemBraces
-- SecElemLayout  ::= FieldLayout | FieldBraces | SectionLayout | SectionBraces
-- SecElemBraces  ::= FieldInline | FieldBraces |                 SectionBraces
-- FieldLayout    ::= name ':' line? ('\\n' line)*
-- FieldBraces    ::= name ':' '\\n'? '{' content '}'
-- FieldInline    ::= name ':' content
-- SectionLayout  ::= name arg* SecElems
-- SectionBraces  ::= name arg* '\\n'? '{' SecElems '}'
-- @
--
-- and the same thing but left factored...
--
-- @
-- SecElems              ::= SecElem*
-- SecElem               ::= '\\n' name SecElemLayout
--                         |      name SecElemBraces
-- SecElemLayout         ::= ':'   FieldLayoutOrBraces
--                         | arg*  SectionLayoutOrBraces
-- FieldLayoutOrBraces   ::= '\\n'? '{' content '}'
--                         | line? ('\\n' line)*
-- SectionLayoutOrBraces ::= '\\n'? '{' SecElems '\\n'? '}'
--                         | SecElems
-- SecElemBraces         ::= ':' FieldInlineOrBraces
--                         | arg* '\\n'? '{' SecElems '\\n'? '}'
-- FieldInlineOrBraces   ::= '\\n'? '{' content '}'
--                         | content
-- @
--
-- Every @'\\n'? '{'@ above collapses to a single @'{'@ at the token level,
-- because the lexer emits no indentation token for a line whose first non-space
-- character is a brace. One token of lookahead therefore suffices; see
-- @GRAMMAR.md@ for the details.
-------------------------------------------------------------------------------
-- Entry points
-------------------------------------------------------------------------------

-- | Parse cabal style 'B.ByteString' into list of 'Field's, i.e. the cabal AST.
--
-- 'readFields' assumes that input 'B.ByteString' is valid UTF8, specifically it doesn't validate that file is valid UTF8.
-- Therefore bytestrings inside returned 'Field' will be invalid as UTF8 if the input were.
--
-- >>> readFields "foo: \223"
-- Right [Field (Name (Position 1 1) "foo") [FieldLine (Position 1 6) "\223"]]
--
-- A multi-line field keeps each physical line as a separate 'FieldLine':
--
-- >>> readFields "build-depends:\n    base >= 4,\n    containers\n"
-- Right [Field (Name (Position 1 1) "build-depends") [FieldLine (Position 2 5) "base >= 4,",FieldLine (Position 3 5) "containers"]]
--
-- A section with an indented child field:
--
-- >>> readFields "library\n  exposed-modules: Foo\n"
-- Right [Section (Name (Position 1 1) "library") [] [Field (Name (Position 2 3) "exposed-modules") [FieldLine (Position 2 20) "Foo"]]]
--
-- The same section in brace style; note that a braces-style field line keeps the trailing space before @}@:
--
-- >>> readFields "library { exposed-modules: Foo }\n"
-- Right [Section (Name (Position 1 1) "library") [] [Field (Name (Position 1 11) "exposed-modules") [FieldLine (Position 1 28) "Foo "]]]
--
-- __You may get weird errors on non-UTF8 input__, for example 'readFields' will fail on latin1 encoded non-breaking space:
--
-- >>> isLeft (readFields "\xa0 foo: bar")
-- True
--
-- That is rejected because parser thinks @\\xa0@ is a section name,
-- and section arguments may not contain colon.
-- If there are just latin1 non-breaking spaces, they become part of the name:
--
-- >>> readFields "\xa0\&foo: bar"
-- Right [Field (Name (Position 1 1) "\160foo") [FieldLine (Position 1 7) "bar"]]
--
-- The UTF8 non-breaking space is accepted as an indentation character (but warned about by 'readFields'').
--
-- >>> readFields' "\xc2\xa0 foo: bar"
-- Right ([Field (Name (Position 1 3) "foo") [FieldLine (Position 1 8) "bar"]],[LexWarning LexWarningNBSP (Position 1 1)])
readFields :: B.ByteString -> Either ParseError [Field Position]
readFields s = fmap fst (readFields' s)

-- | Like 'readFields' but also return lexer warnings.
readFields' :: B.ByteString -> Either ParseError ([Field Position], [LexWarning])
readFields' input = do
  Parsed hasBom input' elems events <- parseTree input
  let len = B.length input'
      lm = lineMapOf input' events
      fields = map (toField (positionOf lm len)) elems
      warnings =
        [LexWarning LexWarningBOM (Position 1 1) | hasBom]
          ++ [LexWarning ty (positionOf lm len p) | EWarning ty p <- events]
          ++ checkIndentation fields []
  pure (fields, warnings)

-- | Check (recursively) that all fields inside a block are indented the same.
--
-- We have to do this as a post-processing check.
-- As the parser uses indentOfAtLeast approach, we don't know what is the "correct"
-- indentation for following fields.
--
-- To catch during parsing we would need to parse first field/section of a section
-- and then parse the following ones (softly) requiring the exactly the same indentation.
checkIndentation :: [Field Position] -> [LexWarning] -> [LexWarning]
checkIndentation [] = id
checkIndentation (Field name _ : fs') = checkIndentation' (nameAnn name) fs'
checkIndentation (Section name _ fs : fs') = checkIndentation fs . checkIndentation' (nameAnn name) fs'

-- | We compare adjacent fields to reduce the amount of reported indentation warnings.
checkIndentation' :: Position -> [Field Position] -> [LexWarning] -> [LexWarning]
checkIndentation' _ [] = id
checkIndentation' pos (Field name _ : fs') = checkIndentation'' pos (nameAnn name) . checkIndentation' (nameAnn name) fs'
checkIndentation' pos (Section name _ fs : fs') = checkIndentation'' pos (nameAnn name) . checkIndentation fs . checkIndentation' (nameAnn name) fs'

-- | Check that positions' columns are the same.
checkIndentation'' :: Position -> Position -> [LexWarning] -> [LexWarning]
checkIndentation'' a b
  | positionCol a == positionCol b = id
  | otherwise = (LexWarning LexInconsistentIndentation b :)
