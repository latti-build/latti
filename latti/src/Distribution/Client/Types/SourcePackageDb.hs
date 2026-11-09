{-# LANGUAGE DeriveGeneric #-}

module Distribution.Client.Types.SourcePackageDb (
    SourcePackageDb (..),
    lookupDependency,
    lookupPackageName,
) where

import Distribution.Package (packageVersion)
import Distribution.Types.PackageName (PackageName)
import Distribution.Types.VersionRange (VersionRange, withinRange)

import Distribution.Client.Types.PackageLocation (PackageLocation)
import Distribution.Client.Types.RepoName (RepoName)
import Distribution.Types.PackageId (PackageId)
import Distribution.Solver.Types.PackageIndex (PackageIndex)
import qualified Distribution.Solver.Types.PackageIndex as PackageIndex
import Distribution.Solver.Types.SourcePackage (SourcePackage)

import Data.Binary (Binary)
import qualified Data.Map as Map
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

instance Binary SourcePackageDb

-- | Does a case-sensitive search by package name and a range of versions.
--
-- We get back any number of versions of the specified package name, all
-- satisfying the version range constraint.
--
-- Additionally, `preferred-versions` (such as version deprecation) are
-- honoured in this lookup, which is the only difference to
-- 'PackageIndex.lookupDependency'
lookupDependency :: SourcePackageDb -> PackageName -> VersionRange -> [SourcePackage PackageLocation]
lookupDependency sourceDb pname version =
    filterPreferredVersions pref $ PackageIndex.lookupDependency (packageIndex sourceDb) pname version
  where
    pref = Map.lookup pname (packagePreferences sourceDb)

-- | Does a case-sensitive search by package name.
--
-- Additionally, `preferred-versions` (such as version deprecation) are
-- honoured in this lookup, which is the only difference to
-- 'PackageIndex.lookupPackageName'
lookupPackageName :: SourcePackageDb -> PackageName -> [SourcePackage PackageLocation]
lookupPackageName sourceDb pname =
    filterPreferredVersions pref $ PackageIndex.lookupPackageName (packageIndex sourceDb) pname
  where
    pref = Map.lookup pname (packagePreferences sourceDb)

-- | @filterPreferredVersions 'range' 'versions'@.
-- If a 'range' is given, only keep versions that satisfy the range.
-- If 'range' is 'Nothing', all versions are kept.
--
-- The 'range' is expected to be obtained from the 'SourcePackageDb.packagePreferences'.
filterPreferredVersions :: Maybe VersionRange -> [SourcePackage PackageLocation] -> [SourcePackage PackageLocation]
filterPreferredVersions Nothing versions = versions
filterPreferredVersions (Just range) versions = filter ((`withinRange` range) . packageVersion) versions
