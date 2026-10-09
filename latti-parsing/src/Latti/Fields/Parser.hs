{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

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
-- specified in full in @GRAMMAR.md@ — and so is the shape of the code: each
-- grammar function here corresponds to the like-named function in the original.
--
-- The combinators come from "Latti.Fields.FlatParse", a vendored
-- subset of the @flatparse@ package; see that module for why it is vendored
-- rather than depended on.
--
-- What changed is what sits underneath. There is no token stream: the functions
-- in "Latti.Fields.Lexer" tokenise directly from the input bytes, so
-- @lexToken@ is called in place of Parsec's @uncons@ and the lexer mode is just
-- @flatparse@'s 'Int' state.
--
-- Two consequences are worth knowing about:
--
-- * @flatparse@'s '<|>' /always/ backtracks, where Parsec only backtracks an
--   alternative that has not consumed input. Every point at which the original
--   was committed by having consumed a token is therefore marked here with an
--   explicit 'expect' (a @flatparse@ @cut@). Without them the parser would be
--   more permissive than @Cabal-fields@ — an unterminated @{@ in a field value,
--   for instance, would quietly re-parse as literal field text.
--
-- * Errors are 'ParseError' values from this module, not Parsec's. Parsec is
--   not a dependency any more, so there is nothing to return; see 'ParseError'.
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

import Control.Monad.ST (ST, runST)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.STRef (newSTRef, readSTRef)
import Latti.Fields.FlatParse
import Latti.Fields.Field
import Latti.Fields.Lexer
import Latti.Fields.LineMap (LineMap)
import Latti.Fields.Position (Position (..), positionCol, showPos)

-- $setup
-- >>> :set -XOverloadedStrings
-- >>> import Data.Either (isLeft)

-------------------------------------------------------------------------------
-- Errors
-------------------------------------------------------------------------------

-- | A parse error.
--
-- @Cabal-fields@ returns Parsec's @ParseError@ here. This implementation does
-- not depend on Parsec, so it has its own: the position at which the parse got
-- stuck, what the grammar wanted there, and what it found instead. Code that
-- only rendered the error with 'show' (as @Cabal-syntax@ does) needs no change;
-- code that inspected it with @Text.Parsec.Error@ does.
data ParseError = ParseError
  { errorPosition :: !Position
  -- ^ where the parse failed
  , errorExpecting :: !String
  -- ^ what the grammar expected there
  , errorFound :: !String
  -- ^ what was actually there
  }
  deriving (Eq, Ord)

instance Show ParseError where
  show (ParseError pos expecting found) =
    showPos pos ++ ": unexpected " ++ found ++ ", expecting " ++ expecting

-- | The internal error: the same thing, but with the position still a raw
-- offset and the \"found\" part still the unconsumed input it is derived from.
-- The last two fields are lazy on purpose: 'expect' builds an error value at
-- every commit point, and all but the one that actually fires are thrown away.
data PErr = PErr !Pos String String

toParseError :: LineMap -> Int -> PErr -> ParseError
toParseError lm len (PErr pos expecting found) =
  ParseError (positionOf lm len pos) expecting found

-- | Describe the input at the point of failure, for the error message.
describeInput :: B.ByteString -> String
describeInput rest
  | B.null rest = "end of file"
  | otherwise = show (B8.unpack (B8.takeWhile (/= '\n') (B.take 20 rest)))

-------------------------------------------------------------------------------
-- Parser plumbing
-------------------------------------------------------------------------------

type Parser s = P s PErr

-- | Commit to a parser: if it fails, report the failure as an error rather than
-- letting an enclosing '<|>' try something else.
--
-- This is what re-creates Parsec's \"do not backtrack an alternative that
-- consumed input\" rule at the points where the original relied on it.
expect :: String -> Parser s a -> Parser s a
expect what p = do
  pos <- getPos
  rest <- lookahead takeRest
  p `cut` PErr pos what (describeInput rest)
{-# INLINE expect #-}

-- | Consume one token and interpret it, failing if it is not the wanted one.
tokenWith :: (LToken -> Maybe a) -> Parser s a
tokenWith f = lexToken >>= maybe failed pure . f
{-# INLINE tokenWith #-}

tokSym :: Parser s (Name Pos)
tokSym = tokenWith $ \case L pos (TokSym x) -> Just (mkName pos x); _ -> Nothing

tokIndent :: Parser s Int
tokIndent = tokenWith $ \case L _ (Indent x) -> Just x; _ -> Nothing

tokColon :: Parser s ()
tokColon = tokenWith $ \case L _ Colon -> Just (); _ -> Nothing

tokOpenBrace :: Parser s Pos
tokOpenBrace = tokenWith $ \case L pos OpenBrace -> Just pos; _ -> Nothing

tokCloseBrace :: Parser s ()
tokCloseBrace = tokenWith $ \case L _ CloseBrace -> Just (); _ -> Nothing

tokFieldLine :: Parser s (FieldLine Pos)
tokFieldLine = tokenWith $ \case L pos (TokFieldLine s) -> Just (FieldLine pos s); _ -> Nothing

sectionArg :: Parser s (SectionArg Pos)
sectionArg = tokenWith $ \case
  L pos (TokSym x) -> Just (SecArgName pos x)
  L pos (TokStr x) -> Just (SecArgStr pos x)
  L pos (TokOther x) -> Just (SecArgOther pos x)
  _ -> Nothing

fieldSecName :: Parser s (Name Pos)
fieldSecName = tokSym

fieldContent :: Parser s (FieldLine Pos)
fieldContent = tokFieldLine

-- | An open brace also records that brace syntax was used.
openBrace :: Parser s ()
openBrace = tokOpenBrace >>= addWarning LexBraces

closeBrace :: Parser s ()
closeBrace = expect "\"}\"" tokCloseBrace

-- | Consume the indentation of the next element, provided it is at least
-- @ilevel@. Unlike the original this needs no @try@: @flatparse@ restores both
-- the input position and the lexer mode when an alternative fails.
indentOfAtLeast :: Int -> Parser s Int
indentOfAtLeast ilevel = do
  j <- tokIndent
  if j >= ilevel then pure j else failed

-- | Run a parser with the lexer in a different mode, restoring 'in_section'
-- afterwards. The parser uses this — and only this — to read field values.
inLexerMode :: Mode -> Parser s a -> Parser s a
inLexerMode mode p = do
  setMode mode
  x <- p
  setMode InSection
  pure x

-- | The body of a field written in brace style, shared by the layout and the
-- inline cases: @'{' content '}'@, with the lexer in brace mode for the
-- content.
--
-- > fieldBraces ::= '{' content '}'
fieldBraces :: Name Pos -> Parser s (Field Pos)
fieldBraces name = do
  openBrace
  ls <- inLexerMode InFieldBraces (many fieldContent)
  closeBrace
  pure (Field name ls)

-- | The tail of a brace-style element list, after the opening brace: the
-- elements, then the closing brace. The optional indentation token is the one
-- the lexer emits for the line the closing brace sits on.
--
-- > bracedElements ::= elements '\n'? '}'
bracedElements :: Parser s [Field Pos]
bracedElements = do
  elems <- elements 0
  optional_ tokIndent
  closeBrace
  pure elems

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

-- | Top level of a file using cabal syntax.
cabalStyleFile :: Parser s [Field Pos]
cabalStyleFile = do
  es <- elements 0
  eofP
  pure es

-- | Elements that live at the top level or inside a section, i.e. fields and
-- sections content.
--
-- > elements ::= element*
elements :: Int -> Parser s [Field Pos]
elements ilevel = many (element ilevel)

-- | An individual element, ie a field or a section. These can either use layout
-- style or braces style. For layout style then it must start on a line on its
-- own (so that we know its indentation level).
--
-- > element ::= '\n' name elementInLayoutContext
-- >           |      name elementInNonLayoutContext
element :: Int -> Parser s (Field Pos)
element ilevel =
  ( do
      ilevel' <- indentOfAtLeast ilevel
      name <- expect "field or section name" fieldSecName
      elementInLayoutContext (ilevel' + 1) name
  )
    <|> ( do
            name <- fieldSecName
            elementInNonLayoutContext name
        )

-- | An element (field or section) that is valid in a layout context. In a
-- layout context we can have fields and sections that themselves either use
-- layout style or that use braces style.
--
-- > elementInLayoutContext ::= ':'  fieldLayoutOrBraces
-- >                          | arg* sectionLayoutOrBraces
elementInLayoutContext :: Int -> Name Pos -> Parser s (Field Pos)
elementInLayoutContext ilevel name =
  (tokColon >> fieldLayoutOrBraces ilevel name)
    <|> ( do
            args <- many sectionArg
            elems <- sectionLayoutOrBraces ilevel
            pure (Section name args elems)
        )

-- | An element (field or section) that is valid in a non-layout context. In a
-- non-layout context we can only have fields and sections that themselves use
-- braces style, or inline style fields.
--
-- > elementInNonLayoutContext ::= ':' FieldInlineOrBraces
-- >                             | arg* '\n'? '{' elements '\n'? '}'
elementInNonLayoutContext :: Name Pos -> Parser s (Field Pos)
elementInNonLayoutContext name =
  (tokColon >> fieldInlineOrBraces name)
    <|> ( do
            args <- many sectionArg
            expect "\"{\"" openBrace
            elems <- bracedElements
            pure (Section name args elems)
        )

-- | The body of a field, using either layout style or braces style.
--
-- > fieldLayoutOrBraces ::= '\n'? '{' content '}'
-- >                       | line? ('\n' line)*
fieldLayoutOrBraces :: Int -> Name Pos -> Parser s (Field Pos)
fieldLayoutOrBraces ilevel name = fieldBraces name <|> fieldLayout
  where
    fieldLayout = inLexerMode InFieldLayout $ do
      l <- optional fieldContent
      ls <- many (indentOfAtLeast ilevel >> expect "field content" fieldContent)
      pure $ case l of
        Nothing -> Field name ls
        Just l' -> Field name (l' : ls)

-- | The body of a section, using either layout style or braces style.
--
-- > sectionLayoutOrBraces ::= '\n'? '{' elements '\n'? '}'
-- >                         | elements
sectionLayoutOrBraces :: Int -> Parser s [Field Pos]
sectionLayoutOrBraces ilevel =
  (openBrace >> bracedElements)
    <|> elements ilevel

-- | The body of a field, using either inline style or braces.
--
-- > fieldInlineOrBraces ::= '\n'? '{' content '}'
-- >                       | content
fieldInlineOrBraces :: Name Pos -> Parser s (Field Pos)
fieldInlineOrBraces name =
  fieldBraces name
    <|> ( do
            ls <- inLexerMode InFieldBraces (withOption fieldContent (\l -> pure [l]) (pure []))
            pure (Field name ls)
        )

-- | Require that no token but end-of-file follows.
eofP :: Parser s ()
eofP = do
  pos <- getPos
  L _ t <- peeking lexToken
  case t of
    EOF -> pure ()
    _ -> err (PErr pos "end of file" (describeToken t))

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
readFields' input0 = runST run
  where
    -- The Alex lexer starts in a mode whose only job is to swallow a
    -- byte-order mark and then reset the position as if it had not been there.
    -- Dropping the BOM up front is the same thing, and keeps every offset in
    -- the parser relative to one buffer.
    hasBom = "\xef\xbb\xbf" `B.isPrefixOf` input0
    input = if hasBom then B.drop 3 input0 else input0
    len = B.length input

    run :: forall s. ST s (Either ParseError ([Field Position], [LexWarning]))
    run = do
      ref <- newSTRef (0, [])
      result <- runParserST cabalStyleFile (Env ref) initialState input
      raw <- readSTRef ref
      pure $ case result of
        -- An error abandons the parse, so nothing is known about which runs of
        -- whitespace were indentation; the error position may be a column out
        -- on a line indented with non-breaking spaces.
        Err e -> Left (toParseError (lineMapOf input []) len e)
        Fail -> Left (ParseError (Position 1 1) "a cabal file" (describeInput input))
        OK fields finalState _ -> Right (fields', warnings)
          where
            events = eventsOf finalState raw
            lm = lineMapOf input events
            fields' = map (fmap (positionOf lm len)) fields
            warnings =
              [LexWarning LexWarningBOM (Position 1 1) | hasBom]
                ++ [LexWarning ty (positionOf lm len p) | EWarning ty p <- events]
                ++ checkIndentation fields' []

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
