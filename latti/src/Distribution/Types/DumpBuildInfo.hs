{-# LANGUAGE DeriveGeneric #-}

module Distribution.Types.DumpBuildInfo
  ( DumpBuildInfo (..)
  ) where

import qualified Data.Binary as Binary
import GHC.Generics (Generic)

data DumpBuildInfo
  = NoDumpBuildInfo
  | DumpBuildInfo
  deriving (Show, Eq, Ord, Enum, Bounded, Generic)

-- The serialised form planning keeps a configured unit in ("Latti.Unit.Kept"):
-- the generic one.
instance Binary.Binary DumpBuildInfo
