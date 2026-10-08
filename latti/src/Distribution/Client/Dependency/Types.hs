{-# LANGUAGE DeriveGeneric #-}

module Distribution.Client.Dependency.Types (
    PreSolver (..),
    Solver (..),
    PackagesPreferenceDefault (..),
) where

import Distribution.Parsec (Parsec (..))
import Distribution.Pretty (Pretty (..))

import Text.PrettyPrint (text)

import Control.DeepSeq (NFData)
import Data.Binary (Binary)
import Data.Char (isAlpha, toLower)
import qualified Distribution.Compat.CharParsing as P
import Distribution.Utils.Structured (Structured)
import GHC.Generics (Generic)

-- | All the solvers that can be selected.
data PreSolver = AlwaysModular
    deriving (Bounded, Enum, Eq, Generic, Ord, Show)

-- | All the solvers that can be used.
data Solver = Modular
    deriving (Bounded, Enum, Eq, Generic, Ord, Show)

instance Binary PreSolver
instance Binary Solver

instance NFData PreSolver

instance Structured PreSolver
instance Structured Solver

instance Pretty PreSolver where
    pretty AlwaysModular = text "modular"

instance Parsec PreSolver where
    parsec = do
        name <- P.munch1 isAlpha
        case map toLower name of
            "modular" -> return AlwaysModular
            _ -> P.unexpected $ "PreSolver: " ++ name

-- | Global policy for all packages to say if we prefer package versions that
-- are already installed locally or if we just prefer the latest available.
data PackagesPreferenceDefault
    = -- | Always prefer the latest version irrespective of any existing
      -- installed version.
      --
      -- * This is the standard policy for upgrade.
      PreferAllLatest
    | -- | Always prefer the oldest version irrespective of any existing
      -- installed version or packages explicitly requested.
      --
      -- * This is enabled by --prefer-oldest.
      PreferAllOldest
    | -- | Always prefer the installed versions over ones that would need to be
      -- installed. Secondarily, prefer latest versions (eg the latest installed
      -- version or if there are none then the latest source version).
      PreferAllInstalled
    | -- | Prefer the latest version for packages that are explicitly requested
      -- but prefers the installed version for any other packages.
      --
      -- * This is the standard policy for install.
      PreferLatestForSelected
    deriving Show
