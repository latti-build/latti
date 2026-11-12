{-# LANGUAGE OverloadedStrings #-}

-- | Where @latti@'s source packages get their package model (DESIGN.md §2):
-- a release of a repository's index, and a workspace package.
--
-- A release's model is pure, so a release nothing reads is never parsed;
-- one the model cannot read is a 'placeholder', a release with nothing in
-- it. A workspace package's model is the file's reading: what the model
-- cannot read is the error, and a field that is no field of cabal's is
-- warned about.
module Latti.Package.Read
  ( indexPackage
  , placeholder
  , modelPackageId
  , workspacePackage
  , warnUnknownFields
  , PackageFileError (..)
  ) where

import Control.Exception (Exception (..))
import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Short as SBS
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.Text as T
import System.FilePath (normalise)

import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Types.PackageName (unPackageName)
import Distribution.Types.Version (versionNumbers)
import Distribution.Utils.Generic (toUTF8BS)

import Latti.Fields.Decode (decode)
import Latti.Fields.Field (Name (..))
import qualified Latti.Fields.Parser as Fields
import Latti.Fields.Position (Position (..))
import Latti.Logger (Logger, logWarn)
import Latti.Package
import Latti.Package.Parse (Validation (..), parsePackage, readPackage)
import Latti.Package.Solver (cabalPackageName, cabalVersion)
import Latti.Package.Warning (unknownFields)

-- | The model of a release of an index, from its @.cabal@ file: the
-- 'placeholder' when the model cannot read the file. That is cabal's
-- answer to a file of a newer @cabal-version@ than it reads, given here to
-- every file the model refuses, one that is not UTF-8 among them
-- (DESIGN.md §14): a release with no component offers nothing a solve can
-- use. Nothing is parsed until the result is read.
indexPackage :: PackageIdentifier -> B.ByteString -> Package
indexPackage pid bytes = case readPackage bytes of
  Success pkg -> pkg
  Failure _ -> placeholder pid

-- | A package's name and version, in @Cabal-syntax@'s types.
modelPackageId :: Package -> PackageIdentifier
modelPackageId pkg = PackageIdentifier (cabalPackageName (packageName pkg)) (cabalVersion (packageVersion pkg))

-- | A release the model cannot read, as cabal's index reader gives one it
-- cannot: the name and version the index files it under, a synopsis that
-- says so, and nothing else. It is what the model reads of the
-- description cabal makes for it, a file of @cabal-version: 1.0@ without a
-- @build-type@, so its build type is Custom.
placeholder :: PackageIdentifier -> Package
placeholder pid =
  Package
    { packageName = PackageName (SBS.toShort (toUTF8BS (unPackageName (pkgName pid))))
    , packageVersion = Version (versionNumbers (pkgVersion pid))
    , packageSpecVersion = SpecVersion [1, 0]
    , packageBuildType = Custom
    , packageSetupDepends = Nothing
    , packageFlags = []
    , packageLibrary = Nothing
    , packageSublibraries = []
    , packageExecutables = []
    , packageTestSuites = []
    , packageBenchmarks = []
    , packageDataFiles = []
    , packageDataDir = PackagePath []
    , packageRevision = 0
    , packageLicense = Nothing
    , packageSynopsis = SBS.toShort (B8.pack placeholderSynopsis)
    , packageDescription = SBS.empty
    , packageAuthor = SBS.empty
    , packageMaintainer = SBS.empty
    , packageCopyright = SBS.empty
    , packageStability = SBS.empty
    , packageHomepage = SBS.empty
    , packageUrl = SBS.empty
    , packageCategory = SBS.empty
    }

-- | cabal's, which is ASCII.
placeholderSynopsis :: String
placeholderSynopsis = "<could not be parsed due to unsupported CABAL spec-version>"

-- | A workspace package's model, from its @.cabal@ file: the model, with
-- every field whose name is no field of cabal's (@build-depend:@), or
-- every error the model finds, which for a file that is not UTF-8 is
-- where it stops being so (DESIGN.md §14). Pure, so that it is a step of planning
-- ("Latti.Workspace"); 'PackageFileError' and 'warnUnknownFields' say
-- the two to the user.
workspacePackage :: B.ByteString -> Either (NonEmpty String) (Package, [Name Position])
workspacePackage bytes = case decode bytes of
  Left invalid -> Left (show invalid :| [])
  Right text -> case parsePackage text of
    Failure errors -> Left errors
    Success pkg -> Right (pkg, either (const []) (unknownFields . fst) (Fields.readFields' text))

-- | Warn about the unknown fields of a workspace package's @.cabal@ file,
-- named as the user named it, with where each is.
warnUnknownFields :: Logger -> FilePath -> [Name Position] -> IO ()
warnUnknownFields logger file unknown =
  unless (null unknown) $
    logWarn logger $
      "The package description file "
        ++ file
        ++ " has warnings: "
        ++ unlines [normalise file ++ ":" ++ show l ++ ":" ++ show c ++ ": Unknown field: " ++ show (T.unpack n) | Name (Position l c) n <- unknown]

-- | A workspace package's @.cabal@ file the model cannot read: the file,
-- and every error found in it.
data PackageFileError = PackageFileError FilePath (NonEmpty String)
  deriving (Show)

instance Exception PackageFileError where
  displayException (PackageFileError file errors) =
    unlines ((heading ++ " parsing cabal file " ++ file ++ ":") : map ("  " ++) (toList errors))
    where
      heading = if length errors == 1 then "Error" else "Errors"
