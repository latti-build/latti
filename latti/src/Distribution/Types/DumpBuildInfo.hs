{-# LANGUAGE DeriveGeneric #-}

module Distribution.Types.DumpBuildInfo
  ( DumpBuildInfo (..)
  ) where

import GHC.Generics (Generic)

data DumpBuildInfo
  = NoDumpBuildInfo
  | DumpBuildInfo
  deriving (Show, Eq, Ord, Enum, Bounded, Generic)


