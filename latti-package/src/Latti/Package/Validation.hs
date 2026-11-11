-- |
-- Copyright:  (c) 2014 Chris Allen
--             (c) 2014 Edward Kmett
--             (c) 2018-2023 Kowainik
--             (c) 2023 Marco Zocca, UnfoldML
-- SPDX-License-Identifier: BSD-3-Clause
--
-- A narrowed copy of @validation-micro@ 1.0.0.0's @Validation.Micro@
-- (see @LICENSE.validation-micro@): the type, its accumulating
-- 'Applicative', and the few functions this package uses. Vendored
-- rather than depended on, so that the package depends on GHC's boot
-- libraries only.
--
-- 'Validation' is 'Either' that accumulates every failure with
-- 'Semigroup' instead of stopping at the first. It is not a monad: a
-- step that needs the result of the one before uses 'bindValidation',
-- and stops there as 'Either' would.
module Latti.Package.Validation
  ( Validation (..)
  , failure
  , bindValidation
  ) where

import Data.Bifunctor (Bifunctor (..))
import Data.List.NonEmpty (NonEmpty (..))

data Validation e a
  = Failure e
  | Success a
  deriving (Eq, Ord, Show)

instance Functor (Validation e) where
  fmap _ (Failure e) = Failure e
  fmap f (Success a) = Success (f a)

  x <$ Success _ = Success x
  _ <$ Failure e = Failure e

-- | Failures accumulate, the left one first.
instance Semigroup e => Applicative (Validation e) where
  pure = Success

  Failure e1 <*> b = Failure $ case b of
    Failure e2 -> e1 <> e2
    Success _ -> e1
  Success _ <*> Failure e = Failure e
  Success f <*> Success a = Success (f a)

instance Bifunctor Validation where
  bimap f _ (Failure e) = Failure (f e)
  bimap _ g (Success a) = Success (g a)

-- | One failure.
failure :: e -> Validation (NonEmpty e) a
failure e = Failure (e :| [])

-- | The next step, on the success of this one.
bindValidation :: Validation e a -> (a -> Validation e b) -> Validation e b
bindValidation v f = case v of
  Failure e -> Failure e
  Success a -> f a
