{-# LANGUAGE DeriveGeneric #-}

module Distribution.Client.Types.PackageLocation (
    PackageLocation (..),
    FetchedSource (..),
) where

import Distribution.Types.PackageId (PackageId)

import Data.Binary (Binary)
import Distribution.Client.Types.Repo
import Distribution.Pretty
import Distribution.Utils.Structured (Structured)
import GHC.Generics (Generic)

-- | Where a package's source comes from. This identifies the source and
-- nothing else: where a fetched copy lives on disk is not part of it. That
-- path follows from the location ('Distribution.Client.FetchUtils'), and
-- fetching returns it as a 'FetchedSource'.
data PackageLocation
    = -- | An unpacked package in the given dir, or current dir
      LocalUnpackedPackage FilePath
    | -- | A package available as a tarball from a repository.
      --
      -- It may be from a local repository or from a remote repository, with a
      -- locally cached copy. ie a package available from hackage
      RepoTarballPackage Repo PackageId
    deriving (Eq, Generic, Ord, Show)

instance Pretty PackageLocation where
    pretty (LocalUnpackedPackage fp) = showFilePath fp
    pretty (RepoTarballPackage repo pid) = pretty pid <> showToken "@" <> pretty (repoName repo)

instance Binary PackageLocation
instance Structured PackageLocation

-- | A package's source on disk, as the builder needs it: a directory to
-- build in place, or a tarball to unpack first.
data FetchedSource
    = SourceDirectory FilePath
    | SourceTarball FilePath
    deriving (Eq, Show)
