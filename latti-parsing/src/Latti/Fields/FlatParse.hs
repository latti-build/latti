{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE MagicHash #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE UnboxedSums #-}
{-# LANGUAGE UnboxedTuples #-}

-----------------------------------------------------------------------------

-- |
-- Module      :  Latti.Fields.FlatParse
-- License     :  BSD3 (this module also MIT; see below)
--
-- Portability :  non-portable (GHC extensions)
--
-- A minimal, self-contained reimplementation of the part of the @flatparse@
-- package that "Latti.Fields.Lexer" and "Latti.Fields.Grammar"
-- use: the @FlatParse.Stateful@ parser and its basic combinators.
--
-- Why: the field layer this package replaces is part of @Cabal-syntax@, a GHC
-- boot package, and boot packages can only depend on other boot packages. The
-- subset of @flatparse@ that this parser needs is small enough to carry around,
-- so it is carried around; the only dependencies here are @base@ and @text@.
--
-- This is a transcription of @flatparse-0.5.4.4@ (© 2021 András Kovács, MIT
-- licence), narrowed to that parser, and the semantics of everything below
-- are meant to be exactly those of the like-named @flatparse@ export, with
-- one difference underneath: the input is a 'Text', not a @ByteString@. A
-- 'Text' is UTF-8 by construction, so no parser here can be handed bytes
-- that are not. It is still read byte by byte: the parser walks an index
-- into the text's array where @flatparse@ walks an address into a pinned
-- buffer, and a slice of the input is a 'Text' sharing that array. A parser
-- that returns a slice must end it between two characters; one that stops
-- next to an ASCII byte does. Notable points that callers rely on, and that
-- are easy to get subtly wrong:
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
module Latti.Fields.FlatParse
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
  , textOf
  , unsafeSpanToText

    -- * Reader environment, state and effects
  , ask
  , get
  , put
  , modify
  , liftST
  ) where

import Data.Text ()
import qualified Data.Text.Array as A
import Data.Text.Internal (Text (..))
import GHC.Exts
import GHC.ST (ST (..))
import GHC.Word (Word8 (..))

-------------------------------------------------------------------------------
-- The parser type
-------------------------------------------------------------------------------

-- | @ParserST s r e a@ is a parser over the bytes of a 'Text' that may run
-- @'ST' s@ actions, reads an environment of type @r@, threads an 'Int' of
-- state, fails with errors of type @e@ and returns an @a@.
--
-- The arguments of the wrapped function are, in order: the array holding
-- the input, the reader environment, the index one past the input's last
-- byte, the index of the current position, the 'Int' state, and the state
-- token.
newtype ParserST s r e a = ParserST
  { runParserST#
      :: ByteArray#
      -> r
      -> Int#
      -> Int#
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
    (# a, Int#, Int# #)
    | (# #)
    | (# e #)
  #)

pattern OK# :: State# s -> a -> Int# -> Int# -> Res# s e a
pattern OK# st a s n = (# st, (# (# a, s, n #) | | #) #)

pattern Fail# :: State# s -> Res# s e a
pattern Fail# st = (# st, (# | (# #) | #) #)

pattern Err# :: State# s -> e -> Res# s e a
pattern Err# st e = (# st, (# | | (# e #) #) #)

{-# COMPLETE OK#, Fail#, Err# #-}

instance Functor (ParserST s r e) where
  fmap f (ParserST g) = ParserST $ \arr !r eob s n st -> case g arr r eob s n st of
    OK# st' a s' n' -> let !b = f a in OK# st' b s' n'
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE fmap #-}

  b <$ ParserST g = ParserST $ \arr !r eob s n st -> case g arr r eob s n st of
    OK# st' _ s' n' -> OK# st' b s' n'
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE (<$) #-}

instance Applicative (ParserST s r e) where
  pure !a = ParserST $ \_arr !_r _eob s n st -> OK# st a s n
  {-# INLINE pure #-}

  ParserST ff <*> ParserST fa = ParserST $ \arr !r eob s n st -> case ff arr r eob s n st of
    OK# st' f s' n' -> case fa arr r eob s' n' st' of
      OK# st'' a s'' n'' -> let !b = f a in OK# st'' b s'' n''
      Fail# st'' -> Fail# st''
      Err# st'' e -> Err# st'' e
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE (<*>) #-}

  ParserST fa <* ParserST fb = ParserST $ \arr !r eob s n st -> case fa arr r eob s n st of
    OK# st' a s' n' -> case fb arr r eob s' n' st' of
      OK# st'' _ s'' n'' -> OK# st'' a s'' n''
      Fail# st'' -> Fail# st''
      Err# st'' e -> Err# st'' e
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE (<*) #-}

  ParserST fa *> ParserST fb = ParserST $ \arr !r eob s n st -> case fa arr r eob s n st of
    OK# st' _ s' n' -> fb arr r eob s' n' st'
    Fail# st' -> Fail# st'
    Err# st' e -> Err# st' e
  {-# INLINE (*>) #-}

instance Monad (ParserST s r e) where
  return = pure
  {-# INLINE return #-}

  ParserST fa >>= f = ParserST $ \arr !r eob s n st -> case fa arr r eob s n st of
    OK# st' a s' n' -> runParserST# (f a) arr r eob s' n' st'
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
    OK a Int !Text
  | -- | recoverable failure
    Fail
  | -- | error
    Err !e
  deriving (Show)

-- | Run a parser. The 'Int' argument is the initial state.
runParserST :: forall s r e a. ParserST s r e a -> r -> Int -> Text -> ST s (Result e a)
runParserST (ParserST f) !r (I# n) (Text (A.ByteArray arr) (I# off) (I# len)) = ST $ \st ->
  let eob = off +# len
   in case f arr r eob off n st of
        OK# st' a s' n' -> (# st', OK a (I# n') (Text (A.ByteArray arr) (I# s') (I# (eob -# s'))) #)
        Fail# st' -> (# st', Fail #)
        Err# st' e -> (# st', Err e #)
{-# INLINEABLE runParserST #-}

-------------------------------------------------------------------------------
-- Errors and failure
-------------------------------------------------------------------------------

-- | The parser that always fails. A failure is recoverable: an enclosing
-- '<|>' will try its other branch.
failed :: ParserST s r e a
failed = ParserST $ \_arr !_r _eob _s _n st -> Fail# st
{-# INLINE failed #-}

-- | Throw an error. Unlike a failure this is not recoverable: '<|>' passes it
-- straight through.
err :: e -> ParserST s r e a
err e = ParserST $ \_arr !_r _eob _s _n st -> Err# st e
{-# INLINE err #-}

-- | Turn a failure of the given parser into an error, committing to it.
cut :: ParserST s r e a -> e -> ParserST s r e a
cut (ParserST p) e = ParserST $ \arr !r eob s n st -> case p arr r eob s n st of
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
ParserST f <|> ParserST g = ParserST $ \arr !r eob s n st -> case f arr r eob s n st of
  Fail# st' -> g arr r eob s n st'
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
branch (ParserST p) (ParserST t) (ParserST f) = ParserST $ \arr !r eob s n st ->
  case p arr r eob s n st of
    OK# st' _ s' n' -> t arr r eob s' n' st'
    Fail# st' -> f arr r eob s n st'
    Err# st' e -> Err# st' e
{-# INLINE branch #-}

-- | Run a parser and then rewind the input position. The 'Int' state and any
-- 'ST' effects are /not/ undone.
lookahead :: ParserST s r e a -> ParserST s r e a
lookahead (ParserST p) = ParserST $ \arr !r eob s n st -> case p arr r eob s n st of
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
withOption (ParserST p) just (ParserST nothing) = ParserST $ \arr !r eob s n st ->
  case p arr r eob s n st of
    OK# st' a s' n' -> runParserST# (just a) arr r eob s' n' st'
    Fail# st' -> nothing arr r eob s n st'
    Err# st' e -> Err# st' e
{-# INLINE withOption #-}

-- | Run a parser zero or more times, collecting the results.
many :: ParserST s r e a -> ParserST s r e [a]
many (ParserST f) = ParserST go
  where
    go arr !r eob s n st = case f arr r eob s n st of
      OK# st' a s' n' -> case go arr r eob s' n' st' of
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
    go arr !r eob s n st = case f arr r eob s n st of
      OK# st' _ s' n' -> go arr r eob s' n' st'
      Fail# st' -> OK# st' () s n
      Err# st' e -> Err# st' e
{-# INLINE skipMany #-}

-------------------------------------------------------------------------------
-- Bytes
-------------------------------------------------------------------------------

-- | Succeed only at the end of the input.
eof :: ParserST s r e ()
eof = ParserST $ \_arr !_r eob s n st -> case eob ==# s of
  1# -> OK# st () s n
  _ -> Fail# st
{-# INLINE eof #-}

-- | Skip forward @n@ bytes, failing if fewer than @n@ are available. Fails
-- rather than misbehaving if @n@ is negative.
skip :: Int -> ParserST s r e ()
skip (I# n#) = ParserST $ \_arr !_r eob s n st ->
  case andI# (0# <=# n#) (n# <=# (eob -# s)) of
    1# -> OK# st () (s +# n#) n
    _ -> Fail# st
{-# INLINE skip #-}

-- | Consume and return the rest of the input, possibly empty. The result is a
-- slice of the input; no copying takes place.
takeRest :: ParserST s r e Text
takeRest = ParserST $ \arr !_r eob s n st ->
  OK# st (Text (A.ByteArray arr) (I# s) (I# (eob -# s))) eob n
{-# INLINE takeRest #-}

-- | Read the next byte, failing at the end of the input.
anyWord8 :: ParserST s r e Word8
anyWord8 = withAnyWord8 pure
{-# INLINE anyWord8 #-}

-- | The continuation-passing form of 'anyWord8'.
withAnyWord8 :: (Word8 -> ParserST s r e a) -> ParserST s r e a
withAnyWord8 p = ParserST $ \arr !r eob s n st -> case eob ==# s of
  1# -> Fail# st
  _ ->
    let w# = indexWord8Array# arr s
     in runParserST# (p (W8# w#)) arr r eob (s +# 1#) n st
{-# INLINE withAnyWord8 #-}

-- | Read the next byte and require it to be the given one.
word8 :: Word8 -> ParserST s r e ()
word8 wanted = ParserST $ \arr !_r eob s n st -> case eob ==# s of
  1# -> Fail# st
  _ ->
    if W8# (indexWord8Array# arr s) == wanted
      then OK# st () (s +# 1#) n
      else Fail# st
{-# INLINE word8 #-}

-------------------------------------------------------------------------------
-- Positions
-------------------------------------------------------------------------------

-- | A byte offset, counted backwards from the /end/ of the input: the number
-- of bytes still to come.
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

indexToPos# :: Int# -> Int# -> Pos
indexToPos# eob s = Pos (I# (eob -# s))
{-# INLINE indexToPos# #-}

posToIndex# :: Int# -> Pos -> Int#
posToIndex# eob (Pos (I# n)) = eob -# n
{-# INLINE posToIndex# #-}

-- | The current position in the input.
getPos :: ParserST s r e Pos
getPos = ParserST $ \_arr !_r eob s n st -> OK# st (indexToPos# eob s) s n
{-# INLINE getPos #-}

-- | Move to the given position.
--
-- Only positions obtained from 'getPos' on the same input are safe; anything
-- else points outside the input and will misbehave.
setPos :: Pos -> ParserST s r e ()
setPos p = ParserST $ \_arr !_r eob _s n st -> OK# st () (posToIndex# eob p) n
{-# INLINE setPos #-}

-- | Run a parser and return the input it consumed. The result is a slice of
-- the input; no copying takes place.
textOf :: ParserST s r e a -> ParserST s r e Text
textOf (ParserST f) = ParserST $ \arr !r eob s n st -> case f arr r eob s n st of
  OK# st' _ s' n' -> OK# st' (Text (A.ByteArray arr) (I# s) (I# (s' -# s))) s' n'
  Fail# st' -> Fail# st'
  Err# st' e -> Err# st' e
{-# INLINE textOf #-}

-- | The input covered by a 'Span', as a slice of the input. Consumes
-- nothing.
--
-- The result is nonsense if the span does not point into the current input,
-- or if its start is after its end.
unsafeSpanToText :: Span -> ParserST s r e Text
unsafeSpanToText (Span l r) = lookahead (setPos l >> textOf (setPos r))
{-# INLINE unsafeSpanToText #-}

-------------------------------------------------------------------------------
-- Reader environment, state and effects
-------------------------------------------------------------------------------

-- | The reader environment.
ask :: ParserST s r e r
ask = ParserST $ \_arr !r _eob s n st -> OK# st r s n
{-# INLINE ask #-}

-- | Read the 'Int' state.
get :: ParserST s r e Int
get = ParserST $ \_arr !_r _eob s n st -> OK# st (I# n) s n
{-# INLINE get #-}

-- | Write the 'Int' state.
put :: Int -> ParserST s r e ()
put (I# n) = ParserST $ \_arr !_r _eob s _n st -> OK# st () s n
{-# INLINE put #-}

-- | Update the 'Int' state.
modify :: (Int -> Int) -> ParserST s r e ()
modify f = ParserST $ \_arr !_r _eob s n st -> case f (I# n) of
  I# n' -> OK# st () s n'
{-# INLINE modify #-}

-- | Run an 'ST' action.
liftST :: ST s a -> ParserST s r e a
liftST (ST f) = ParserST $ \_arr !_r _eob s n st -> case f st of
  (# st', a #) -> OK# st' a s n
{-# INLINE liftST #-}
