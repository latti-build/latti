{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE MultiWayIf #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Fields.Lexer
-- License     :  BSD3
--
-- Maintainer  :  cabal-devel@haskell.org
-- Portability :  portable
--
-- The cabal-file tokeniser, written directly as @flatparse@ parsers.
--
-- The combinators come from "Distribution.Fields.FlatParse", a vendored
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
--   'Distribution.Fields.Position.Position'. Positions are recovered in one
--   pass at the end; see "Distribution.Fields.LineMap" for why that is exact.
module Distribution.Fields.Lexer
  ( -- * Tokens
    Token (..)
  , LToken (..)
  , describeToken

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
  , bol_section
  , in_section
  , bol_field_layout
  , in_field_layout
  , bol_field_braces
  , in_field_braces

    -- * Small combinators shared with the parser
  , peeking

    -- * Debugging
  , ltest
  ) where

import Control.Monad (when)
import Control.Monad.ST (runST)
import Data.Bits (complement, shiftR, (.&.), (.|.))
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.STRef (STRef, modifySTRef')
import Data.Word (Word8)
import Data.Foldable (traverse_)
import Data.STRef (newSTRef, readSTRef)
import Distribution.Fields.FlatParse
import Distribution.Fields.LexerMonad (LexWarning (..), LexWarningType (..))
import Distribution.Fields.LineMap (ColumnFix (..), mkLineMap, offsetToPosition)
import Distribution.Fields.Position (Position)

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
-- The parser monad
-------------------------------------------------------------------------------

-- | The reader environment: somewhere to put the things the lexer notices as
-- it goes that are not part of the token stream.
newtype Env s = Env {envEvents :: STRef s Events}

-- | Events recorded so far, most recent first, paired with the length of the
-- list. See 'addWarning' for why the length is tracked.
type Events = (Int, [Event])

-- | Something the lexer noticed, with its offset not yet resolved to a
-- 'Distribution.Fields.Position.Position'.
data Event
  = -- | a warning to report to the caller
    EWarning !LexWarningType !Pos
  | -- | leading whitespace that was consumed as indentation and contained
    -- non-breaking spaces: the start and end of the run, and how many. Only
    -- the parse knows which runs these are, and columns after them shift left
    -- by one per non-breaking space.
    EColumnFix !Pos !Pos !Int
  deriving (Eq, Show)

-- | The parser monad: @flatparse@'s stateful parser.
--
-- The 'Int' state carries two things: the current lexer mode (an Alex start
-- code, in the original) in the low three bits, and the number of warnings
-- recorded so far in the rest. See 'addWarning'.
type P s e = ParserST s (Env s) e

-- | The state a parse starts in: 'bol_section', no warnings.
initialState :: Int
initialState = bol_section

-- | The current lexer mode.
getMode :: P s e Int
getMode = fmap (.&. 7) get
{-# INLINE getMode #-}

-- | Switch the lexer mode, leaving the warning count alone.
setMode :: Int -> P s e ()
setMode m = modify (\st -> (st .&. complement 7) .|. m)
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
  let count = st `shiftR` 3
  liftST $ modifySTRef' ref $ \(len, es) ->
    let es' = if len > count then drop (len - count) es else es
     in (count + 1, e : es')
  put (st + 8)

-- | The events a finished parse actually recorded, oldest first: the 'STRef'
-- may still hold entries from a branch that was later abandoned, and the final
-- count says how many of them count.
eventsOf :: Int -> Events -> [Event]
eventsOf finalState (len, es) = reverse (drop (len - count) es)
  where
    count = finalState `shiftR` 3

-------------------------------------------------------------------------------
-- Lexer modes
-------------------------------------------------------------------------------

-- | Start of a line, section context.
bol_section :: Int
bol_section = 1

-- | Mid-line, section context.
in_section :: Int
in_section = 2

-- | Start of a line, inside a layout-style field value.
bol_field_layout :: Int
bol_field_layout = 3

-- | Mid-line, inside a layout-style field value.
in_field_layout :: Int
in_field_layout = 4

-- | Start of a line, inside a brace-delimited field value.
bol_field_braces :: Int
bol_field_braces = 5

-- | Mid-line, inside a brace-delimited field value.
in_field_braces :: Int
in_field_braces = 6

-------------------------------------------------------------------------------
-- Character classes
--
-- Transcribed from the @$@-macros at the top of Lexer.x. Alex is told
-- @%encoding "latin1"@, which makes every byte its own character, so these are
-- predicates on bytes.
-------------------------------------------------------------------------------

-- | @$spacetab@
isSpaceTab :: Word8 -> Bool
isSpaceTab w = w == 0x20 || w == 0x09
{-# INLINE isSpaceTab #-}

-- | @$printable@ = all bytes except @$ctlchar = [\\x0-\\x1f \\x7f]@.
isPrintable :: Word8 -> Bool
isPrintable w = w >= 0x20 && w /= 0x7F
{-# INLINE isPrintable #-}

-- | @$symbol'@
isSymbol' :: Word8 -> Bool
isSymbol' w = case w of
  0x21 -> True -- !
  0x23 -> True -- #
  0x24 -> True -- $
  0x25 -> True -- %
  0x26 -> True -- &
  0x2A -> True -- *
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
isSymbol w = w == 0x2D || w == 0x2E || isSymbol' w
{-# INLINE isSymbol #-}

-- | @$paren@
isParen :: Word8 -> Bool
isParen w = w == 0x28 || w == 0x29 || w == 0x5B || w == 0x5D
{-# INLINE isParen #-}

-- | @$namecore@: printable, minus space, @:@, @\"@, braces, parens and
-- @$symbol'@. Note that @-@ and @.@ /are/ name characters.
isNameCore :: Word8 -> Bool
isNameCore w =
  isPrintable w
    && w /= 0x20
    && w /= 0x3A
    && w /= 0x22
    && w /= 0x7B
    && w /= 0x7D
    && not (isParen w)
    && not (isSymbol' w)
{-# INLINE isNameCore #-}

-- | @$instr@: what may appear unescaped inside a quoted string.
isInStr :: Word8 -> Bool
isInStr w = isPrintable w && w /= 0x22
{-# INLINE isInStr #-}

-- | @$comment@
isComment :: Word8 -> Bool
isComment w = isPrintable w || w == 0x09
{-# INLINE isComment #-}

-- | @$field_layout'@ — first byte of a layout-style field line.
isFieldLayout1 :: Word8 -> Bool
isFieldLayout1 w = isPrintable w && w /= 0x20
{-# INLINE isFieldLayout1 #-}

-- | @$field_layout@ — subsequent bytes of a layout-style field line.
isFieldLayout :: Word8 -> Bool
isFieldLayout w = isPrintable w || w == 0x09
{-# INLINE isFieldLayout #-}

-- | @$field_braces'@ — first byte of a braces-style field line.
isFieldBraces1 :: Word8 -> Bool
isFieldBraces1 w = isPrintable w && w /= 0x20 && w /= 0x7B && w /= 0x7D
{-# INLINE isFieldBraces1 #-}

-- | @$field_braces@ — subsequent bytes of a braces-style field line.
isFieldBraces :: Word8 -> Bool
isFieldBraces w = (isPrintable w || w == 0x09) && w /= 0x7B && w /= 0x7D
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

-- | Did the parser succeed? Consumes its input if so.
optionBool :: P s e a -> P s e Bool
optionBool p = (True <$ p) <|> pure False
{-# INLINE optionBool #-}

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

-- | Would the parser succeed here? Consumes nothing.
peekBool :: P s e a -> P s e Bool
peekBool p = (True <$ lookahead p) <|> pure False
{-# INLINE peekBool #-}

-- | @nl = \\n | \\r\\n | \\r@
newline :: P s e ()
newline = withAnyWord8 $ \case
  0x0A -> pure ()
  0x0D -> optional_ (word8 0x0A)
  _ -> failed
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
dashDash = word8 0x2D >> word8 0x2D
{-# INLINE dashDash #-}

-- | Consume @(@$spacetab@ | nbsp)*@, reporting its length in bytes, how many
-- non-breaking spaces it contained, and whether it contained a tab.
--
-- This is the input to @checkLeadingWhitespace@ in the original: the emitted
-- indentation is the length in /characters/, i.e. bytes minus one per NBSP.
leadingWhitespace :: P s e (Int, Int, Bool)
leadingWhitespace = go 0 0 False
  where
    go !n !nbsp !tab =
      (word8 0x20 >> go (n + 1) nbsp tab)
        <|> (word8 0x09 >> go (n + 1) nbsp True)
        <|> (word8 0xC2 >> word8 0xA0 >> go (n + 2) (nbsp + 1) tab)
        <|> pure (n, nbsp, tab)

-------------------------------------------------------------------------------
-- The lexer proper
-------------------------------------------------------------------------------

-- | Produce the next token, in whichever mode the 'Int' state currently
-- selects. Equivalent to the original's @lexToken@.
lexToken :: P s e LToken
lexToken =
  getMode >>= \case
    1 -> lexBolSection
    2 -> lexInSection
    3 -> lexBolFieldLayout
    4 -> lexInFieldLayout
    5 -> lexBolFieldBraces
    _ -> lexInFieldBraces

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
    loop = do
      start <- getPos
      skipSpaceTab
      isCmt <- optionBool dashDash
      if isCmt
        then skipCommentBody >> loop
        else do
          -- Note: a brace here is reported at the /start of the line/, not at
          -- the brace, because Alex's token position is the start of the match.
          -- Note also that neither brace leaves this mode.
          isOpen <- optionBool (word8 0x7B)
          if isOpen
            then pure (L start OpenBrace)
            else do
              isClose <- optionBool (word8 0x7D)
              if isClose
                then pure (L start CloseBrace)
                else setPos start >> indentOrBlank start in_section loop

-- | Start of a line inside a layout-style field value. As 'lexBolSection'
-- without the brace rules.
lexBolFieldLayout :: P s e LToken
lexBolFieldLayout = loop
  where
    loop = do
      start <- getPos
      skipSpaceTab
      isCmt <- optionBool dashDash
      if isCmt
        then skipCommentBody >> loop
        else setPos start >> indentOrBlank start in_field_layout loop

-- | The shared tail of the two @bol@ modes that emit indentation: either this
-- line is blank (rule 1) and we go round again, or its leading whitespace is
-- the line's indentation (rule 3).
indentOrBlank
  :: Pos
  -- ^ start of the line
  -> Int
  -- ^ mode to switch to once the indent is consumed
  -> P s e LToken
  -- ^ what to do with the next line, if this one is blank
  -> P s e LToken
indentOrBlank start mode continue = do
  (len, nbsp, tab) <- leadingWhitespace
  runEnd <- getPos
  isBlank <- peekBool newline
  if isBlank
    then do
      -- checkWhitespace: a blank line is not indentation, so no tab warning,
      -- and no column correction either — the position moves to the next line.
      when (nbsp > 0) $ addWarning LexWarningNBSP start
      newline
      continue
    else do
      -- checkLeadingWhitespace: tab first, then NBSP, both at the line start,
      -- and both even when this turns out to be the end of the input.
      when tab $ addWarning LexWarningTab start
      when (nbsp > 0) $ do
        addWarning LexWarningNBSP start
        addColumnFix start runEnd nbsp
      atEof <- peekBool eof
      if atEof
        then pure (L start EOF)
        else do
          setMode mode
          pure (L start (Indent (len - nbsp)))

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
          | w == 0x2D -> do
              isCmt <- optionBool dashDash
              if isCmt then skipCommentBody >> loop else nameOrOp start
          | w == 0x0A || w == 0x0D ->
              newline >> setMode bol_section >> lexBolSection
          | w == 0x3A -> skip 1 >> pure (L start Colon)
          | w == 0x7B -> skip 1 >> pure (L start OpenBrace)
          | w == 0x7D -> skip 1 >> pure (L start CloseBrace)
          | w == 0x22 -> lexString start <|> lexicalError start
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
  word8 0x22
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
          | w == 0x22 -> skip 1 >> getPos -- the closing quote
          | w == 0x5C ->
              lookahead (skip 1 >> peekByte) >>= \case
                Just w2
                  | isPrintable w2 -> do
                      let fallback'
                            | w2 == 0x22 = Just (fwd here 2)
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
      | w == 0x0A || w == 0x0D ->
          newline >> setMode bol_field_layout >> lexBolFieldLayout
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
      isCmt <- optionBool dashDash
      if isCmt
        then skipCommentBody >> loop
        else do
          setPos start
          (_, nbsp, _) <- leadingWhitespace
          isBlank <- peekBool newline
          if isBlank
            then do
              when (nbsp > 0) $ addWarning LexWarningNBSP start
              newline
              loop
            else do
              setPos start
              setMode in_field_braces
              lexInFieldBraces

-- | Mid-line inside a brace-delimited field value.
lexInFieldBraces :: P s e LToken
lexInFieldBraces = do
  skipSpaceTab
  start <- getPos
  peekByte >>= \case
    Nothing -> pure (L start EOF)
    Just w
      | w == 0x7B -> skip 1 >> pure (L start OpenBrace)
      | w == 0x7D -> skip 1 >> pure (L start CloseBrace)
      | w == 0x0A || w == 0x0D ->
          newline >> setMode bol_field_braces >> lexBolFieldBraces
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
-- The mode is one of the constants above ('bol_section' and friends) rather
-- than a raw Alex start code; there is no equivalent of Alex's code @0@,
-- because the byte-order mark is stripped before parsing rather than lexed.
--
-- >>> ltest bol_section "foo: bar"
-- L (Position 1 1) (Indent 0)
-- L (Position 1 1) (TokSym "foo")
-- L (Position 1 4) Colon
-- L (Position 1 6) (TokSym "bar")
-- L (Position 1 9) EOF
ltest :: Int -> String -> IO ()
ltest mode s = do
  let (warnings, tokens) = lexAll mode (B8.pack s)
  traverse_ print warnings
  traverse_ (\(pos, t) -> putStrLn ("L (" ++ show pos ++ ") " ++ showsPrec 11 t "")) tokens

-- | Run the lexer over a whole input from a given start mode, resolving offsets
-- to positions. Exposed for 'ltest' and for testing the lexer on its own.
lexAll :: Int -> B.ByteString -> ([LexWarning], [(Position, Token)])
lexAll mode input = runST $ do
  ref <- newSTRef (0, [])
  result <- runParserST (go id) (Env ref) mode input
  raw <- readSTRef ref
  pure $ case result of
    OK toks finalState _ -> (map toWarning warnings', map toTok toks)
      where
        events = eventsOf finalState raw
        warnings' = [(ty, p) | EWarning ty p <- events]
        lm = mkLineMap input [ColumnFix (off a) (off b) n | EColumnFix a b n <- events]
        toWarning (ty, p) = LexWarning ty (offsetToPosition lm (off p))
        toTok (L p t) = (offsetToPosition lm (off p), t)
    _ -> ([], [])
  where
    len = B.length input
    off (Pos p) = len - p

    go :: ([LToken] -> [LToken]) -> P s () [LToken]
    go acc = do
      t@(L _ tk) <- lexToken
      case tk of
        EOF -> pure (acc [t])
        _ -> go (acc . (t :))
