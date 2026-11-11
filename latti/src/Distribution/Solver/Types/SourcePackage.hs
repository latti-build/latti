{-# LANGUAGE DeriveGeneric #-}
module Distribution.Solver.Types.SourcePackage
    ( PackageDescriptionOverride
    , SourcePackage(..)
    ) where

import GHC.Generics (Generic)

import Distribution.Package
         ( PackageId, Package(..) )
import Distribution.PackageDescription
         ( GenericPackageDescription(..) )

import Data.ByteString.Lazy (ByteString)

import qualified Latti.Package as Model

-- | A package, as the package model and as @Cabal-syntax@'s description,
-- along with the location of its sources.
--
-- Both fields are lazy: a release of the index is parsed only where it is
-- read. Readers move from the description to the model (DESIGN.md §17).
data SourcePackage loc = SourcePackage
  { srcpkgPackageId     :: PackageId
  , srcpkgModel         :: Model.Package
    -- ^ The package model (DESIGN.md §2).
  , srcpkgDescription   :: GenericPackageDescription
  , srcpkgSource        :: loc
  , srcpkgDescrOverride :: PackageDescriptionOverride
  }
  deriving (Eq, Show, Generic)


instance Package (SourcePackage a) where packageId = srcpkgPackageId

-- | We sometimes need to override the .cabal file in the tarball with
-- the newer one from the package index.
type PackageDescriptionOverride = Maybe ByteString
