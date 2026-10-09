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
-- Maintainer  :  cabal-devel@haskell.org
-- Portability :  portable
--
-- The cabal-file tokeniser, written directly as @flatparse@ parsers.
--
-- The combinators come from "Latti.Fields.FlatParse", a vendored
-- subset of the @flatparse@ package; see that module for why it is vendored
-- rather than depended on.
--
-- This is a transcription of the Alex specification that @Cabal-fields@ uses
-- (@Distribution/Fields/Lexer.x@); the lexical grammar it implements is
-- specified, implementation-independently, in @GRAMMAR.md@. The transcription
-- is deliberately literal: each @lex*@ function below corresponds to one Alex
-- start code, and Alex's longest-match/first-rule-wins resolution is worked out
-- by hand at each decision point (see the comments on the individual
-- functions).
--
-- Two things differ from the Alex version, both consequences of there being no
-- separate lexer pass any more:
--
-- * There is no @Lex@ monad. The lexer /is/ the parser: 'lexToken' is a
--   @flatparse@ parser over the same input, so the \"token stream\" is never
--   materialised and mode switching is just a write to @flatparse@'s 'Int'
--   state. Because that state (and the input position) is threaded
--   functionally, both are restored when the parser backtracks — exactly the
--   property the original got from keeping the lexer state inside Parsec's
--   input stream.
--
-- * Tokens carry a raw byte offset ('Pos') rather than a
--   'Latti.Fields.Position.Position'. Positions are recovered in one
--   pass at the end; see "Latti.Fields.LineMap" for why that is exact.
module Latti.Fields.Lexer
  ( -- * Tokens
    Token (..)
  , LToken (..)
  , describeToken

    -- * Warnings
  , LexWarning (..)
  , LexWarningType (..)

    -- * The parser monad
  , P
  , Env (..)
  , Events
  , Event (..)
  , addWarning
  , addColumnFix
  , initialState
  , getMode
  , setMode
  , eventsOf

    -- * Lexing
  , lexToken

    -- * Lexer modes
  , Mode (..)

    -- * Resolving offsets
  , lineMapOf
  , positionOf

    -- * Small combinators shared with the parser
  , peeking

    -- * Debugging
  , ltest
  ) where

import Control.Monad (when)
import Control.Monad.ST (runST)
import Data.Bits (bit, complement, shiftR, (.&.), (.|.))
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.Foldable (traverse_)
import Data.STRef (STRef, modifySTRef', newSTRef, readSTRef)
import Data.Word (Word8)
import Latti.Fields.FlatParse
import Latti.Fields.LineMap (ColumnFix (..), LineMap, mkLineMap, offsetToPosition)
import Latti.Fields.Position (Position)

-------------------------------------------------------------------------------
-- Tokens
-------------------------------------------------------------------------------

-- | Tokens of the outer cabal file structure. Field values are treated
-- opaquely.
data Token
  = -- | Haskell-like identifier, number or operator
    TokSym !B.ByteString
  | -- | String in quotes
    TokStr !B.ByteString
  | -- | Operators and parens
    TokOther !B.ByteString
  | -- | Indentation token
    Indent !Int
  | -- | Lines after @:@
    TokFieldLine !B.ByteString
  | Colon
  | OpenBrace
  | CloseBrace
  | EOF
  | -- | Unrecognised input; carries the rest of the stream
    LexicalError !B.ByteString
  deriving (Eq, Show)

-- | A 'Token' tagged with the byte offset at which it starts.
data LToken = L !Pos !Token
  deriving (Eq, Show)

-- | A human-readable description of a token, used in parse errors.
describeToken :: Token -> String
describeToken t = case t of
  TokSym s -> "symbol " ++ show s
  TokStr s -> "string " ++ show s
  TokOther s -> "operator " ++ show s
  Indent _ -> "new line"
  TokFieldLine _ -> "field content"
  Colon -> "\":\""
  OpenBrace -> "\"{\""
  CloseBrace -> "\"}\""
  EOF -> "end of file"
  LexicalError is
    | B.null is -> "character in input"
    | otherwise -> "character in input " ++ show (B8.head is)

-------------------------------------------------------------------------------
-- Warnings
-------------------------------------------------------------------------------

-- | The things the lexer and parser warn about. All of them concern the fields
-- format itself; classifying and wording them for a user is left to the layer
-- above (see the README).
data LexWarningType
  = -- | Encountered non breaking space
    LexWarningNBSP
  | -- | BOM at the start of the cabal file
    LexWarningBOM
  | -- | Leading tags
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

-- | The reader environment: somewhere to put the things the lexer notices as
-- it goes that are not part of the token stream.
newtype Env s = Env {envEvents :: STRef s Events}

-- | Events recorded so far, most recent first, paired with the length of the
-- list. See 'addWarning' for why the length is tracked.
type Events = (Int, [Event])

-- | Something the lexer noticed, with its offset not yet resolved to a
-- 'Latti.Fields.Position.Position'.
data Event
  = -- | a warning to report to the caller
    EWarning !LexWarningType !Pos
  | -- | leading whitespace that was consumed as indentation and contained
    -- non-breaking spaces: the start and end of the run, and how many. Only
    -- the parse knows which runs these are, and columns after them shift left
    -- by one per non-breaking space.
    EColumnFix !Pos !Pos !Int
  deriving (Eq, Show)

-- | The parser monad: the stateful parser of
-- "Latti.Fields.FlatParse".
--
-- The 'Int' state carries two things: the current lexer 'Mode' (an Alex start
-- code, in the original) in the low 'modeBits' bits, and the number of
-- warnings recorded so far in the rest. See 'addWarning'.
type P s e = ParserST s (Env s) e

-- | How many low bits of the 'Int' state hold the lexer 'Mode'.
modeBits :: Int
modeBits = 3

-- | Mask selecting those bits.
modeMask :: Int
modeMask = bit modeBits - 1

-- | The state a parse starts in: 'BolSection', no warnings.
initialState :: Int
initialState = fromEnum BolSection

-- | The current lexer mode.
getMode :: P s e Mode
getMode = fmap (toMode . (.&. modeMask)) get
{-# INLINE getMode #-}

-- | Switch the lexer mode, leaving the warning count alone.
setMode :: Mode -> P s e ()
setMode m = modify (\st -> (st .&. complement modeMask) .|. fromEnum m)
{-# INLINE setMode #-}

-- | Record a warning at a given offset.
--
-- Warnings do not fit in @flatparse@'s 'Int' state, so the list itself lives in
-- an 'STRef', which a backtracking parser cannot roll back. What /is/ rolled
-- back is the count in the 'Int' state — so a warning recorded by a speculative
-- branch is still logically retracted when that branch fails, and the next
-- write simply drops the entries the count says are no longer there.
--
-- That matters: @Cabal-fields@ keeps its warnings inside Parsec's input stream,
-- so they are restored along with everything else when Parsec backtracks, and
-- a warning from a token that is lexed but never consumed (the end-of-file
-- lookahead, most often) never reaches the caller. Accumulating warnings
-- unconditionally would report strictly more than the original does.
addWarning :: LexWarningType -> Pos -> P s e ()
addWarning ty pos = record (EWarning ty pos)

-- | Record that a run of leading whitespace containing non-breaking spaces was
-- consumed as indentation, so that later columns on that line can be corrected.
addColumnFix :: Pos -> Pos -> Int -> P s e ()
addColumnFix runStart runEnd nbsp = record (EColumnFix runStart runEnd nbsp)

record :: Event -> P s e ()
record e = do
  Env ref <- ask
  st <- get
  let count = st `shiftR` modeBits
  liftST $ modifySTRef' ref $ \(len, es) ->
    let !count' = count + 1
        !es' = if len > count then drop (len - count) es else es
     in (count', e : es')
  put (st + bit modeBits)

-- | The events a finished parse actually recorded, oldest first: the 'STRef'
-- may still hold entries from a branch that was later abandoned, and the final
-- count says how many of them count.
eventsOf :: Int -> Events -> [Event]
eventsOf finalState (len, es) = reverse (drop (len - count) es)
  where
    count = finalState `shiftR` modeBits

-------------------------------------------------------------------------------
-- Resolving offsets
--
-- A 'Pos' counts backwards from the end of the input; everything downstream
-- counts forwards from the start. These three are the only places that
-- conversion happens.
-------------------------------------------------------------------------------

-- | The offset from the start of an input of the given length.
offsetOf :: Int -> Pos -> Int
offsetOf len (Pos p) = len - p
{-# INLINE offsetOf #-}

-- | Index the lines of an input, applying the column corrections that a parse
-- over it recorded.
lineMapOf :: B.ByteString -> [Event] -> LineMap
lineMapOf input events =
  mkLineMap input [ColumnFix (off a) (off b) n | EColumnFix a b n <- events]
  where
    off = offsetOf (B.length input)

-- | Resolve a 'Pos' in an input of the given length to a source position.
positionOf :: LineMap -> Int -> Pos -> Position
positionOf lm len p = offsetToPosition lm (offsetOf len p)
{-# INLINE positionOf #-}

-------------------------------------------------------------------------------
-- Lexer modes
-------------------------------------------------------------------------------

-- | Which lexing rules are in force. One constructor per Alex start code in
-- the original, in the same order; the value lives in the low 'modeBits' bits
-- of the parser's 'Int' state.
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

-- | The mode a masked state word denotes. Only 'setMode' and 'initialState'
-- ever write those bits, so the argument is always in range; the two unused
-- bit patterns fall through to the last mode so that this stays total.
toMode :: Int -> Mode
toMode n
  | n < fromEnum (maxBound :: Mode) = toEnum n
  | otherwise = maxBound
{-# INLINE toMode #-}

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

-- | Run a parser, then undo everything it did.
--
-- @flatparse@'s 'lookahead' rewinds the input position but keeps the 'Int'
-- state, which for us would leak both the lexer mode and — worse — the warning
-- count out of a speculative lex.
peeking :: P s e a -> P s e a
peeking p = do
  st <- get
  x <- lookahead p
  put st
  pure x
{-# INLINE peeking #-}

-- | @nl = \\n | \\r\\n | \\r@
newline :: P s e ()
newline = withAnyWord8 $ \w ->
  if
    | w == lf -> pure ()
    | w == cr -> optional_ (word8 lf)
    | otherwise -> failed
{-# INLINE newline #-}

-- | @$spacetab*@
skipSpaceTab :: P s e ()
skipSpaceTab = skipWhileByte isSpaceTab
{-# INLINE skipSpaceTab #-}

-- | The rest of a comment: @$comment*@, stopping before the newline.
skipCommentBody :: P s e ()
skipCommentBody = skipWhileByte isComment
{-# INLINE skipCommentBody #-}

-- | @\"--\"@
dashDash :: P s e ()
dashDash = word8 hyphen >> word8 hyphen
{-# INLINE dashDash #-}

-- | Consume @(@$spacetab@ | nbsp)*@, reporting its length in bytes, how many
-- non-breaking spaces it contained, and whether it contained a tab.
--
-- This is the input to @checkLeadingWhitespace@ in the original: the emitted
-- indentation is the length in /characters/, i.e. bytes minus one per NBSP.
leadingWhitespace :: P s e (Int, Int, Bool)
leadingWhitespace = go 0 0 False
  where
    go !n !nbsp !hasTab =
      (word8 space >> go (n + 1) nbsp hasTab)
        <|> (word8 tab >> go (n + 1) nbsp True)
        <|> (word8 nbspLead >> word8 nbspTrail >> go (n + 2) (nbsp + 1) hasTab)
        <|> pure (n, nbsp, hasTab)

-------------------------------------------------------------------------------
-- The lexer proper
-------------------------------------------------------------------------------

-- | Produce the next token, in whichever mode the 'Int' state currently
-- selects. Equivalent to the original's @lexToken@.
lexToken :: P s e LToken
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
lexBolSection :: P s e LToken
lexBolSection = loop
  where
    -- Note: a brace is reported at the /start of the line/, not at the brace,
    -- because Alex's token position is the start of the match. Note also that
    -- neither brace leaves this mode.
    loop = do
      start <- getPos
      skipSpaceTab
      branch dashDash (skipCommentBody >> loop) $
        branch (word8 lbrace) (pure (L start OpenBrace)) $
          branch (word8 rbrace) (pure (L start CloseBrace)) $
            setPos start >> indentOrBlank start InSection loop

-- | Start of a line inside a layout-style field value. As 'lexBolSection'
-- without the brace rules.
lexBolFieldLayout :: P s e LToken
lexBolFieldLayout = loop
  where
    loop = do
      start <- getPos
      skipSpaceTab
      branch dashDash (skipCommentBody >> loop) $
        setPos start >> indentOrBlank start InFieldLayout loop

-- | The shared tail of the two @bol@ modes that emit indentation: either this
-- line is blank (rule 1) and we go round again, or its leading whitespace is
-- the line's indentation (rule 3).
indentOrBlank
  :: Pos
  -- ^ start of the line
  -> Mode
  -- ^ mode to switch to once the indent is consumed
  -> P s e LToken
  -- ^ what to do with the next line, if this one is blank
  -> P s e LToken
indentOrBlank start mode continue = do
  (len, nbsp, hasTab) <- leadingWhitespace
  runEnd <- getPos
  branch
    newline
    ( do
        -- checkWhitespace: a blank line is not indentation, so no tab warning,
        -- and no column correction either — the position moves to the next line.
        when (nbsp > 0) $ addWarning LexWarningNBSP start
        continue
    )
    ( do
        -- checkLeadingWhitespace: tab first, then NBSP, both at the line start,
        -- and both even when this turns out to be the end of the input.
        when hasTab $ addWarning LexWarningTab start
        when (nbsp > 0) $ do
          addWarning LexWarningNBSP start
          addColumnFix start runEnd nbsp
        branch eof (pure (L start EOF)) $ do
          setMode mode
          pure (L start (Indent (len - nbsp)))
    )

-- | Mid-line in section context.
--
-- Alex rules, in declaration order:
--
-- > (1) $spacetab+     -- skipped
-- > (2) "--" $comment* -- skipped
-- > (3) @name          -> TokSym
-- > (4) @string        -> TokStr
-- > (5) @oplike        -> TokOther
-- > (6) $paren         -> TokOther
-- > (7) ":" (8) "{" (9) "}"
-- > (10) @nl
--
-- The only overlaps are: rule 2 against rules 3 and 5 (a token starting @--@:
-- every byte a name or operator could match there is also a comment byte, so
-- rule 2 is never shorter, and wins the tie by being declared first — @--@
-- always starts a comment); and rule 3 against rule 5 for a token starting with
-- @-@ or @.@, which are both name and operator characters, where the longer run
-- wins and a tie goes to the name.
lexInSection :: P s e LToken
lexInSection = loop
  where
    loop = do
      skipSpaceTab
      start <- getPos
      peekByte >>= \case
        Nothing -> pure (L start EOF)
        Just w
          | w == hyphen -> branch dashDash (skipCommentBody >> loop) (nameOrOp start)
          | w == lf || w == cr ->
              newline >> setMode BolSection >> lexBolSection
          | w == colon -> skip 1 >> pure (L start Colon)
          | w == lbrace -> skip 1 >> pure (L start OpenBrace)
          | w == rbrace -> skip 1 >> pure (L start CloseBrace)
          | w == quote -> lexString start <|> lexicalError start
          | isParen w -> do
              bs <- byteStringOf (skip 1)
              pure (L start (TokOther bs))
          | otherwise -> nameOrOp start

    nameOrOp start = do
      nameLen <- runLength isNameCore
      opLen <- runLength isSymbol
      if
        | nameLen >= opLen, nameLen > 0 -> do
            bs <- byteStringOf (skip nameLen)
            pure (L start (TokSym bs))
        | opLen > 0 -> do
            bs <- byteStringOf (skip opLen)
            pure (L start (TokOther bs))
        | otherwise -> lexicalError start

-- | @\\\" ( $instr | \\\\ $instresc )* \\\"@, returning the bytes between the
-- quotes.
--
-- Alex takes the longest match, and the regex is ambiguous: a backslash is
-- itself an @$instr@ character, so @\\\"@ can be read either as an escaped
-- quote (the string continues) or as a plain backslash followed by the closing
-- quote. The scan below therefore always prefers the escape — the branch that
-- can still grow — while remembering, at each @\\\"@, the shorter match that
-- ends there. If the scan runs into a dead end the last such remembered end is
-- the longest valid match. That is linear, where letting the combinators
-- backtrack over each ambiguous backslash would be exponential.
lexString :: forall s e. Pos -> P s e LToken
lexString start = do
  word8 quote
  contentStart <- getPos
  end <- spine Nothing
  bs <- unsafeSpanToByteString (Span contentStart (back end 1))
  setPos end
  pure (L start (TokStr bs))
  where
    -- 'Pos' counts backwards from the end of the input, so moving forward in
    -- the buffer means subtracting.
    fwd (Pos p) n = Pos (p - n)
    back (Pos p) n = Pos (p + n)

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

-- | Mid-line inside a layout-style field value: leading whitespace is dropped
-- and the whole rest of the line — trailing whitespace included — is one
-- opaque token.
lexInFieldLayout :: P s e LToken
lexInFieldLayout = do
  skipSpaceTab
  start <- getPos
  peekByte >>= \case
    Nothing -> pure (L start EOF)
    Just w
      | w == lf || w == cr ->
          newline >> setMode BolFieldLayout >> lexBolFieldLayout
      | isFieldLayout1 w -> do
          bs <- byteStringOf (skip 1 >> skipWhileByte isFieldLayout)
          pure (L start (TokFieldLine bs))
      | otherwise -> lexicalError start

-- | Start of a line inside a brace-delimited field value.
--
-- Indentation is irrelevant inside braces, so the only rules are the shared
-- blank-line and comment ones plus Alex's @()@, which matches the empty string
-- and hands straight over to 'lexInFieldBraces'. Both of the others are longer
-- than the empty match, so they are tried first — and because nothing is
-- consumed on the way out, a leading NBSP here is neither whitespace nor
-- warned about.
lexBolFieldBraces :: P s e LToken
lexBolFieldBraces = loop
  where
    loop = do
      start <- getPos
      skipSpaceTab
      branch dashDash (skipCommentBody >> loop) $ do
        setPos start
        (_, nbsp, _) <- leadingWhitespace
        branch
          newline
          ( do
              when (nbsp > 0) $ addWarning LexWarningNBSP start
              loop
          )
          ( do
              setPos start
              setMode InFieldBraces
              lexInFieldBraces
          )

-- | Mid-line inside a brace-delimited field value.
lexInFieldBraces :: P s e LToken
lexInFieldBraces = do
  skipSpaceTab
  start <- getPos
  peekByte >>= \case
    Nothing -> pure (L start EOF)
    Just w
      | w == lbrace -> skip 1 >> pure (L start OpenBrace)
      | w == rbrace -> skip 1 >> pure (L start CloseBrace)
      | w == lf || w == cr ->
          newline >> setMode BolFieldBraces >> lexBolFieldBraces
      | isFieldBraces1 w -> do
          bs <- byteStringOf (skip 1 >> skipWhileByte isFieldBraces)
          pure (L start (TokFieldLine bs))
      | otherwise -> lexicalError start

-- | No rule matched. The original discards the remaining input and reports it
-- with the token; we do the same so that the offending bytes reach the error
-- message.
lexicalError :: Pos -> P s e LToken
lexicalError start = do
  rest <- takeRest
  pure (L start (LexicalError rest))

-------------------------------------------------------------------------------
-- Debugging
-------------------------------------------------------------------------------

-- | Lex a 'String' from a given start mode and print the warnings followed by
-- every token, as the original's @ltest@ does.
--
-- The mode is a 'Mode' rather than a raw Alex start code; there is no
-- equivalent of Alex's code @0@, because the byte-order mark is stripped
-- before parsing rather than lexed.
--
-- >>> ltest BolSection "foo: bar"
-- L (Position 1 1) (Indent 0)
-- L (Position 1 1) (TokSym "foo")
-- L (Position 1 4) Colon
-- L (Position 1 6) (TokSym "bar")
-- L (Position 1 9) EOF
ltest :: Mode -> String -> IO ()
ltest mode s = do
  let (warnings, tokens) = lexAll mode (B8.pack s)
  traverse_ print warnings
  traverse_ (\(pos, t) -> putStrLn ("L (" ++ show pos ++ ") " ++ showsPrec 11 t "")) tokens

-- | Run the lexer over a whole input from a given start mode, resolving offsets
-- to positions. Exposed for 'ltest' and for testing the lexer on its own.
lexAll :: Mode -> B.ByteString -> ([LexWarning], [(Position, Token)])
lexAll mode input = runST $ do
  ref <- newSTRef (0, [])
  result <- runParserST (go id) (Env ref) (fromEnum mode) input
  raw <- readSTRef ref
  pure $ case result of
    OK toks finalState _ -> (map toWarning warnings', map toTok toks)
      where
        events = eventsOf finalState raw
        warnings' = [(ty, p) | EWarning ty p <- events]
        lm = lineMapOf input events
        toWarning (ty, p) = LexWarning ty (positionOf lm len p)
        toTok (L p t) = (positionOf lm len p, t)
    _ -> ([], [])
  where
    len = B.length input

    go :: ([LToken] -> [LToken]) -> P s () [LToken]
    go acc = do
      t@(L _ tk) <- lexToken
      case tk of
        EOF -> pure (acc [t])
        _ -> go (acc . (t :))
