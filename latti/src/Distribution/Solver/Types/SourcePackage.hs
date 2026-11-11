{-# LANGUAGE DeriveGeneric #-}
module Distribution.Solver.Types.SourcePackage
    ( PackageDescriptionOverride
    , SourcePackage(..)
    ) where

import GHC.Generics (Generic)

import Distribution.Package
         ( PackageId, Package(..) )

import Data.ByteString.Lazy (ByteString)

import qualified Latti.Package as Model

-- | A package, as the package model reads it, along with the location of
-- its sources.
--
-- The model is lazy: a release of the index is parsed only where it is
-- read.
data SourcePackage loc = SourcePackage
  { srcpkgPackageId     :: PackageId
  , srcpkgModel         :: Model.Package
    -- ^ The package model (DESIGN.md §2).
  , srcpkgSource        :: loc
  , srcpkgDescrOverride :: PackageDescriptionOverride
  }
  deriving (Eq, Show, Generic)


instance Package (SourcePackage a) where packageId = srcpkgPackageId

-- | We sometimes need to override the .cabal file in the tarball with
-- the newer one from the package index.
type PackageDescriptionOverride = Maybe ByteString
