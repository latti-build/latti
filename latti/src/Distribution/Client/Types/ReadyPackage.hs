{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE TypeFamilies #-}

module Distribution.Client.Types.ReadyPackage (
    GenericReadyPackage (..),
) where

import Distribution.Utils.Graph (IsNode (..))
import Distribution.Package (HasUnitId, Package)

import GHC.Generics (Generic)

-- | A configured package with all dependencies guaranteed to be installed
-- already, hence itself ready to be installed.
newtype GenericReadyPackage srcpkg = ReadyPackage srcpkg
    deriving (Eq, Generic, HasUnitId, Package, Show)

-- Can't newtype derive this
instance IsNode srcpkg => IsNode (GenericReadyPackage srcpkg) where
    type Key (GenericReadyPackage srcpkg) = Key srcpkg
    nodeKey (ReadyPackage spkg) = nodeKey spkg
    nodeNeighbors (ReadyPackage spkg) = nodeNeighbors spkg

