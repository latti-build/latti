{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE MagicHash #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE UnboxedSums #-}
{-# LANGUAGE UnboxedTuples #-}

-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Fields.FlatParse
-- License     :  BSD3 (this module also MIT; see below)
--
-- Maintainer  :  cabal-devel@haskell.org
-- Portability :  non-portable (GHC extensions)
--
-- A minimal, self-contained reimplementation of the part of the @flatparse@
-- package that "Distribution.Fields.Lexer" and "Distribution.Fields.Parser"
-- use — specifically the @FlatParse.Stateful@ parser and the two dozen
-- combinators those modules import from it.
--
-- Why: @Cabal-fields@ is a candidate GHC boot package, and boot packages can
-- only depend on other boot packages. The subset of @flatparse@ that this
-- parser needs is small enough to carry around, so it is carried around; the
-- only dependencies here are @base@ and @bytestring@.
--
-- This is a transcription of @flatparse-0.5.4.4@ (© 2021 András Kovács, MIT
-- licence), narrowed to what is used, and the semantics of everything below
-- are meant to be exactly those of the like-named @flatparse@ export. Notable
-- points that callers rely on, and that are easy to get subtly wrong:
--
-- * '<|>' backtracks the input position /and/ the 'Int' state on failure, but
--   never on error.
--
-- * 'lookahead' restores the input position but keeps the 'Int' state.
--
-- * 'Pos' is a byte offset counted /backwards/ from the end of the input, and
--   its 'Ord' instance therefore reverses the underlying 'Int'.
--
-- Two things in the original are deliberately not reproduced. There is no
-- @ParserT@ abstracted over the state token: only the @ST@ instantiation is
-- needed, so 'ParserST' is defined directly over @State#@. And nothing here
-- uses @unsafeCoerce#@ to re-tag a failed result; the failure and error cases
-- are rebuilt explicitly, which costs nothing after inlining.
module Distribution.Fields.FlatParse
  ( -- * The parser
    ParserST
  , Result (..)
  , runParserST

    -- * Errors and failure
  , failed
  , err
  , cut

    -- * Combinators
  , (<|>)
  , branch
  , lookahead
  , optional
  , optional_
  , withOption
  , many
  , skipMany

    -- * Bytes
  , eof
  , skip
  , takeRest
  , anyWord8
  , withAnyWord8
  , word8

    -- * Positions
  , Pos (..)
  , Span (..)
  , getPos
  , setPos
  , byteStringOf
  , unsafeSpanToByteString

    -- * Reader environment, state and effects
  , ask
  , get
  , put
  , modify
  , liftST
  ) where

import qualified Data.ByteString as B
import qualified Data.ByteString.Internal as B
import GHC.Exts
import GHC.ForeignPtr (ForeignPtr (..), ForeignPtrContents)
import GHC.ST (ST (..))
import GHC.Word (Word8 (..))

-------------------------------------------------------------------------------
-- The parser type
-------------------------------------------------------------------------------

-- | @ParserST s r e a@ is a parser over a strict 'B.ByteString' that may run
-- @'ST' s@ actions, reads an environment of type @r@, threads an 'Int' of
-- state, fails with errors of type @e@ and returns an @a@.
--
-- The arguments of the wrapped function are, in order: the
-- 'ForeignPtrContents' keeping the input buffer alive, the reader
-- environment, the end of the buffer, the current position, the 'Int' state,
-- and the state token.
newtype ParserST s r e a = ParserST
  { runParserST#
      :: ForeignPtrContents
      -> r
      -> Addr#
      -> Addr#
      -> Int#
      -> State# s
      -> Res# s e a
  }

-- | A parser result together with a state token.
type Res# s e a = (# State# s, ResI# e a #)

-- | A parser result: success (with the return value, the new position and the
-- new 'Int' state), recoverable failure, or an error.
type ResI# e a =
  (#
    (# a, Addr#, Int# #)
    | (# #)
    | (# e #)
  #)

pattern OK# :: State# s -> a -> Addr# -> Int# -> Res# s e a
pattern OK# st a s n = (# st, (# (# a, s, n #) | | #) #)

pattern Fail# :: State# s -> Res# s e a
pattern Fail# st = (# st, (# | (# #) | #) #)

pattern Err# :: State# s -> e -> Res# s e a
pattern Err# st e = (# st, (# | | (# e #) #) #)

{-# COMPLETE OK#, Fail#, Err# #-}

instance Functor (ParserST s r e) where
  fmap f (ParserST g) = ParserST $ \fp !r eob s n st -> case g fp r eob s n st of
    OK# st' a s' n' -> let !b = f a in OK# st' b s' n'
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE fmap #-}

  b <$ ParserST g = ParserST $ \fp !r eob s n st -> case g fp r eob s n st of
    OK# st' _ s' n' -> OK# st' b s' n'
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE (<$) #-}

instance Applicative (ParserST s r e) where
  pure !a = ParserST $ \_fp !_r _eob s n st -> OK# st a s n
  {-# INLINE pure #-}

  ParserST ff <*> ParserST fa = ParserST $ \fp !r eob s n st -> case ff fp r eob s n st of
    OK# st' f s' n' -> case fa fp r eob s' n' st' of
      OK# st'' a s'' n'' -> let !b = f a in OK# st'' b s'' n''
      Fail# st'' -> Fail# st''
      Err# st'' e -> Err# st'' e
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE (<*>) #-}

  ParserST fa <* ParserST fb = ParserST $ \fp !r eob s n st -> case fa fp r eob s n st of
    OK# st' a s' n' -> case fb fp r eob s' n' st' of
      OK# st'' _ s'' n'' -> OK# st'' a s'' n''
      Fail# st'' -> Fail# st''
      Err# st'' e -> Err# st'' e
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE (<*) #-}

  ParserST fa *> ParserST fb = ParserST $ \fp !r eob s n st -> case fa fp r eob s n st of
    OK# st' _ s' n' -> fb fp r eob s' n' st'
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE (*>) #-}

instance Monad (ParserST s r e) where
  return = pure
  {-# INLINE return #-}

  ParserST fa >>= f = ParserST $ \fp !r eob s n st -> case fa fp r eob s n st of
    OK# st' a s' n' -> runParserST# (f a) fp r eob s' n' st'
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE (>>=) #-}

  (>>) = (*>)
  {-# INLINE (>>) #-}

-------------------------------------------------------------------------------
-- Running a parser
-------------------------------------------------------------------------------

-- | The result of a whole parse: the return value together with the final
-- 'Int' state and the unconsumed input, a recoverable failure, or an error.
data Result e a
  = -- | return value, final 'Int' state, unconsumed input
    OK a Int !B.ByteString
  | -- | recoverable failure
    Fail
  | -- | error
    Err !e
  deriving (Show)

-- | Run a parser. The 'Int' argument is the initial state.
runParserST :: forall s r e a. ParserST s r e a -> r -> Int -> B.ByteString -> ST s (Result e a)
runParserST (ParserST f) !r (I# n) b = case b of
  B.PS (ForeignPtr buf fpc) _ (I# len) -> ST $ \st ->
    case f fpc r (plusAddr# buf len) buf n st of
      OK# st' a s' n' -> case touch# fpc st' of
        st'' -> (# st'', OK a (I# n') (B.drop (I# (minusAddr# s' buf)) b) #)
      Fail# st' -> case touch# fpc st' of
        st'' -> (# st'', Fail #)
      Err# st' e -> case touch# fpc st' of
        st'' -> (# st'', Err e #)
{-# INLINEABLE runParserST #-}

-------------------------------------------------------------------------------
-- Errors and failure
-------------------------------------------------------------------------------

-- | The parser that always fails. A failure is recoverable: an enclosing
-- '<|>' will try its other branch.
failed :: ParserST s r e a
failed = ParserST $ \_fp !_r _eob _s _n st -> Fail# st
{-# INLINE failed #-}

-- | Throw an error. Unlike a failure this is not recoverable: '<|>' passes it
-- straight through.
err :: e -> ParserST s r e a
err e = ParserST $ \_fp !_r _eob _s _n st -> Err# st e
{-# INLINE err #-}

-- | Turn a failure of the given parser into an error, committing to it.
cut :: ParserST s r e a -> e -> ParserST s r e a
cut (ParserST p) e = ParserST $ \fp !r eob s n st -> case p fp r eob s n st of
  Fail# st' -> Err# st' e
  OK# st' a s' n' -> OK# st' a s' n'
  Err# st' e' -> Err# st' e'
{-# INLINE cut #-}

-------------------------------------------------------------------------------
-- Combinators
-------------------------------------------------------------------------------

infixr 6 <|>

-- | Try the first parser; if it /fails/, run the second one at the original
-- position and with the original 'Int' state. An error is propagated.
(<|>) :: ParserST s r e a -> ParserST s r e a -> ParserST s r e a
ParserST f <|> ParserST g = ParserST $ \fp !r eob s n st -> case f fp r eob s n st of
  Fail# st' -> g fp r eob s n st'
  OK# st' a s' n' -> OK# st' a s' n'
  Err# st' e -> Err# st' e
{-# INLINE (<|>) #-}

-- | @branch p t f@ runs @p@ and continues with @t@ if it succeeded, or with
-- @f@ — back at the position and 'Int' state @p@ started from — if it failed.
-- An error is propagated.
--
-- The same thing as testing @p@ and branching on the result, but without the
-- intermediate 'Bool', and without giving an enclosing '<|>' anything to
-- backtrack into once the branch is taken.
branch :: ParserST s r e a -> ParserST s r e b -> ParserST s r e b -> ParserST s r e b
branch (ParserST p) (ParserST t) (ParserST f) = ParserST $ \fp !r eob s n st ->
  case p fp r eob s n st of
    OK# st' _ s' n' -> t fp r eob s' n' st'
    Fail# st' -> f fp r eob s n st'
    Err# st' e -> Err# st' e
{-# INLINE branch #-}

-- | Run a parser and then rewind the input position. The 'Int' state and any
-- 'ST' effects are /not/ undone.
lookahead :: ParserST s r e a -> ParserST s r e a
lookahead (ParserST p) = ParserST $ \fp !r eob s n st -> case p fp r eob s n st of
  OK# st' a _ n' -> OK# st' a s n'
  Fail# st' -> Fail# st'
  Err# st' e -> Err# st' e
{-# INLINE lookahead #-}

-- | Turn a failure into 'Nothing'. Prefer 'withOption', which does not
-- allocate.
optional :: ParserST s r e a -> ParserST s r e (Maybe a)
optional p = (Just <$> p) <|> pure Nothing
{-# INLINE optional #-}

-- | Turn a failure into @()@.
optional_ :: ParserST s r e a -> ParserST s r e ()
optional_ p = (() <$ p) <|> pure ()
{-# INLINE optional_ #-}

-- | @withOption p just nothing@ runs @p@ and continues with @just@ on success
-- or @nothing@ on failure. The continuation-passing form of 'optional'.
withOption
  :: ParserST s r e a
  -> (a -> ParserST s r e b)
  -> ParserST s r e b
  -> ParserST s r e b
withOption (ParserST p) just (ParserST nothing) = ParserST $ \fp !r eob s n st ->
  case p fp r eob s n st of
    OK# st' a s' n' -> runParserST# (just a) fp r eob s' n' st'
    Fail# st' -> nothing fp r eob s n st'
    Err# st' e -> Err# st' e
{-# INLINE withOption #-}

-- | Run a parser zero or more times, collecting the results.
many :: ParserST s r e a -> ParserST s r e [a]
many (ParserST f) = ParserST go
  where
    go fp !r eob s n st = case f fp r eob s n st of
      OK# st' a s' n' -> case go fp r eob s' n' st' of
        OK# st'' as s'' n'' -> OK# st'' (a : as) s'' n''
        Fail# st'' -> Fail# st''
        Err# st'' e -> Err# st'' e
      Fail# st' -> OK# st' [] s n
      Err# st' e -> Err# st' e
{-# INLINE many #-}

-- | Run a parser zero or more times, discarding the results.
skipMany :: ParserST s r e a -> ParserST s r e ()
skipMany (ParserST f) = ParserST go
  where
    go fp !r eob s n st = case f fp r eob s n st of
      OK# st' _ s' n' -> go fp r eob s' n' st'
      Fail# st' -> OK# st' () s n
      Err# st' e -> Err# st' e
{-# INLINE skipMany #-}

-------------------------------------------------------------------------------
-- Bytes
-------------------------------------------------------------------------------

-- | Succeed only at the end of the input.
eof :: ParserST s r e ()
eof = ParserST $ \_fp !_r eob s n st -> case eqAddr# eob s of
  1# -> OK# st () s n
  _ -> Fail# st
{-# INLINE eof #-}

-- | Skip forward @n@ bytes, failing if fewer than @n@ are available. Fails
-- rather than misbehaving if @n@ is negative.
skip :: Int -> ParserST s r e ()
skip (I# n#) = ParserST $ \_fp !_r eob s n st ->
  case andI# (0# <=# n#) (n# <=# minusAddr# eob s) of
    1# -> OK# st () (plusAddr# s n#) n
    _ -> Fail# st
{-# INLINE skip #-}

-- | Consume and return the rest of the input, possibly empty. The result is a
-- slice of the input buffer; no copying takes place.
takeRest :: ParserST s r e B.ByteString
takeRest = ParserST $ \fp !_r eob s n st ->
  OK# st (B.PS (ForeignPtr s fp) 0 (I# (minusAddr# eob s))) eob n
{-# INLINE takeRest #-}

-- | Read the next byte, failing at the end of the input.
anyWord8 :: ParserST s r e Word8
anyWord8 = withAnyWord8 pure
{-# INLINE anyWord8 #-}

-- | The continuation-passing form of 'anyWord8'.
withAnyWord8 :: (Word8 -> ParserST s r e a) -> ParserST s r e a
withAnyWord8 p = ParserST $ \fp !r eob s n st -> case eqAddr# eob s of
  1# -> Fail# st
  _ ->
    let w# = indexWord8OffAddr# s 0#
     in runParserST# (p (W8# w#)) fp r eob (plusAddr# s 1#) n st
{-# INLINE withAnyWord8 #-}

-- | Read the next byte and require it to be the given one.
word8 :: Word8 -> ParserST s r e ()
word8 wanted = ParserST $ \_fp !_r eob s n st -> case eqAddr# eob s of
  1# -> Fail# st
  _ ->
    if W8# (indexWord8OffAddr# s 0#) == wanted
      then OK# st () (plusAddr# s 1#) n
      else Fail# st
{-# INLINE word8 #-}

-------------------------------------------------------------------------------
-- Positions
-------------------------------------------------------------------------------

-- | A byte offset, counted backwards from the /end/ of the input, so that a
-- 'Pos' does not depend on how much input is still to come.
--
-- The 'Ord' instance is therefore reversed with respect to the underlying
-- 'Int': earlier positions compare as smaller.
newtype Pos = Pos {unPos :: Int}
  deriving (Eq, Show)

instance Ord Pos where
  Pos x <= Pos y = y <= x
  {-# INLINE (<=) #-}
  compare (Pos x) (Pos y) = compare y x
  {-# INLINE compare #-}

-- | A pair of positions: the start and the end of a stretch of input.
data Span = Span !Pos !Pos
  deriving (Eq, Show)

addrToPos# :: Addr# -> Addr# -> Pos
addrToPos# eob s = Pos (I# (minusAddr# eob s))
{-# INLINE addrToPos# #-}

posToAddr# :: Addr# -> Pos -> Addr#
posToAddr# eob (Pos (I# n)) = plusAddr# eob (negateInt# n)
{-# INLINE posToAddr# #-}

-- | The current position in the input.
getPos :: ParserST s r e Pos
getPos = ParserST $ \_fp !_r eob s n st -> OK# st (addrToPos# eob s) s n
{-# INLINE getPos #-}

-- | Move to the given position.
--
-- Only positions obtained from 'getPos' on the same input are safe; anything
-- else points outside the buffer and will misbehave.
setPos :: Pos -> ParserST s r e ()
setPos p = ParserST $ \_fp !_r eob _s n st -> OK# st () (posToAddr# eob p) n
{-# INLINE setPos #-}

-- | Run a parser and return the input it consumed. The result is a slice of
-- the input buffer; no copying takes place.
byteStringOf :: ParserST s r e a -> ParserST s r e B.ByteString
byteStringOf (ParserST f) = ParserST $ \fp !r eob s n st -> case f fp r eob s n st of
  OK# st' _ s' n' -> OK# st' (B.PS (ForeignPtr s fp) 0 (I# (minusAddr# s' s))) s' n'
  Fail# st' -> Fail# st'
  Err# st' e -> Err# st' e
{-# INLINE byteStringOf #-}

-- | The input covered by a 'Span', as a slice of the input buffer. Consumes
-- nothing.
--
-- The result is nonsense if the span does not point into the current buffer,
-- or if its start is after its end.
unsafeSpanToByteString :: Span -> ParserST s r e B.ByteString
unsafeSpanToByteString (Span l r) = lookahead (setPos l >> byteStringOf (setPos r))
{-# INLINE unsafeSpanToByteString #-}

-------------------------------------------------------------------------------
-- Reader environment, state and effects
-------------------------------------------------------------------------------

-- | The reader environment.
ask :: ParserST s r e r
ask = ParserST $ \_fp !r _eob s n st -> OK# st r s n
{-# INLINE ask #-}

-- | Read the 'Int' state.
get :: ParserST s r e Int
get = ParserST $ \_fp !_r _eob s n st -> OK# st (I# n) s n
{-# INLINE get #-}

-- | Write the 'Int' state.
put :: Int -> ParserST s r e ()
put (I# n) = ParserST $ \_fp !_r _eob s _n st -> OK# st () s n
{-# INLINE put #-}

-- | Update the 'Int' state.
modify :: (Int -> Int) -> ParserST s r e ()
modify f = ParserST $ \_fp !_r _eob s n st -> case f (I# n) of
  I# n' -> OK# st () s n'
{-# INLINE modify #-}

-- | Run an 'ST' action.
liftST :: ST s a -> ParserST s r e a
liftST (ST f) = ParserST $ \_fp !_r _eob s n st -> case f st of
  (# st', a #) -> OK# st' a s n
{-# INLINE liftST #-}
