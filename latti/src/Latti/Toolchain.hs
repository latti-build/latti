{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | The toolchain: what latti learns about this machine by running its
-- programs (DESIGN.md §8, "Toolchain probes"; §10). The compiler's
-- properties (@ghc --info@, its supported languages), the version of every
-- known program (@alex --version@, @pkg-config --version@, ...), the
-- global package db (@ghc-pkg dump@) and what @pkg-config@ knows. None of
-- it is an action, and none of it is a function of the plan; it is a fact
-- about the machine.
--
-- The probe is an input of planning (DESIGN.md §11, "Planning tasks"),
-- digested by the installation's fingerprint, in two parts that planning
-- checks one after the other ("Latti.Resolution"):
--
-- * the installation ('installation'): the settings that choose the
--   programs, and where a search of the search path finds each known
--   program, which takes a look at the file system and runs nothing;
--
-- * a stamp of each file the answer came from ('installationFile'): the
--   programs found, the package db files and the @pkg-config@
--   directories, which the probe names.
--
-- The directories of the search path are not stamped: a change to one
-- that leaves every program where it was moves nothing the probe found,
-- and the search says whether one moved.
module Latti.Toolchain (
    Toolchain (..),

    -- * The installation
    ToolchainSettings,
    toolchainSettings,
    Installation (..),
    installation,
    installationFile,

    -- * A check of the configuration
    BadPerPackageCompilerPaths (..),
) where

import Latti.Engine.Digest (hashLazyBytes)
import Latti.Engine.Task (Source, source)
import Latti.Logger (Logger, logDebug, nullLogger)

import qualified Distribution.Client.IndexUtils as IndexUtils
import Distribution.Client.ProjectConfig.Types (MapLast (..), MapMappend (..), PackageConfig (..), ProjectConfig (..), ProjectConfigShared (..))
import Distribution.Solver.Types.PkgConfigDb (PkgConfigDb, getPkgConfigDbDirs, readPkgConfigDb)

import Distribution.Compiler (CompilerFlavor)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (Compiler, PackageDBCWD, coercePackageDBStack)
import qualified Distribution.Simple.Configure as Cabal
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import Distribution.Simple.Program (ProgramDb, builtinPrograms, defaultProgramDb, programFindLocation, programId, programName, programPath, restoreProgramDb, userSpecifyPaths)
import Distribution.Simple.Program.Db (clearUnconfiguredPrograms, configureAllKnownPrograms, configuredPrograms, getProgramSearchPath, knownPrograms, prependProgramSearchPath)
import Distribution.Simple.Program.Find (findProgramOnSearchPath, getSystemSearchPath)
import Distribution.Simple.Setup (flagToMaybe)
import Distribution.Simple.Utils (doesExecutableExist, ordNub)
import Distribution.System (Platform)
import Distribution.Types.PackageName (PackageName)
import Distribution.Utils.NubList (fromNubList)

import Control.Exception (Exception (..), IOException, throwIO, try)
import Data.Binary (Binary, encode)
import qualified Data.Map as Map
import qualified Data.Set as Set
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import GHC.Generics (Generic)
import System.Directory (doesDirectoryExist, doesFileExist, getFileSize, getModificationTime)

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

-- | The settings that choose the programs: the compiler flags, the search
-- path, and the configuration's program paths, extra paths and package
-- dbs, which no input sets. The names of the programs a package gives a
-- path of its own are here for 'BadPerPackageCompilerPaths'.
data ToolchainSettings = ToolchainSettings
    { settingsFlavor :: Maybe CompilerFlavor
    , settingsCompilerPath :: Maybe FilePath
    , settingsPkgPath :: Maybe FilePath
    , settingsSearchPath :: [FilePath]
    , settingsProgramPaths :: [(String, FilePath)]
    , settingsExtraPaths :: [FilePath]
    , settingsPackageDBs :: [Maybe PackageDBCWD]
    , settingsPackagePrograms :: [(PackageName, [String])]
    }
    deriving (Generic, Binary)

-- | The settings of a project's configuration, with the search path of
-- this invocation.
toolchainSettings :: ProjectConfig -> IO ToolchainSettings
toolchainSettings
    ProjectConfig
        { projectConfigShared =
            ProjectConfigShared{projectConfigHcFlavor, projectConfigHcPath, projectConfigHcPkg, projectConfigProgPathExtra, projectConfigPackageDBs}
        , projectConfigLocalPackages = PackageConfig{packageConfigProgramPaths, packageConfigProgramPathExtra}
        , projectConfigSpecificPackage
        } = do
        searchPath <- getSystemSearchPath
        return
            ToolchainSettings
                { settingsFlavor = flagToMaybe projectConfigHcFlavor
                , settingsCompilerPath = flagToMaybe projectConfigHcPath
                , settingsPkgPath = flagToMaybe projectConfigHcPkg
                , settingsSearchPath = searchPath
                , settingsProgramPaths = Map.toList (getMapLast packageConfigProgramPaths)
                , -- The shared ones first.
                  settingsExtraPaths = fromNubList projectConfigProgPathExtra ++ fromNubList packageConfigProgramPathExtra
                , settingsPackageDBs = projectConfigPackageDBs
                , settingsPackagePrograms =
                    [ (name, Map.keys (getMapLast paths))
                    | (name, PackageConfig{packageConfigProgramPaths = paths}) <- Map.toList (getMapMappend projectConfigSpecificPackage)
                    ]
                }

-- | What the probe found, and the files its answer came from.
data Installation = Installation
    { installationToolchain :: Toolchain
    , installationFiles :: [FilePath]
    -- ^ The programs found, the package db files and the @pkg-config@
    -- directories.
    }

-- | The installation the settings choose. Its digest is the settings and
-- where each program is found; its value is the probe, run when a task
-- that computes reads it.
installation :: Logger -> IO ToolchainSettings -> Source Installation
installation logger getSettings = source $ \_ -> do
    settings <- getSettings
    found <- locate settings
    return (hashLazyBytes (encode (settings, found)), probe logger settings)

-- | Where the probe would find each program, by the search it makes and
-- without running one: every known program by its own name, in the order
-- of their names, which is the program db's, and each program the
-- settings name, by that name. 'Nothing' for one that is not found.
locate :: ToolchainSettings -> IO [(String, Maybe FilePath)]
locate settings = do
    progdb <- searching settings nullLogger
    let searchPath = getProgramSearchPath progdb
    known <- sequence [(,) (programName prog) . fmap fst <$> programFindLocation prog nullLogger searchPath | (prog, _) <- knownPrograms progdb]
    given <- sequence [(,) path <$> named searchPath path | path <- givenPaths]
    return (known ++ given)
  where
    givenPaths = concat [maybe [] pure (settingsCompilerPath settings), maybe [] pure (settingsPkgPath settings), map snd (settingsProgramPaths settings)]
    -- As a path the configuration gives is found: where it is, if it is
    -- there, or else on the search path.
    named searchPath path = do
        here <- doesExecutableExist path
        if here then return (Just path) else fmap fst <$> findProgramOnSearchPath nullLogger searchPath path

-- | The program db before any program is found: the extra paths ahead
-- of the search path, and the program paths the configuration gives.
searching :: ToolchainSettings -> Logger -> IO ProgramDb
searching ToolchainSettings{settingsProgramPaths, settingsExtraPaths} logger =
    userSpecifyPaths settingsProgramPaths <$> prependProgramSearchPath logger settingsExtraPaths [] defaultProgramDb

-- | Run the programs: what the installation is.
probe :: Logger -> ToolchainSettings -> IO Installation
probe logger settings@ToolchainSettings{settingsFlavor, settingsCompilerPath, settingsPkgPath, settingsPackageDBs, settingsPackagePrograms} = do
    logDebug logger "Probing the toolchain: the compiler, the programs, the package db, pkg-config..."
    progdb0 <- searching settings logger
    (compiler, platform, hcProgDb) <- Cabal.configCompiler settingsFlavor settingsCompilerPath progdb0 logger
    -- The compiler's own tools (ar, ld, ...) are added as unconfigured
    -- programs, found relative to the compiler. Planning keeps configured
    -- programs only (the 'Binary' instance of 'ProgramDb' drops the
    -- others), so the fresh result is normalised the same way, and a
    -- probed run and a run that reads what planning kept see one
    -- toolchain.
    progdb1 <- Cabal.configCompilerProgDb logger compiler (clearUnconfiguredPrograms hcProgDb) settingsPkgPath
    checkBadPerPackageCompilerPaths (map programId (configuredPrograms progdb1)) settingsPackagePrograms
    progdb <- restoreProgramDb builtinPrograms . clearUnconfiguredPrograms <$> configureAllKnownPrograms logger progdb1
    let dbs = Cabal.interpretPackageDbFlags False settingsPackageDBs
    installed <- IndexUtils.getInstalledPackages logger compiler dbs progdb
    dbFiles <- Cabal.getInstalledPackagesMonitorFiles logger compiler Nothing (coercePackageDBStack dbs) progdb platform
    pkgConfigDirs <- getPkgConfigDbDirs logger progdb
    pkgConfig <- readPkgConfigDb logger progdb
    return
        Installation
            { installationToolchain =
                Toolchain
                    { toolchainCompiler = compiler
                    , toolchainPlatform = platform
                    , toolchainPrograms = progdb
                    , toolchainInstalled = installed
                    , toolchainPkgConfig = pkgConfig
                    }
            , installationFiles = ordNub (map programPath (configuredPrograms progdb) ++ dbFiles ++ pkgConfigDirs)
            }

-- | A file or directory the installation's answer came from, digested by
-- its stamp: its modification time and, for a file, its size. It is not
-- read: a program is large, and one replaced by another has another
-- stamp. One that does not exist has a digest too.
installationFile :: FilePath -> Source ()
installationFile path = source $ \_ -> do
    s <- stamp path
    return (hashLazyBytes (encode s), return ())

-- | Modification time in nanoseconds since the epoch, and a file's size;
-- 'Nothing' for a path that does not exist.
stamp :: FilePath -> IO (Maybe (Integer, Maybe Integer))
stamp path = do
    isFile <- doesFileExist path
    isDir <- doesDirectoryExist path
    r <- try $ do
        modified <- getModificationTime path
        size <- if isFile then Just <$> getFileSize path else return Nothing
        return (floor (utcTimeToPOSIXSeconds modified * 1000000000), size)
    return $ case r of
        Right s | isFile || isDir -> Just s
        Right _ -> Nothing
        Left (_ :: IOException) -> Nothing

-- | The configuration gives a package a path of its own for a program the
-- compiler uses, which every package has to share.
newtype BadPerPackageCompilerPaths
    = BadPerPackageCompilerPaths [(PackageName, String)]
    deriving (Show)

instance Exception BadPerPackageCompilerPaths where
    displayException (BadPerPackageCompilerPaths ps) = case ps of
        (pkgname, progname) : _ ->
            "The path to the compiler program (or programs used by the compiler) "
                ++ "cannot be specified on a per-package basis (i.e. setting the '"
                ++ progname
                ++ "-location' for package '"
                ++ prettyShow pkgname
                ++ "'). All packages have to use the same compiler."
        [] -> "BadPerPackageCompilerPaths"

-- | Throws 'BadPerPackageCompilerPaths' when a package names one of the
-- compiler's programs, which are known only once the compiler is.
checkBadPerPackageCompilerPaths :: [String] -> [(PackageName, [String])] -> IO ()
checkBadPerPackageCompilerPaths compilerPrograms packagePrograms =
    case [ (pkgname, progname)
         | let names = Set.fromList compilerPrograms
         , (pkgname, prognames) <- packagePrograms
         , progname <- prognames
         , progname `Set.member` names
         ] of
        [] -> return ()
        ps -> throwIO (BadPerPackageCompilerPaths ps)
