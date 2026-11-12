{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE MultiWayIf #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

-----------------------------------------------------------------------------

-- |
-- Module      :  Latti.Fields.Lexer
-- License     :  BSD3
--
-- Portability :  portable
--
-- The cabal-file tokeniser, written directly as @flatparse@ parsers.
--
-- The combinators come from "Latti.Fields.FlatParse", a vendored
-- subset of the @flatparse@ package; see that module for why it is vendored
-- rather than depended on.
--
-- This is a transcription of the Alex specification that @Cabal-syntax@ uses
-- (@Distribution/Fields/Lexer.x@); the lexical grammar it implements is
-- specified, implementation-independently, in @GRAMMAR.md@. The transcription
-- is deliberately literal: each @lexBol*@ and @lexIn*@ function below
-- corresponds to one Alex start code, and Alex's longest-match/first-rule-wins resolution is worked out
-- by hand at each decision point (see the comments on the individual
-- functions).
--
-- Three things differ from the Alex version:
--
-- * There is no @Lex@ monad. The lexer /is/ the parser: 'lexToken' is a
--   @flatparse@ parser over the same input, so the \"token stream\" is never
--   materialised and mode switching is just a write to @flatparse@'s 'Int'
--   state. Because that state (and the input position) is threaded
--   functionally, both are restored when the parser backtracks — exactly the
--   property the original got from keeping the lexer state inside Parsec's
--   input stream.
--
-- * Nothing is skipped. Where Alex's rules swallow whitespace, a newline or a
--   comment, this lexer returns it as a trivia 'Token', so that the parser
--   can build a tree that holds every byte. The indentation of a line comes
--   with the 'LIndent' lexeme that reports it, because which rule fires
--   depends on the whole run (a run holding a non-breaking space is always
--   indentation, never the whitespace before a comment or a brace).
--
-- * The lexer records nothing on the side: no warnings, no positions. Both
--   are derived from the tree afterwards ("Latti.Fields.Project"), so the
--   parser is pure.
module Latti.Fields.Lexer
  ( -- * Lexemes
    Lexeme (..)
  , describeLexeme

    -- * Warnings
  , LexWarning (..)
  , LexWarningType (..)

    -- * The parser monad
  , P
  , initialState
  , getMode
  , setMode

    -- * Lexing
  , lexToken

    -- * Lexer modes
  , Mode (..)
  , bolOf

    -- * Debugging
  , ltest
  , lexAll
  ) where

import Control.Monad.ST (runST)
import qualified Data.ByteString as B
import Data.Foldable (traverse_)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import Data.Word (Word8)
import Latti.Fields.Bytes (byteAt)
import Latti.Fields.FlatParse
import Latti.Fields.Position (Position)
import Latti.Fields.Syntax (Kind (..), Token (..))

-------------------------------------------------------------------------------
-- Lexemes
-------------------------------------------------------------------------------

-- | What one call of 'lexToken' returns.
data Lexeme
  = -- | a token, syntax or trivia
    LToken !Token
  | -- | the indentation of a line that holds something: its width in
    -- characters (a tab or a non-breaking space counts one), and its bytes,
    -- possibly none. Emitted in the modes that start a line in a layout
    -- context; the parser decides whether the line continues the current
    -- element
    LIndent !Int !Text
  | -- | end of input
    LEOF
  | -- | unrecognised input; carries the rest of the stream
    LLexicalError !Text
  deriving (Eq, Show)

-- | A human-readable description of a lexeme, used in parse errors. Worded
-- as @Cabal-syntax@ words its tokens.
describeLexeme :: Lexeme -> String
describeLexeme l = case l of
  LToken (Token k s) -> case k of
    Name -> "symbol " ++ show (bytes s)
    ArgName -> "symbol " ++ show (bytes s)
    ArgString -> "string " ++ show (B.drop 1 (B.take (B.length (bytes s) - 1) (bytes s)))
    ArgOther -> "operator " ++ show (bytes s)
    Line -> "field content"
    Colon -> "\":\""
    OpenBrace -> "\"{\""
    CloseBrace -> "\"}\""
    Space -> "whitespace"
    Newline -> "new line"
    Comment -> "comment"
    Bom -> "byte-order mark"
  LIndent _ _ -> "new line"
  LEOF -> "end of file"
  LLexicalError is
    | T.null is -> "character in input"
    | otherwise -> "character in input " ++ show (toEnum (fromIntegral (byteAt is 0)) :: Char)
  where
    -- The messages quote the input as @Cabal-syntax@ does: as bytes.
    bytes = T.encodeUtf8

-------------------------------------------------------------------------------
-- Warnings
-------------------------------------------------------------------------------

-- | The things the lexer and parser warn about. All of them concern the fields
-- format itself; classifying and wording them for a user is left to the layer
-- above (see the README). They are derived from the parsed tree by
-- "Latti.Fields.Project".
data LexWarningType
  = -- | Encountered non breaking space
    LexWarningNBSP
  | -- | BOM at the start of the cabal file
    LexWarningBOM
  | -- | A tab in a line's indentation
    LexWarningTab
  | -- | indentation decreases
    LexInconsistentIndentation
  | -- | Brace syntax used
    LexBraces
  deriving (Eq, Ord, Show)

-- | A lexer warning: its kind and the position it occurred at.
data LexWarning
  = LexWarning
      !LexWarningType
      {-# UNPACK #-} !Position
  deriving (Eq, Ord, Show)

-------------------------------------------------------------------------------
-- The parser monad
-------------------------------------------------------------------------------

-- | The parser monad: the stateful parser of "Latti.Fields.FlatParse". The
-- 'Int' state is the current lexer 'Mode' (an Alex start code, in the
-- original); there is no reader environment.
type P s e = ParserST s () e

-- | The state a parse starts in: 'BolSection'.
initialState :: Int
initialState = fromEnum BolSection

-- | The current lexer mode.
getMode :: P s e Mode
getMode = fmap toMode get
{-# INLINE getMode #-}

-- | Switch the lexer mode.
setMode :: Mode -> P s e ()
setMode m = put (fromEnum m)
{-# INLINE setMode #-}

-------------------------------------------------------------------------------
-- Lexer modes
-------------------------------------------------------------------------------

-- | Which lexing rules are in force. One constructor per Alex start code in
-- the original except @0@, which only skips the byte-order mark.
data Mode
  = -- | start of a line, section context
    BolSection
  | -- | mid-line, section context
    InSection
  | -- | start of a line, inside a layout-style field value
    BolFieldLayout
  | -- | mid-line, inside a layout-style field value
    InFieldLayout
  | -- | start of a line, inside a brace-delimited field value
    BolFieldBraces
  | -- | mid-line, inside a brace-delimited field value
    InFieldBraces
  deriving (Bounded, Enum, Eq, Show)

-- | The mode a state word denotes. Only 'setMode' and 'initialState' ever
-- write it, so the argument is always in range; anything else falls through
-- to the last mode so that this stays total.
toMode :: Int -> Mode
toMode n
  | n >= 0 && n < fromEnum (maxBound :: Mode) = toEnum n
  | otherwise = maxBound
{-# INLINE toMode #-}

-- | The start-of-line mode of a context.
bolOf :: Mode -> Mode
bolOf m = case m of
  InSection -> BolSection
  InFieldLayout -> BolFieldLayout
  InFieldBraces -> BolFieldBraces
  _ -> m

-------------------------------------------------------------------------------
-- Bytes
--
-- Every byte the grammar names, so that no rule below is written as a bare
-- number. Alex is told @%encoding "latin1"@, which makes every byte its own
-- character, so the lexer works in 'Word8' throughout and never decodes.
-------------------------------------------------------------------------------

tab, lf, cr, space, del :: Word8
tab = 0x09
lf = 0x0A
cr = 0x0D
space = 0x20
del = 0x7F

quote, lparen, rparen, hyphen, dot, colon :: Word8
quote = 0x22
lparen = 0x28
rparen = 0x29
hyphen = 0x2D
dot = 0x2E
colon = 0x3A

lbracket, backslash, rbracket, lbrace, rbrace :: Word8
lbracket = 0x5B
backslash = 0x5C
rbracket = 0x5D
lbrace = 0x7B
rbrace = 0x7D

-- | The two bytes of a UTF-8 non-breaking space, U+00A0.
nbspLead, nbspTrail :: Word8
nbspLead = 0xC2
nbspTrail = 0xA0

-------------------------------------------------------------------------------
-- Character classes
--
-- Transcribed from the @$@-macros at the top of Lexer.x.
-------------------------------------------------------------------------------

-- | @$spacetab@
isSpaceTab :: Word8 -> Bool
isSpaceTab w = w == space || w == tab
{-# INLINE isSpaceTab #-}

-- | @$printable@ = all bytes except @$ctlchar = [\\x0-\\x1f \\x7f]@.
isPrintable :: Word8 -> Bool
isPrintable w = w >= space && w /= del
{-# INLINE isPrintable #-}

-- | @$symbol'@, spelled out byte by byte.
--
-- This one stays a @case@ on literals where the rest of the module uses the
-- names above: it is an eighteen-way membership test on the hot path of
-- 'isNameCore', and only the @case@ form compiles to a switch — a chain of
-- @w == name@ comparisons would run all eighteen for every letter of every
-- name. Each byte is commented with the character it stands for.
isSymbol' :: Word8 -> Bool
isSymbol' w = case w of
  0x21 -> True -- !
  0x23 -> True -- #
  0x24 -> True -- $
  0x25 -> True -- %
  0x26 -> True -- &
  0x2A -> True -- *
  0x2B -> True -- +
  0x2C -> True -- ,
  0x2F -> True -- /
  0x3C -> True -- <
  0x3D -> True -- =
  0x3E -> True -- >
  0x3F -> True -- ?
  0x40 -> True -- \@
  0x5C -> True -- backslash
  0x5E -> True -- ^
  0x7C -> True -- |
  0x7E -> True -- ~
  _ -> False
{-# INLINE isSymbol' #-}

-- | @$symbol = [$symbol' \\- \\.]@
isSymbol :: Word8 -> Bool
isSymbol w = w == hyphen || w == dot || isSymbol' w
{-# INLINE isSymbol #-}

-- | @$paren@
isParen :: Word8 -> Bool
isParen w = w == lparen || w == rparen || w == lbracket || w == rbracket
{-# INLINE isParen #-}

-- | @$namecore@: printable, minus space, @:@, @\"@, braces, parens and
-- @$symbol'@. Note that @-@ and @.@ /are/ name characters.
isNameCore :: Word8 -> Bool
isNameCore w =
  isPrintable w
    && w /= space
    && w /= colon
    && w /= quote
    && w /= lbrace
    && w /= rbrace
    && not (isParen w)
    && not (isSymbol' w)
{-# INLINE isNameCore #-}

-- | @$instr@: what may appear unescaped inside a quoted string.
isInStr :: Word8 -> Bool
isInStr w = isPrintable w && w /= quote
{-# INLINE isInStr #-}

-- | @$comment@
isComment :: Word8 -> Bool
isComment w = isPrintable w || w == tab
{-# INLINE isComment #-}

-- | @$field_layout'@ — first byte of a layout-style field line.
isFieldLayout1 :: Word8 -> Bool
isFieldLayout1 w = isPrintable w && w /= space
{-# INLINE isFieldLayout1 #-}

-- | @$field_layout@ — subsequent bytes of a layout-style field line.
isFieldLayout :: Word8 -> Bool
isFieldLayout w = isPrintable w || w == tab
{-# INLINE isFieldLayout #-}

-- | @$field_braces'@ — first byte of a braces-style field line.
isFieldBraces1 :: Word8 -> Bool
isFieldBraces1 w = isPrintable w && w /= space && w /= lbrace && w /= rbrace
{-# INLINE isFieldBraces1 #-}

-- | @$field_braces@ — subsequent bytes of a braces-style field line.
isFieldBraces :: Word8 -> Bool
isFieldBraces w = (isPrintable w || w == tab) && w /= lbrace && w /= rbrace
{-# INLINE isFieldBraces #-}

-------------------------------------------------------------------------------
-- Byte-level primitives
-------------------------------------------------------------------------------

-- | Peek at the next byte without consuming it.
peekByte :: P s e (Maybe Word8)
peekByte = withOption (lookahead anyWord8) (pure . Just) (pure Nothing)
{-# INLINE peekByte #-}

-- | Skip a (possibly empty) run of bytes satisfying a predicate.
skipWhileByte :: (Word8 -> Bool) -> P s e ()
skipWhileByte f = skipMany (withAnyWord8 (\w -> if f w then pure () else failed))
{-# INLINE skipWhileByte #-}

-- | Length of the (possibly empty) run of bytes satisfying a predicate,
-- without consuming it.
runLength :: (Word8 -> Bool) -> P s e Int
runLength f = do
  Pos a <- getPos
  Pos b <- lookahead (skipWhileByte f >> getPos)
  pure (a - b)
{-# INLINE runLength #-}

-- | @nl = \\n | \\r\\n | \\r@
newline :: P s e ()
newline = withAnyWord8 $ \w ->
  if
    | w == lf -> pure ()
    | w == cr -> optional_ (word8 lf)
    | otherwise -> failed
{-# INLINE newline #-}

-- | @\"--\"@
dashDash :: P s e ()
dashDash = word8 hyphen >> word8 hyphen
{-# INLINE dashDash #-}

-- | Consume @(@$spacetab@ | nbsp)*@, reporting its length in bytes and how
-- many non-breaking spaces it contained.
--
-- This is the input to @checkLeadingWhitespace@ in the original: the emitted
-- indentation is the length in /characters/, i.e. bytes minus one per NBSP.
leadingWhitespace :: P s e (Int, Int)
leadingWhitespace = go 0 0
  where
    go !n !nbsp =
      (word8 space >> go (n + 1) nbsp)
        <|> (word8 tab >> go (n + 1) nbsp)
        <|> (word8 nbspLead >> word8 nbspTrail >> go (n + 2) (nbsp + 1))
        <|> pure (n, nbsp)

-- | A token of the given kind from the bytes a parser consumes.
token :: Kind -> P s e a -> P s e Lexeme
token k p = do
  t <- textOf p
  pure (LToken (Token k t))
{-# INLINE token #-}

-- | A newline token, switching to the given mode.
newlineToken :: Mode -> P s e Lexeme
newlineToken mode = do
  t <- token Newline newline
  setMode mode
  pure t
{-# INLINE newlineToken #-}

-------------------------------------------------------------------------------
-- The lexer proper
-------------------------------------------------------------------------------

-- | Produce the next lexeme, in whichever mode the 'Int' state currently
-- selects. Equivalent to the original's @lexToken@, except that what the
-- original skipped is returned as a trivia token.
lexToken :: P s e Lexeme
lexToken =
  getMode >>= \case
    BolSection -> lexBolSection
    InSection -> lexInSection
    BolFieldLayout -> lexBolFieldLayout
    InFieldLayout -> lexInFieldLayout
    BolFieldBraces -> lexBolFieldBraces
    InFieldBraces -> lexInFieldBraces

-- | Start of a line in section context.
--
-- Alex rules, in declaration order:
--
-- > (1) @nbspspacetab* @nl        -- blank line
-- > (2) $spacetab* "--" $comment* -- comment line
-- > (3) @nbspspacetab*            -- indentation (or EOF)
-- > (4) $spacetab* "{"
-- > (5) $spacetab* "}"
--
-- Longest match decides, ties go to the earlier rule. Rules 2, 4 and 5 all
-- require the byte after the maximal @$spacetab@ run to be @-@, @{@ or @}@,
-- none of which can extend rule 3's run — so whenever one of them matches it is
-- strictly longer than rule 3, and rule 1 cannot match at all. That is why the
-- three are tested first below. Rule 1 in turn beats rule 3 by the width of the
-- newline.
--
-- The whitespace of rules 2, 4 and 5 is returned on its own, as a 'Space',
-- and the marker on the next call; at that point the run is empty and the
-- same rule fires. A brace lexed this way leaves the mode unchanged, as in
-- the original: what follows it on the line is still lexed as a line start.
lexBolSection :: P s e Lexeme
lexBolSection = do
  n <- runLength isSpaceTab
  marker <- lookahead (skip n >> markerAhead True)
  if
    | marker && n > 0 -> token Space (skip n)
    | marker ->
        branch (lookahead dashDash) (token Comment (dashDash >> skipCommentBody)) $
          branch (word8 lbrace) (pure (LToken (Token OpenBrace (T.singleton '{')))) $
            (word8 rbrace >> pure (LToken (Token CloseBrace (T.singleton '}'))))
    | otherwise -> indentOrBlank InSection

-- | Whether a comment or, if asked, a brace starts here.
markerAhead :: Bool -> P s e Bool
markerAhead braces =
  peekByte >>= \case
    Just w
      | w == hyphen -> branch (lookahead dashDash) (pure True) (pure False)
      | braces && (w == lbrace || w == rbrace) -> pure True
    _ -> pure False
{-# INLINE markerAhead #-}

-- | @$comment*@
skipCommentBody :: P s e ()
skipCommentBody = skipWhileByte isComment
{-# INLINE skipCommentBody #-}

-- | Start of a line inside a layout-style field value. As 'lexBolSection'
-- without the brace rules.
lexBolFieldLayout :: P s e Lexeme
lexBolFieldLayout = do
  n <- runLength isSpaceTab
  marker <- lookahead (skip n >> markerAhead False)
  if
    | marker && n > 0 -> token Space (skip n)
    | marker -> token Comment (dashDash >> skipCommentBody)
    | otherwise -> indentOrBlank InFieldLayout

-- | The shared tail of the two @bol@ modes that emit indentation: either this
-- line is blank (rule 1), or ends the input, or its leading whitespace is the
-- line's indentation (rule 3).
--
-- A blank line's whitespace and its newline are two tokens, returned on two
-- calls: after the whitespace the mode is unchanged, the run is then empty,
-- and rule 1 fires again on the newline alone. The same goes for whitespace
-- before the end of the input.
indentOrBlank
  :: Mode
  -- ^ mode to switch to once the indent is consumed
  -> P s e Lexeme
indentOrBlank mode = do
  start <- getPos
  (len, nbsp) <- leadingWhitespace
  branch
    (lookahead newline)
    (if len > 0 then setPos start >> token Space (skip len) else token Newline newline)
    ( branch
        eof
        (if len > 0 then setPos start >> token Space (skip len) else pure LEOF)
        ( do
            ws <- unsafeSpanToText' start len
            setMode mode
            pure (LIndent (len - nbsp) ws)
        )
    )

-- | The bytes from a position, of a given length. Consumes nothing.
unsafeSpanToText' :: Pos -> Int -> P s e Text
unsafeSpanToText' (Pos p) len = unsafeSpanToText (Span (Pos p) (Pos (p - len)))
{-# INLINE unsafeSpanToText' #-}

-- | Mid-line in section context.
--
-- Alex rules, in declaration order:
--
-- > (1) $spacetab+     -> Space
-- > (2) "--" $comment* -> Comment
-- > (3) @name          -> Name
-- > (4) @string        -> ArgString
-- > (5) @oplike        -> ArgOther
-- > (6) $paren         -> ArgOther
-- > (7) ":" (8) "{" (9) "}"
-- > (10) @nl           -> Newline
--
-- The only overlaps are: rule 2 against rules 3 and 5 (a token starting @--@:
-- every byte a name or operator could match there is also a comment byte, so
-- rule 2 is never shorter, and wins the tie by being declared first — @--@
-- always starts a comment); and rule 3 against rule 5 for a token starting with
-- @-@ or @.@, which are both name and operator characters, where the longer run
-- wins and a tie goes to the name.
--
-- A name is returned as 'Name'; the parser reclassifies it as 'ArgName' where
-- an argument is expected.
lexInSection :: P s e Lexeme
lexInSection = do
  start <- getPos
  peekByte >>= \case
    Nothing -> pure LEOF
    Just w
      | isSpaceTab w -> token Space (skipWhileByte isSpaceTab)
      | w == hyphen -> branch (lookahead dashDash) (token Comment (dashDash >> skipCommentBody)) nameOrOp
      | w == lf || w == cr -> newlineToken BolSection
      | w == colon -> token Colon (skip 1)
      | w == lbrace -> token OpenBrace (skip 1)
      | w == rbrace -> token CloseBrace (skip 1)
      | w == quote -> lexString <|> lexicalError start
      | isParen w -> token ArgOther (skip 1)
      | otherwise -> nameOrOp
  where
    nameOrOp = do
      start <- getPos
      nameLen <- runLength isNameCore
      opLen <- runLength isSymbol
      if
        | nameLen >= opLen, nameLen > 0 -> token Name (skip nameLen)
        | opLen > 0 -> token ArgOther (skip opLen)
        | otherwise -> lexicalError start

-- | @\\\" ( $instr | \\\\ $instresc )* \\\"@, quotes included in the token.
--
-- Alex takes the longest match, and the regex is ambiguous: a backslash is
-- itself an @$instr@ character, so @\\\"@ can be read either as an escaped
-- quote (the string continues) or as a plain backslash followed by the closing
-- quote. The scan below therefore always prefers the escape — the branch that
-- can still grow — while remembering, at each @\\\"@, the shorter match that
-- ends there. If the scan runs into a dead end the last such remembered end is
-- the longest valid match. That is linear, where letting the combinators
-- backtrack over each ambiguous backslash would be exponential.
lexString :: forall s e. P s e Lexeme
lexString = do
  start <- getPos
  word8 quote
  end <- spine Nothing
  t <- unsafeSpanToText (Span start end)
  setPos end
  pure (LToken (Token ArgString t))
  where
    -- 'Pos' counts backwards from the end of the input, so moving forward in
    -- the buffer means subtracting.
    fwd (Pos p) n = Pos (p - n)

    spine :: Maybe Pos -> P s e Pos
    spine fallback = do
      here <- getPos
      peekByte >>= \case
        Nothing -> stop fallback
        Just w
          | w == quote -> skip 1 >> getPos -- the closing quote
          | w == backslash ->
              lookahead (skip 1 >> peekByte) >>= \case
                Just w2
                  | isPrintable w2 -> do
                      let fallback'
                            | w2 == quote = Just (fwd here 2)
                            | otherwise = fallback
                      skip 2
                      spine fallback'
                -- Not an escape after all; the backslash is a plain $instr
                -- character and whatever follows will end the scan.
                _ -> skip 1 >> spine fallback
          | isInStr w -> skip 1 >> spine fallback
          | otherwise -> stop fallback

    stop = maybe failed pure

-- | Mid-line inside a layout-style field value: leading whitespace is a
-- 'Space', and the whole rest of the line — trailing whitespace included —
-- is one opaque 'Line'.
lexInFieldLayout :: P s e Lexeme
lexInFieldLayout = do
  start <- getPos
  peekByte >>= \case
    Nothing -> pure LEOF
    Just w
      | isSpaceTab w -> token Space (skipWhileByte isSpaceTab)
      | w == lf || w == cr -> newlineToken BolFieldLayout
      | isFieldLayout1 w -> token Line (skip 1 >> skipWhileByte isFieldLayout)
      | otherwise -> lexicalError start

-- | Start of a line inside a brace-delimited field value.
--
-- Indentation is irrelevant inside braces, so the only rules are the shared
-- blank-line and comment ones plus Alex's @()@, which matches the empty string
-- and hands straight over to 'lexInFieldBraces'. Both of the others are longer
-- than the empty match, so they are tried first — and because nothing is
-- consumed on the way out, a leading NBSP here is neither whitespace nor
-- warned about.
lexBolFieldBraces :: P s e Lexeme
lexBolFieldBraces = do
  start <- getPos
  n <- runLength isSpaceTab
  marker <- lookahead (skip n >> markerAhead False)
  if
    | marker && n > 0 -> token Space (skip n)
    | marker -> token Comment (dashDash >> skipCommentBody)
    | otherwise -> do
        (len, _) <- leadingWhitespace
        branch
          (lookahead newline)
          (if len > 0 then setPos start >> token Space (skip len) else token Newline newline)
          ( do
              setPos start
              setMode InFieldBraces
              lexInFieldBraces
          )

-- | Mid-line inside a brace-delimited field value.
lexInFieldBraces :: P s e Lexeme
lexInFieldBraces = do
  start <- getPos
  peekByte >>= \case
    Nothing -> pure LEOF
    Just w
      | isSpaceTab w -> token Space (skipWhileByte isSpaceTab)
      | w == lbrace -> token OpenBrace (skip 1)
      | w == rbrace -> token CloseBrace (skip 1)
      | w == lf || w == cr -> newlineToken BolFieldBraces
      | isFieldBraces1 w -> token Line (skip 1 >> skipWhileByte isFieldBraces)
      | otherwise -> lexicalError start

-- | No rule matched. The original discards the remaining input and reports it
-- with the token; we do the same so that the offending bytes reach the error
-- message.
lexicalError :: Pos -> P s e Lexeme
lexicalError start = do
  setPos start
  rest <- takeRest
  pure (LLexicalError rest)

-------------------------------------------------------------------------------
-- Debugging
-------------------------------------------------------------------------------

-- | Lex a 'String' from a given start mode and print every lexeme, as the
-- original's @ltest@ does. Trivia is printed too.
--
-- The mode is a 'Mode' rather than a raw Alex start code; there is no
-- equivalent of Alex's code @0@, because the byte-order mark is stripped
-- before parsing rather than lexed.
--
-- >>> ltest BolSection "foo: bar"
-- LIndent 0 ""
-- LToken (Token Name "foo")
-- LToken (Token Colon ":")
-- LToken (Token Space " ")
-- LToken (Token Name "bar")
-- LEOF
ltest :: Mode -> String -> IO ()
ltest mode s = traverse_ print (lexAll mode (T.pack s))

-- | Run the lexer over a whole input from a given start mode, for 'ltest'.
lexAll :: Mode -> Text -> [Lexeme]
lexAll mode input = runST $ do
  result <- runParserST (go id) () (fromEnum mode) input
  pure $ case result of
    OK toks _ _ -> toks
    _ -> []
  where
    go :: ([Lexeme] -> [Lexeme]) -> P s () [Lexeme]
    go acc = do
      t <- lexToken
      case t of
        LEOF -> pure (acc [t])
        LLexicalError _ -> pure (acc [t])
        _ -> go (acc . (t :))
