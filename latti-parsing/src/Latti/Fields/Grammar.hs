{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

-----------------------------------------------------------------------------

-- |
-- Module      :  Latti.Fields.Grammar
-- License     :  BSD3
--
-- Maintainer  :  cabal-devel@haskell.org
-- Portability :  portable
--
-- The grammar of cabal-style files, as @flatparse@ parsers building the
-- internal tree of "Latti.Fields.SpanTree".
--
-- This is a @flatparse@ reimplementation of @Cabal-fields@' Parsec parser. The
-- grammar is unchanged — it is reproduced in "Latti.Fields.Parser", and
-- specified in full in @GRAMMAR.md@ — and so is the shape of the code: each
-- grammar function here corresponds to the like-named function in the original.
--
-- It is an internal module because both public entry points run it:
-- 'Latti.Fields.Parser.readFields' projects the tree to fields, and
-- 'Latti.Fields.Exact.Parse.parseDocument' projects it to a lossless document.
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
module Latti.Fields.Grammar
  ( -- * Errors
    ParseError (..)

    -- * Running the grammar
  , Parsed (..)
  , parseTree
  ) where

import Control.Monad.ST (ST, runST)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.STRef (newSTRef, readSTRef)
import Latti.Fields.Field
import Latti.Fields.FlatParse
import Latti.Fields.Lexer
import Latti.Fields.LineMap (LineMap)
import Latti.Fields.Position (Position (..), showPos)
import Latti.Fields.SpanTree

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

-- | A colon, and where it is.
tokColon :: Parser s Pos
tokColon = tokenWith $ \case L pos Colon -> Just pos; _ -> Nothing

-- | An open brace: where the lexer reports it, and where it actually is.
--
-- The two differ for a brace that is the first thing on its line: the lexer
-- reports that one at the start of the line (@GRAMMAR.md@), and so does the
-- 'LexBraces' warning. Every brace is one byte, so the brace itself is the
-- byte before the position the lexer leaves off at.
tokOpenBrace :: Parser s (Pos, Pos)
tokOpenBrace = do
  reported <- tokenWith $ \case L pos OpenBrace -> Just pos; _ -> Nothing
  at <- braceBefore
  pure (reported, at)

-- | A close brace, and where it actually is (see 'tokOpenBrace').
tokCloseBrace :: Parser s Pos
tokCloseBrace = do
  tokenWith $ \case L _ CloseBrace -> Just (); _ -> Nothing
  braceBefore

-- | The position of the byte just consumed.
braceBefore :: Parser s Pos
braceBefore = do
  Pos end <- getPos
  pure (Pos (end + 1))
{-# INLINE braceBefore #-}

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
openBrace :: Parser s Pos
openBrace = do
  (reported, at) <- tokOpenBrace
  addWarning LexBraces reported
  pure at

closeBrace :: Parser s Pos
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
fieldBraces :: Name Pos -> Pos -> Parser s Elem
fieldBraces name colon = do
  open <- openBrace
  ls <- inLexerMode InFieldBraces (many fieldContent)
  close <- closeBrace
  pure (EBracedField name colon open ls close)

-- | The tail of a brace-style element list, after the opening brace: the
-- elements, then the closing brace. The optional indentation token is the one
-- the lexer emits for the line the closing brace sits on.
--
-- > bracedElements ::= elements '\n'? '}'
bracedElements :: Name Pos -> [SectionArg Pos] -> Pos -> Parser s Elem
bracedElements name args open = do
  elems <- elements 0
  optional_ tokIndent
  close <- closeBrace
  pure (EBracedSection name args open elems close)

-------------------------------------------------------------------------------
-- Cabal file grammar
--
-- The grammar is set out in "Latti.Fields.Parser" and in GRAMMAR.md.
-------------------------------------------------------------------------------

-- | Top level of a file using cabal syntax.
cabalStyleFile :: Parser s [Elem]
cabalStyleFile = do
  es <- elements 0
  eofP
  pure es

-- | Elements that live at the top level or inside a section, i.e. fields and
-- sections content.
--
-- > elements ::= element*
elements :: Int -> Parser s [Elem]
elements ilevel = many (element ilevel)

-- | An individual element, ie a field or a section. These can either use layout
-- style or braces style. For layout style then it must start on a line on its
-- own (so that we know its indentation level).
--
-- > element ::= '\n' name elementInLayoutContext
-- >           |      name elementInNonLayoutContext
element :: Int -> Parser s Elem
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
elementInLayoutContext :: Int -> Name Pos -> Parser s Elem
elementInLayoutContext ilevel name =
  (tokColon >>= fieldLayoutOrBraces ilevel name)
    <|> ( do
            args <- many sectionArg
            sectionLayoutOrBraces ilevel name args
        )

-- | An element (field or section) that is valid in a non-layout context. In a
-- non-layout context we can only have fields and sections that themselves use
-- braces style, or inline style fields.
--
-- > elementInNonLayoutContext ::= ':' FieldInlineOrBraces
-- >                             | arg* '\n'? '{' elements '\n'? '}'
elementInNonLayoutContext :: Name Pos -> Parser s Elem
elementInNonLayoutContext name =
  (tokColon >>= fieldInlineOrBraces name)
    <|> ( do
            args <- many sectionArg
            open <- expect "\"{\"" openBrace
            bracedElements name args open
        )

-- | The body of a field, using either layout style or braces style.
--
-- > fieldLayoutOrBraces ::= '\n'? '{' content '}'
-- >                       | line? ('\n' line)*
fieldLayoutOrBraces :: Int -> Name Pos -> Pos -> Parser s Elem
fieldLayoutOrBraces ilevel name colon = fieldBraces name colon <|> fieldLayout
  where
    fieldLayout = inLexerMode InFieldLayout $ do
      l <- optional fieldContent
      ls <- many (indentOfAtLeast ilevel >> expect "field content" fieldContent)
      pure $ case l of
        Nothing -> ELayoutField name colon ls
        Just l' -> ELayoutField name colon (l' : ls)

-- | The body of a section, using either layout style or braces style.
--
-- > sectionLayoutOrBraces ::= '\n'? '{' elements '\n'? '}'
-- >                         | elements
sectionLayoutOrBraces :: Int -> Name Pos -> [SectionArg Pos] -> Parser s Elem
sectionLayoutOrBraces ilevel name args =
  (openBrace >>= bracedElements name args)
    <|> (ELayoutSection name args <$> elements ilevel)

-- | The body of a field, using either inline style or braces.
--
-- > fieldInlineOrBraces ::= '\n'? '{' content '}'
-- >                       | content
fieldInlineOrBraces :: Name Pos -> Pos -> Parser s Elem
fieldInlineOrBraces name colon =
  fieldBraces name colon
    <|> (EInlineField name colon <$> inLexerMode InFieldBraces (optional fieldContent))

-- | Require that no token but end-of-file follows.
eofP :: Parser s ()
eofP = do
  pos <- getPos
  L _ t <- peeking lexToken
  case t of
    EOF -> pure ()
    _ -> err (PErr pos "end of file" (describeToken t))

-------------------------------------------------------------------------------
-- Running the grammar
-------------------------------------------------------------------------------

-- | A successful parse, before any projection.
data Parsed = Parsed
  { parsedBom :: !Bool
  -- ^ whether the input started with a byte-order mark
  , parsedInput :: !B.ByteString
  -- ^ the input without the byte-order mark: every 'Pos' in the tree counts
  -- back from the end of this
  , parsedElems :: [Elem]
  , parsedEvents :: [Event]
  -- ^ what the lexer noticed on the way, oldest first
  }

-- | Run the grammar over a whole file.
parseTree :: B.ByteString -> Either ParseError Parsed
parseTree input0 = runST run
  where
    -- The Alex lexer starts in a mode whose only job is to swallow a
    -- byte-order mark and then reset the position as if it had not been there.
    -- Dropping the BOM up front is the same thing, and keeps every offset in
    -- the parser relative to one buffer.
    hasBom = "\xef\xbb\xbf" `B.isPrefixOf` input0
    input = if hasBom then B.drop 3 input0 else input0
    len = B.length input

    run :: forall s. ST s (Either ParseError Parsed)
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
        OK elems finalState _ -> Right (Parsed hasBom input elems (eventsOf finalState raw))
