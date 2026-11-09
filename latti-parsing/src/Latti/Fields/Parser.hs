
-----------------------------------------------------------------------------

-- |
-- Module      :  Latti.Fields.Parser
-- License     :  BSD3
--
-- Portability :  portable
--
-- Parse a cabal-style file into @['Field' 'Position']@.
--
-- This is a @flatparse@ reimplementation of @Cabal-syntax@'s Parsec parser. The
-- grammar is unchanged — it is reproduced in the @\$grammar@ section below, and
-- specified in full in @GRAMMAR.md@. The parser itself is in the internal
-- module "Latti.Fields.Grammar", which says what changed underneath. It
-- builds the lossless tree of "Latti.Fields.Syntax", holding every byte of
-- the file; 'parseDocument' returns that tree, and 'readFields' projects it
-- to 'Field's ("Latti.Fields.Project"), so the two cannot disagree about
-- what a file means.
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
    -- | The warnings 'readFields'' reports.
  , LexWarning (..)
  , LexWarningType (..)

    -- * Grammar and parsing
    -- $grammar

    -- ** Entry points
  , readFields
  , readFields'
  , parseDocument
  ) where

import qualified Data.ByteString as B
import Latti.Fields.Field
import Latti.Fields.Grammar
import Latti.Fields.Lexer (LexWarning (..), LexWarningType (..))
import Latti.Fields.Position (Position (..))
import Latti.Fields.Project (projectFields)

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
-- FieldInline    ::= name ':' line'?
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
--                         | line'?
-- @
--
-- A @line@ is a field line lexed in layout mode, a @line'@ one lexed in
-- braces mode, and @content@ a run of @line'@. Because the braces-mode lexer
-- skips newlines and comment lines, the one @line'@ of an inline field may
-- start on a later line.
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
--
-- This is a projection of 'parseDocument': the same parse, with the trivia
-- forgotten and positions and warnings read off the tree.
readFields' :: B.ByteString -> Either ParseError ([Field Position], [LexWarning])
readFields' input = projectFields <$> parseDocument input
