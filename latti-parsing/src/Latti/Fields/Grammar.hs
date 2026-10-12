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
-- lossless tree of "Latti.Fields.Syntax".
--
-- This is a @flatparse@ reimplementation of @Cabal-fields@' Parsec parser. The
-- grammar is unchanged — it is reproduced in "Latti.Fields.Parser", and
-- specified in full in @GRAMMAR.md@ — and so is the shape of the code: each
-- grammar function here corresponds to the like-named function in the
-- original. What each function returns is different: the tree it builds
-- holds every token, trivia included, placed by the rules of
-- "Latti.Fields.Placement" as it is built.
--
-- It is an internal module: 'Latti.Fields.Parser.parseDocument' runs it, and
-- 'Latti.Fields.Parser.readFields' projects the result.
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
  , parseDocument
  ) where

import Control.Monad.ST (runST)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Latti.Fields.FlatParse
import Latti.Fields.Lexer
import Latti.Fields.LineMap (mkLineMap, offsetToPosition)
import Latti.Fields.Placement (absorbAll, absorbInterior)
import Latti.Fields.Position (Position (..), showPos)
import Latti.Fields.Syntax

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

-- | The trivia up to the next lexeme that is not trivia, and that lexeme.
lexSyntax :: Parser s ([Token], Lexeme)
lexSyntax = go []
  where
    go acc =
      lexToken >>= \case
        LToken t | isTrivia (tokenKind t) -> go (t : acc)
        l -> pure (reverse acc, l)

-- | Consume one lexeme and interpret it, failing if it is not the wanted one.
-- The trivia in front of it comes with it.
tokenWith :: (Lexeme -> Maybe a) -> Parser s ([Token], a)
tokenWith f = do
  (ts, l) <- lexSyntax
  case f l of
    Just a -> pure (ts, a)
    Nothing -> failed
{-# INLINE tokenWith #-}

-- | A token of the given kind.
tokKind :: Kind -> Parser s ([Token], Token)
tokKind k = tokenWith $ \case LToken t | tokenKind t == k -> Just t; _ -> Nothing

-- | The indentation of the next line that holds something: the trivia in
-- front of it, its bytes as a token (none if it is empty), and its width.
tokIndent :: Parser s ([Token], [Token], Int)
tokIndent = do
  (ts, (w, ws)) <- tokenWith $ \case LIndent w ws -> Just (w, ws); _ -> Nothing
  pure (ts, [Token Space ws | not (B.null ws)], w)

tokColon :: Parser s ([Token], Token)
tokColon = tokKind Colon

-- | An open brace also records that brace syntax was used; that is derived
-- from the tree now, so this is just the token.
openBrace :: Parser s ([Token], Token)
openBrace = tokKind OpenBrace

closeBrace :: Parser s ([Token], Token)
closeBrace = expect "\"}\"" (tokKind CloseBrace)

tokFieldLine :: Parser s ([Token], Token)
tokFieldLine = tokKind Line

-- | A section argument. The lexer returns an identifier as a 'Name'; here it
-- is an argument, so it is reclassified.
sectionArg :: Parser s [Token]
sectionArg = do
  (ts, t) <- tokenWith $ \case
    LToken (Token Name x) -> Just (Token ArgName x)
    LToken t@(Token ArgString _) -> Just t
    LToken t@(Token ArgOther _) -> Just t
    _ -> Nothing
  pure (ts ++ [t])

fieldSecName :: Parser s ([Token], Token)
fieldSecName = tokKind Name

fieldContent :: Parser s ([Token], Token)
fieldContent = tokFieldLine

-- | Consume the indentation of the next element, provided it is at least
-- @ilevel@: the trivia in front of it, the indentation, and its width.
-- Unlike the original this needs no @try@: @flatparse@ restores both the
-- input position and the lexer mode when an alternative fails.
indentOfAtLeast :: Int -> Parser s ([Token], [Token], Int)
indentOfAtLeast ilevel = do
  (ts, ind, j) <- tokIndent
  if j >= ilevel then pure (ts, ind, j) else failed

-- | Run a parser with the lexer in a different mode, restoring 'InSection'
-- afterwards. The parser uses this — and only this — to read field values.
inLexerMode :: Mode -> Parser s a -> Parser s a
inLexerMode mode p = do
  setMode mode
  x <- p
  setMode InSection
  pure x

-------------------------------------------------------------------------------
-- Cabal file grammar
--
-- The grammar is set out in "Latti.Fields.Parser" and in GRAMMAR.md.
-------------------------------------------------------------------------------

-- | Top level of a file using cabal syntax: everything in it.
cabalStyleFile :: Parser s [Child Token (Item Token)]
cabalStyleFile = do
  es <- elements 0
  trailing <- eofP
  pure (absorbAll (es ++ map Trivia trailing))

-- | Elements that live at the top level or inside a section, i.e. fields and
-- sections content, with the trivia among them.
--
-- > elements ::= element*
elements :: Int -> Parser s [Child Token (Item Token)]
elements ilevel = concat <$> many (element ilevel)

-- | An individual element, ie a field or a section, with the trivia in front
-- of it. The whitespace directly in front of the name is the element's own
-- (its indentation); what comes before that is the enclosing block's. These
-- can either use layout style or braces style. For layout style then it
-- must start on a line on its own (so that we know its indentation level).
--
-- > element ::= '\n' name elementInLayoutContext
-- >           |      name elementInNonLayoutContext
element :: Int -> Parser s [Child Token (Item Token)]
element ilevel =
  ( do
      (t1, ind, ilevel') <- indentOfAtLeast ilevel
      (t2, name) <- expect "field or section name" fieldSecName
      item <- elementInLayoutContext (ilevel' + 1) (ind ++ t2) name
      pure (map Trivia t1 ++ [Node item])
  )
    <|> ( do
            (t1, name) <- fieldSecName
            let (before, ind) = span ((/= Space) . tokenKind) t1
            item <- elementInNonLayoutContext ind name
            pure (map Trivia before ++ [Node item])
        )

-- | An element (field or section) that is valid in a layout context. In a
-- layout context we can have fields and sections that themselves either use
-- layout style or that use braces style.
--
-- > elementInLayoutContext ::= ':'  fieldLayoutOrBraces
-- >                          | arg* sectionLayoutOrBraces
elementInLayoutContext :: Int -> [Token] -> Token -> Parser s (Item Token)
elementInLayoutContext ilevel ind name =
  (tokColon >>= \(bc, colon) -> fieldLayoutOrBraces ilevel ind name bc colon)
    <|> ( do
            header <- concat <$> many sectionArg
            sectionLayoutOrBraces ilevel ind name header
        )

-- | An element (field or section) that is valid in a non-layout context. In a
-- non-layout context we can only have fields and sections that themselves use
-- braces style, or inline style fields.
--
-- > elementInNonLayoutContext ::= ':' FieldInlineOrBraces
-- >                             | arg* '\n'? '{' elements '\n'? '}'
elementInNonLayoutContext :: [Token] -> Token -> Parser s (Item Token)
elementInNonLayoutContext ind name =
  (tokColon >>= \(bc, colon) -> fieldInlineOrBraces ind name bc colon)
    <|> ( do
            header <- concat <$> many sectionArg
            (t, open) <- expect "\"{\"" openBrace
            bracedElements ind name (header ++ t) open
        )

-- | The body of a field, using either layout style or braces style.
--
-- > fieldLayoutOrBraces ::= '\n'? '{' content '}'
-- >                       | line? ('\n' line)*
fieldLayoutOrBraces :: Int -> [Token] -> Token -> [Token] -> Token -> Parser s (Item Token)
fieldLayoutOrBraces ilevel ind name bc colon = fieldBraces ind name bc colon <|> fieldLayout
  where
    fieldLayout = inLexerMode InFieldLayout $ do
      first <- optional fieldContent
      rest <- many $ do
        (t1, lineInd, _) <- indentOfAtLeast ilevel
        (t2, l) <- expect "field content" fieldContent
        pure (t1 ++ lineInd ++ t2 ++ [l])
      let firstTokens = maybe [] (\(t, l) -> t ++ [l]) first
      pure (ItemField (FieldItem ind name bc colon (LayoutValue (firstTokens ++ concat rest))))

-- | The body of a section, using either layout style or braces style.
--
-- > sectionLayoutOrBraces ::= '\n'? '{' elements '\n'? '}'
-- >                         | elements
--
-- For a layout body, the header runs to the end of its line and the body
-- starts at the newline. What follows the last item, and the rest of the
-- header line of a section with nothing under it, is lexed later by the
-- enclosing block and handed back by 'absorbAll'.
sectionLayoutOrBraces :: Int -> [Token] -> Token -> [Token] -> Parser s (Item Token)
sectionLayoutOrBraces ilevel ind name header =
  (openBrace >>= \(t, open) -> bracedElements ind name (header ++ t) open)
    <|> ( do
            es <- absorbInterior <$> elements ilevel
            let (leading, rest) = span isTriviaChild es
                (sameLine, afterLine) = break isNewlineChild leading
            pure $ case rest of
              [] -> ItemSection (SectionItem ind name header (LayoutBody []))
              _ -> ItemSection (SectionItem ind name (header ++ [t | Trivia t <- sameLine]) (LayoutBody (afterLine ++ rest)))
        )
  where
    isTriviaChild Trivia {} = True
    isTriviaChild Node {} = False
    isNewlineChild (Trivia t) = tokenKind t == Newline
    isNewlineChild Node {} = False

-- | The body of a field, using either inline style or braces.
--
-- > fieldInlineOrBraces ::= '\n'? '{' content '}'
-- >                       | content
fieldInlineOrBraces :: [Token] -> Token -> [Token] -> Token -> Parser s (Item Token)
fieldInlineOrBraces ind name bc colon =
  fieldBraces ind name bc colon
    <|> ( do
            l <- inLexerMode InFieldBraces (optional fieldContent)
            pure (ItemField (FieldItem ind name bc colon (InlineValue (maybe [] (\(t, x) -> t ++ [x]) l))))
        )

-- | The body of a field written in brace style, shared by the layout and the
-- inline cases: @'{' content '}'@, with the lexer in brace mode for the
-- content.
--
-- > fieldBraces ::= '{' content '}'
fieldBraces :: [Token] -> Token -> [Token] -> Token -> Parser s (Item Token)
fieldBraces ind name bc colon = do
  (t1, open) <- openBrace
  ls <- inLexerMode InFieldBraces (many fieldContent)
  (t2, close) <- closeBrace
  pure (ItemField (FieldItem ind name bc colon (BracedValue t1 (Braced open (concatMap (\(t, l) -> t ++ [l]) ls ++ t2) close []))))

-- | The tail of a brace-style element list, after the opening brace: the
-- elements, then the closing brace. The optional indentation token is the one
-- the lexer emits for the line the closing brace sits on.
--
-- > bracedElements ::= elements '\n'? '}'
bracedElements :: [Token] -> Token -> [Token] -> Token -> Parser s (Item Token)
bracedElements ind name header open = do
  es <- elements 0
  closeInd <- optional tokIndent
  (t, close) <- closeBrace
  let before = maybe [] (\(t1, i, _) -> t1 ++ i) closeInd ++ t
  pure (ItemSection (SectionItem ind name header (BracedBody (Braced open (absorbAll (es ++ map Trivia before)) close []))))

-- | Require that no token but end-of-file follows; the trivia before it.
eofP :: Parser s [Token]
eofP = do
  pos <- getPos
  (ts, l) <- lexSyntax
  case l of
    LEOF -> pure ts
    _ -> err (PErr pos "end of file" (describeLexeme l))

-------------------------------------------------------------------------------
-- Running the grammar
-------------------------------------------------------------------------------

-- | Parse a file into a document that 'render's back to the same bytes.
parseDocument :: B.ByteString -> Either ParseError (Document Token)
parseDocument input0 = runST $ do
  result <- runParserST cabalStyleFile () initialState input
  pure $ case result of
    -- An error abandons the parse, so nothing is known about which runs of
    -- whitespace were indentation; the error position may be a column out
    -- on a line indented with non-breaking spaces.
    Err (PErr (Pos p) expecting found) ->
      Left (ParseError (offsetToPosition (mkLineMap input) (len - p)) expecting found)
    Fail -> Left (ParseError (Position 1 1) "a cabal file" (describeInput input))
    OK cs _ _ -> Right (Document (bom ++ cs))
  where
    -- The Alex lexer starts in a mode whose only job is to swallow a
    -- byte-order mark and then reset the position as if it had not been there.
    -- Dropping the BOM up front is the same thing, and keeps every offset in
    -- the parser relative to one buffer; the mark is the document's first
    -- token.
    hasBom = "\xef\xbb\xbf" `B.isPrefixOf` input0
    input = if hasBom then B.drop 3 input0 else input0
    bom = [Trivia (Token Bom (B.take 3 input0)) | hasBom]
    len = B.length input
