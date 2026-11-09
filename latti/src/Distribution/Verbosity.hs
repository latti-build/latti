{-# LANGUAGE DeriveGeneric #-}

-- | How chatty the tools latti runs are: @ghc -v@, @Setup -v3@. latti's
-- @-q@ and @-vv@ set it. A plain configuration value that travels in the
-- setup flags, and nothing to do with latti's own messages, which go through
-- "Latti.Logger" (@DESIGN.md@ §13). What remains of cabal's @Verbosity@.
module Distribution.Verbosity
  ( VerbosityLevel (..)
  , flagToVerbosity
  , showForCabal
  , showForGHC
  ) where

import Control.Applicative ((<|>))
import Control.DeepSeq (NFData)
import Data.Binary (Binary)
import Data.List (elemIndex)
import GHC.Generics (Generic)

import qualified Distribution.Compat.CharParsing as P
import Distribution.ReadE
import Distribution.Utils.Generic (isAsciiAlpha)
import Distribution.Utils.Structured (Structured)

data VerbosityLevel = Silent | Normal | Verbose | Deafening
  deriving (Generic, Show, Read, Eq, Ord, Enum, Bounded)

instance Binary VerbosityLevel
instance NFData VerbosityLevel
instance Structured VerbosityLevel

-- | The level as a @Setup@ command line gives it: a number from 0 to 3, or
-- its name. cabal's @+flag@ syntax is not accepted; latti never sends it.
flagToVerbosity :: ReadE VerbosityLevel
flagToVerbosity = parsecToReadE id (parseIntLevel <|> parseNamedLevel)
  where
    parseIntLevel = do
      i <- P.integral
      case i of
        0 -> return Silent
        1 -> return Normal
        2 -> return Verbose
        3 -> return Deafening
        _ -> P.unexpected $ "Bad integral verbosity: " ++ show (i :: Int) ++ ". Valid values are 0..3"
    parseNamedLevel = do
      token <- P.munch1 isAsciiAlpha
      case token of
        "silent" -> return Silent
        "normal" -> return Normal
        "verbose" -> return Verbose
        "debug" -> return Deafening
        "deafening" -> return Deafening
        _ -> P.unexpected $ "Bad verbosity level: " ++ token

-- | The level as @Setup -v@ takes it.
showForCabal :: VerbosityLevel -> String
showForCabal lvl =
  maybe (error "unknown verbosity") show $
    elemIndex lvl [Silent, Normal, Verbose, Deafening]

-- | The level as @ghc -v@ takes it.
showForGHC :: VerbosityLevel -> String
showForGHC v =
  maybe (error "unknown verbosity") show $
    elemIndex v [Silent, Normal, __, Verbose, Deafening]
  where
    __ = Silent -- this will be always ignored by elemIndex
