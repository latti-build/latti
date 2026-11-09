{-# LANGUAGE DeriveGeneric #-}

module Distribution.Client.Types.SourcePackageDb (
    SourcePackageDb (..),
) where

import Distribution.Types.PackageName (PackageName)
import Distribution.Types.VersionRange (VersionRange)

import Distribution.Client.Types.PackageLocation (PackageLocation)
import Distribution.Client.Types.RepoName (RepoName)
import Distribution.Types.PackageId (PackageId)
import Distribution.Solver.Types.PackageIndex (PackageIndex)
import Distribution.Solver.Types.SourcePackage (SourcePackage)

import Data.Map.Strict (Map)
import Data.Word (Word32)
import GHC.Generics (Generic)

-- | This is the information we get from a repository's index (@01-index.tar@).
data SourcePackageDb = SourcePackageDb
    { packageIndex :: PackageIndex (SourcePackage PackageLocation)
    , packagePreferences :: Map PackageName VersionRange
    , packageBlocks :: Map RepoName (Map PackageId Word32)
    -- ^ for each repository with an index, the tar block of each release's
    -- entry at the index state: the revision 'packageIndex' holds, as the
    -- index has it, before anything rewrites its description. The derived
    -- index ("Latti.Hackage.Store") is keyed by it.
    }
    deriving (Eq, Generic)


