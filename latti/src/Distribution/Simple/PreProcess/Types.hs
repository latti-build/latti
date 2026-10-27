{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}

-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Simple.PreProcess.Types
-- Copyright   :  (c) 2003-2005, Isaac Jones, Malcolm Wallace
-- License     :  BSD3
--
-- Portability :  portable
--
-- The file suffixes the build knows, and the preprocessors by name.
-- Cabal keeps a 'PreProcessor' record of closures here; latti has none:
-- a preprocessor is one of 'Preprocessor', and its invocation on a source
-- is data ("Distribution.Simple.PreProcess").
module Distribution.Simple.PreProcess.Types
  ( Suffix (..)
  , Preprocessor (..)
  , builtinHaskellSuffixes
  , builtinHaskellBootSuffixes
  )
where

import Data.Binary (Binary)
import Data.String (IsString)
import Distribution.Utils.Structured (Structured)
import GHC.Generics (Generic)

import Distribution.Pretty
import qualified Text.PrettyPrint as Disp

-- | A suffix (or file extension).
--
-- Mostly used to decide which preprocessor to use, e.g. files with suffix @"y"@
-- are usually processed by the @"happy"@ build tool.
newtype Suffix = Suffix String
  deriving (Eq, Ord, Show, Generic, IsString)

instance Pretty Suffix where
  pretty (Suffix s) = Disp.text s

instance Binary Suffix
instance Structured Suffix

-- | The preprocessors the build runs, each turning one source file of its
-- suffix into a Haskell module.
data Preprocessor = Hsc2hs | C2hs | Alex | Happy | Cpphs
  deriving (Eq, Ord, Show)

builtinHaskellSuffixes :: [Suffix]
builtinHaskellSuffixes = map Suffix ["hs", "lhs", "hsig", "lhsig"]

builtinHaskellBootSuffixes :: [Suffix]
builtinHaskellBootSuffixes = map Suffix ["hs-boot", "lhs-boot"]
