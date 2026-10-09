{-# LANGUAGE RankNTypes #-}

-- | This module provides very basic lens functionality, without extra dependencies.
--
-- For the documentation of the combinators see <http://hackage.haskell.org/package/lens lens> package.
-- This module uses the same vocabulary.
--
-- From Cabal-syntax 3.18.1.0, "Distribution.Compat.Lens", cut down to
-- what latti uses and written against the plain "Prelude". The lenses
-- Cabal-syntax exports (e.g. "Distribution.Types.BuildInfo.Lens") are
-- plain van Laarhoven functions, so they work with these combinators.
module Distribution.Utils.Lens
  ( -- * Types
    Lens
  , Lens'

    -- ** LensLike
  , LensLike

    -- ** rank-1 types
  , Getting
  , ASetter
  , ALens
  , ALens'

    -- * Getter
  , view

    -- * Setter
  , set
  , over

    -- * Operators
  , (.~)
  , (^#)
  , (#~)

    -- * Internal Comonads
  , Pretext (..)
  ) where

import Data.Functor.Const (Const (..))
import Data.Functor.Identity (Identity (..))

-------------------------------------------------------------------------------
-- Types
-------------------------------------------------------------------------------

type LensLike f s t a b = (a -> f b) -> s -> f t

type Lens s t a b = forall f. Functor f => LensLike f s t a b

type Lens' s a = Lens s s a a

type Getting r s a = LensLike (Const r) s s a a

type ASetter s t a b = LensLike Identity s t a b
type ALens s t a b = LensLike (Pretext a b) s t a b

type ALens' s a = ALens s s a a

-------------------------------------------------------------------------------
-- Getter
-------------------------------------------------------------------------------

view :: Getting a s a -> s -> a
view l s = getConst (l Const s)
{-# INLINE view #-}

-------------------------------------------------------------------------------
-- Setter
-------------------------------------------------------------------------------

set :: ASetter s t a b -> b -> s -> t
set l x = over l (const x)

over :: ASetter s t a b -> (a -> b) -> s -> t
over l f s = runIdentity (l (\x -> Identity (f x)) s)

-------------------------------------------------------------------------------
-- Lens
-------------------------------------------------------------------------------

aview :: ALens s t a b -> s -> a
aview l = pretextPos . l pretextSell
{-# INLINE aview #-}

-------------------------------------------------------------------------------
-- Operators
-------------------------------------------------------------------------------

infixl 8 ^#
infixr 4 .~
infixr 4 #~

(.~) :: ASetter s t a b -> b -> s -> t
(.~) = set
{-# INLINE (.~) #-}

(^#) :: s -> ALens s t a b -> a
s ^# l = aview l s

(#~) :: ALens s t a b -> b -> s -> t
(#~) l b s = pretextPeek b (l pretextSell s)
{-# INLINE (#~) #-}

pretextSell :: a -> Pretext a b b
pretextSell a = Pretext (\afb -> afb a)
{-# INLINE pretextSell #-}

pretextPeek :: b -> Pretext a b t -> t
pretextPeek b (Pretext m) = runIdentity $ m (\_ -> Identity b)
{-# INLINE pretextPeek #-}

pretextPos :: Pretext a b t -> a
pretextPos (Pretext m) = getConst (m Const)
{-# INLINE pretextPos #-}

-------------------------------------------------------------------------------
-- Comonads
-------------------------------------------------------------------------------

-- | @lens@ variant is also parametrised by profunctor.
data Pretext a b t = Pretext {runPretext :: forall f. Functor f => (a -> f b) -> f t}

instance Functor (Pretext a b) where
  fmap f (Pretext pretext) = Pretext (\afb -> fmap f (pretext afb))
