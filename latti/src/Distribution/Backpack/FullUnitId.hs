{-# LANGUAGE DeriveGeneric #-}

module Distribution.Backpack.FullUnitId
  ( FullUnitId (..)
  , FullDb
  , expandUnitId
  ) where

import Distribution.Backpack
import GHC.Generics (Generic)
import Distribution.Types.ComponentId

-- Unlike OpenUnitId, which could direct to a UnitId.
data FullUnitId = FullUnitId ComponentId OpenModuleSubst
  deriving (Show, Generic)

type FullDb = DefUnitId -> FullUnitId


expandUnitId :: FullDb -> DefUnitId -> FullUnitId
expandUnitId db uid = db uid
