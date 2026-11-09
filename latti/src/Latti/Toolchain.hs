{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}

-- | The toolchain: what latti learns about this machine by running its
-- programs (DESIGN.md §8, "Toolchain probes"; §10). The compiler's
-- properties (@ghc --info@, its supported languages), the version of every
-- known program (@alex --version@, @pkg-config --version@, ...), the
-- global package db (@ghc-pkg dump@) and what @pkg-config@ knows. None of
-- it is an action, and none of it is a function of the plan; it is a fact
-- about the machine, found once and kept between runs.
--
-- The memo is one record under a fingerprint of the installation: the
-- settings that choose the programs (the compiler flags, the search path,
-- and the configuration's program paths and package dbs, which no input
-- sets) and a stamp of every file and directory the answer came from (the
-- programs found, the directories searched, the package dbs, the
-- @pkg-config@ directories). A run whose fingerprint matches reads the
-- record; any other probes again. This is
-- latti's one planning cache, where cabal-install has its @Rebuild@
-- monad: the plan itself is cheap to recompute, and the lock holds the
-- solver's output.
module Latti.Toolchain (
    Toolchain (..),
    probeToolchain,
) where

import Latti.Logger (Logger, logDebug)

import Distribution.Client.DistDirLayout (DistDirLayout (..))
import qualified Distribution.Client.IndexUtils as IndexUtils
import Distribution.Client.ProjectConfig (checkBadPerPackageCompilerPaths)
import Distribution.Client.ProjectConfig.Types (MapLast (..), MapMappend (..), PackageConfig (..), ProjectConfig (..), ProjectConfigShared (..))
import Distribution.Solver.Types.PkgConfigDb (PkgConfigDb, getPkgConfigDbDirs, readPkgConfigDb)

import Distribution.Compiler (CompilerFlavor)
import Distribution.Simple.Compiler (Compiler, PackageDBCWD, coercePackageDBStack)
import qualified Distribution.Simple.Configure as Cabal
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import Distribution.Simple.Program (ProgramDb, builtinPrograms, defaultProgramDb, programPath, restoreProgramDb, userSpecifyPaths)
import Distribution.Simple.Program.Db (clearUnconfiguredPrograms, configureAllKnownPrograms, configuredPrograms, prependProgramSearchPath)
import Distribution.Simple.Program.Find (getSystemSearchPath)
import Distribution.Simple.Setup (flagToMaybe)
import Distribution.Simple.Utils (ordNub)
import Distribution.System (Platform)
import Distribution.Utils.NubList (fromNubList)

import Control.Exception (IOException, try)
import Data.Binary (Binary, decodeOrFail, encode)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Map as Map
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Data.Word (Word32)
import GHC.Generics (Generic)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, getFileSize, getModificationTime, renameFile)
import System.FilePath ((<.>))

-- | What the probes found.
data Toolchain = Toolchain
    { toolchainCompiler :: Compiler
    , toolchainPlatform :: Platform
    , toolchainPrograms :: ProgramDb
    -- ^ Every known program, configured where it was found.
    , toolchainInstalled :: InstalledPackageIndex
    -- ^ The packages of the compiler's global package db.
    , toolchainPkgConfig :: Maybe PkgConfigDb
    -- ^ What @pkg-config@ knows, when there is one.
    }
    deriving (Generic, Binary)

-- | The settings that choose the programs.
data Key = Key
    { keyFlavor :: Maybe CompilerFlavor
    , keyCompilerPath :: Maybe FilePath
    , keyPkgPath :: Maybe FilePath
    , keySearchPath :: [FilePath]
    , keyProgramPaths :: [(String, FilePath)]
    , keyExtraPaths :: [FilePath]
    , keyPackageDBs :: [Maybe PackageDBCWD]
    }
    deriving (Eq, Generic, Binary)

-- | What a file or directory looked like: modification time in nanoseconds
-- since the epoch, and a file's size.
data Stamp = Stamp Integer (Maybe Integer)
    deriving (Eq, Generic, Binary)

-- | The record on disk: the fingerprint and the toolchain it fingerprints.
data Record = Record
    { recordKey :: Key
    , recordStamps :: [(FilePath, Maybe Stamp)]
    , recordToolchain :: Toolchain
    }
    deriving (Generic, Binary)

-- | Bumped when the encoding changes; an older record is probed over.
recordFormat :: Word32
recordFormat = 1

-- | The toolchain of this project, from the record when the fingerprint
-- matches, else probed and recorded.
probeToolchain :: Logger -> DistDirLayout -> ProjectConfig -> IO Toolchain
probeToolchain
    logger
    DistDirLayout{distProjectCacheFile, distProjectCacheDirectory}
    ProjectConfig
        { projectConfigShared =
            ProjectConfigShared{projectConfigHcFlavor, projectConfigHcPath, projectConfigHcPkg, projectConfigProgPathExtra, projectConfigPackageDBs}
        , projectConfigLocalPackages = PackageConfig{packageConfigProgramPaths, packageConfigProgramPathExtra}
        , projectConfigSpecificPackage
        } = do
        searchPath <- getSystemSearchPath
        let key =
                Key
                    { keyFlavor = flagToMaybe projectConfigHcFlavor
                    , keyCompilerPath = flagToMaybe projectConfigHcPath
                    , keyPkgPath = flagToMaybe projectConfigHcPkg
                    , keySearchPath = searchPath
                    , keyProgramPaths = Map.toList (getMapLast packageConfigProgramPaths)
                    , keyExtraPaths = extraPaths
                    , keyPackageDBs = projectConfigPackageDBs
                    }
            file = distProjectCacheFile "toolchain"
        recorded <- readRecord file
        case recorded of
            Just Record{recordKey, recordStamps, recordToolchain} | recordKey == key -> do
                now <- stamps (map fst recordStamps)
                if now == recordStamps
                    then return recordToolchain
                    else probe key file
            _ -> probe key file
      where
        -- The configuration's extra program paths, the shared ones first;
        -- no input sets either.
        extraPaths = fromNubList projectConfigProgPathExtra ++ fromNubList packageConfigProgramPathExtra

        probe key file = do
            logDebug logger "Probing the toolchain: the compiler, the programs, the package db, pkg-config..."
            progdb0 <-
                userSpecifyPaths (Map.toList (getMapLast packageConfigProgramPaths))
                    <$> prependProgramSearchPath logger extraPaths [] defaultProgramDb
            (compiler, platform, hcProgDb) <- Cabal.configCompiler (keyFlavor key) (keyCompilerPath key) progdb0 logger
            -- The compiler's own tools (ar, ld, ...) are added as
            -- unconfigured programs, found relative to the compiler. The
            -- record on disk keeps configured programs only (the 'Binary'
            -- instance drops the others and restores the builtins when
            -- read), so the fresh result is normalised the same way, and a
            -- probed run and a recorded run see one toolchain.
            progdb1 <- Cabal.configCompilerProgDb logger compiler (clearUnconfiguredPrograms hcProgDb) (keyPkgPath key)
            checkBadPerPackageCompilerPaths (configuredPrograms progdb1) (getMapMappend projectConfigSpecificPackage)
            progdb <- restoreProgramDb builtinPrograms . clearUnconfiguredPrograms <$> configureAllKnownPrograms logger progdb1
            let dbs = Cabal.interpretPackageDbFlags False (keyPackageDBs key)
            installed <- IndexUtils.getInstalledPackages logger compiler dbs progdb
            dbFiles <- Cabal.getInstalledPackagesMonitorFiles logger compiler Nothing (coercePackageDBStack dbs) progdb platform
            pkgConfigDirs <- getPkgConfigDbDirs logger progdb
            pkgConfig <- readPkgConfigDb logger progdb
            -- What the answer came from: the programs found, every directory
            -- a program could appear in ahead of them, the package dbs and
            -- the pkg-config directories.
            let watched =
                    ordNub $
                        map programPath (configuredPrograms progdb)
                            ++ keySearchPath key
                            ++ extraPaths
                            ++ dbFiles
                            ++ pkgConfigDirs
            recordStamps <- stamps watched
            let toolchain =
                    Toolchain
                        { toolchainCompiler = compiler
                        , toolchainPlatform = platform
                        , toolchainPrograms = progdb
                        , toolchainInstalled = installed
                        , toolchainPkgConfig = pkgConfig
                        }
            createDirectoryIfMissing True distProjectCacheDirectory
            writeRecord file Record{recordKey = key, recordStamps, recordToolchain = toolchain}
            return toolchain

-- | A stamp per path, 'Nothing' for one that does not exist.
stamps :: [FilePath] -> IO [(FilePath, Maybe Stamp)]
stamps = mapM (\path -> (path,) <$> stamp path)

stamp :: FilePath -> IO (Maybe Stamp)
stamp path = do
    isFile <- doesFileExist path
    isDir <- doesDirectoryExist path
    r <- try $ do
        modified <- getModificationTime path
        size <- if isFile then Just <$> getFileSize path else return Nothing
        return (Stamp (floor (utcTimeToPOSIXSeconds modified * 1000000000)) size)
    return $ case r of
        Right s | isFile || isDir -> Just s
        Right _ -> Nothing
        Left (_ :: IOException) -> Nothing

-- | The record, or nothing when there is none or it does not decode.
readRecord :: FilePath -> IO (Maybe Record)
readRecord file = do
    exists <- doesFileExist file
    if not exists
        then return Nothing
        else do
            -- Strictly, so the file is closed before 'writeRecord' renames
            -- over it: the decoder does not ask for the end of the file, and
            -- Windows cannot rename over an open one.
            r <- try (LBS.fromStrict <$> BS.readFile file)
            return $ case r of
                Left (_ :: IOException) -> Nothing
                Right bytes -> case decodeOrFail bytes of
                    Right (_, _, (format, record)) | format == recordFormat -> Just record
                    _ -> Nothing

-- | Written to a temporary name first and then over the old record.
writeRecord :: FilePath -> Record -> IO ()
writeRecord file record = do
    let tmp = file <.> "tmp"
    LBS.writeFile tmp (encode (recordFormat, record))
    renameFile tmp file
