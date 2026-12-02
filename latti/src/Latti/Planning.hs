{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | What planning keeps between runs (DESIGN.md §11, "Planning tasks"):
-- the engine's database of planning tasks, which is their traces, their
-- values and the stamps of the files they read, the register that says
-- which @latti@ is running, and the toolchain's installation, the input
-- the toolchain is probed from ("Latti.Toolchain").
--
-- Planning is one session ('Planning') over the keys of its stages
-- ("Latti.TargetGraph"), opened where the workspace is read and kept once
-- the configured target graph is made, so that what the stages computed
-- is written once.
--
-- The database is one file of the project's cache directory, beside the
-- actions' traces ("Latti.Build") and until the store of DESIGN.md §9
-- holds both. Its encoding is the engine's.
module Latti.Planning (
    -- * The session
    Planning (..),
    openPlanning,
    setRegisters,
    setPackageOptions,
    setToolchainSettings,
    keepPlanning,

    -- * The database
    planningFile,
    loadPlanning,
    savePlanning,

    -- * The running latti
    runningLatti,
) where

import Control.Exception (IOException, throwIO, try)
import Control.Monad (when)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List (intercalate)
import qualified Data.Set as Set
import Data.Time.Clock.POSIX (getPOSIXTime)
import System.Directory (createDirectoryIfMissing)
import System.Directory.OsPath (getFileSize, getModificationTime)
import System.Environment (getExecutablePath)
import System.FilePath (takeDirectory)

import Distribution.Client.DistDirLayout (DistDirLayout (..))
import Latti.Engine.Digest (hashDigests, hashString)
import Latti.Engine.Task (Session, Source, TaskDatabase, computed, emptyTaskDatabase, loadTaskDatabase, resumeSession, saveTaskDatabase, sessionDatabase, valueSource)
import Latti.Logger (Logger, logDebug, logWarn)
import Latti.Resolution (Registers)
import Latti.TargetGraph (Key, Options, planningTasks)
import Latti.Path (fromFilePath)
import Latti.Toolchain (ToolchainSettings, installation)
import Latti.Version (versionLine)

-- | Planning under way: the session of its stages, the database it
-- started from, and the registers and the toolchain's settings once they
-- are known.
data Planning = Planning
    { planningSession :: Session Key
    , planningKept :: TaskDatabase
    , planningRegisters :: IORef (Maybe Registers)
    , planningPackageOptions :: IORef (Maybe Options)
    , planningToolchainSettings :: IORef (Maybe ToolchainSettings)
    }

-- | Start planning from what the last run kept.
openPlanning :: Logger -> DistDirLayout -> IO Planning
openPlanning logger layout@DistDirLayout{distProjectRootDirectory, distProjectFile} = do
    kept <- loadPlanning logger layout
    registers <- newIORef Nothing
    options <- newIORef Nothing
    settings <- newIORef Nothing
    let known what ref = readIORef ref >>= maybe (throwIO (userError (what ++ " was read before it was known"))) return
        tasks =
            planningTasks
                runningLatti
                (installation logger (known "the toolchain's settings" settings))
                distProjectRootDirectory
                (distProjectFile "")
                (known "a planning register" registers)
                (known "the package options" options)
    session <- resumeSession tasks kept
    return
        Planning
            { planningSession = session
            , planningKept = kept
            , planningRegisters = registers
            , planningPackageOptions = options
            , planningToolchainSettings = settings
            }

-- | Give planning the registers, once the first stage says what they are.
setRegisters :: Planning -> Registers -> IO ()
setRegisters Planning{planningRegisters} = writeIORef planningRegisters . Just

-- | Give planning the package options, once the project's configuration
-- is known.
setPackageOptions :: Planning -> Options -> IO ()
setPackageOptions Planning{planningPackageOptions} = writeIORef planningPackageOptions . Just

-- | Give planning the settings that choose the toolchain's programs, once
-- the project's configuration is known.
setToolchainSettings :: Planning -> ToolchainSettings -> IO ()
setToolchainSettings Planning{planningToolchainSettings} = writeIORef planningToolchainSettings . Just

-- | Keep what the session computed for the next run. A session that
-- computed nothing and digested no file anew keeps what it started from,
-- and writes nothing.
keepPlanning :: Logger -> DistDirLayout -> Planning -> IO ()
keepPlanning logger layout Planning{planningSession, planningKept} = do
    -- In the order of their names as text, which is the set's.
    tasks <- computed planningSession
    logDebug logger $
        if Set.null tasks
            then "Planning stands: no planning task computed."
            else "Planning tasks computed: " ++ intercalate ", " (map show (Set.toList tasks))
    keeping <- sessionDatabase planningSession
    when (keeping /= planningKept) (savePlanning layout keeping)

-- | Where the planning database lives.
planningFile :: DistDirLayout -> FilePath
planningFile layout = distProjectCacheFile layout "planning"

-- | What the last run's planning kept; nothing when there is no file, or
-- when it cannot be read, which costs one planning from nothing and a
-- warning.
loadPlanning :: Logger -> DistDirLayout -> IO TaskDatabase
loadPlanning logger layout = do
    r <- loadTaskDatabase =<< fromFilePath (planningFile layout)
    case r of
        Right db -> return db
        Left err -> do
            logWarn logger ("Cannot read " ++ planningFile layout ++ " (" ++ err ++ "); planning from nothing.")
            return emptyTaskDatabase

-- | Keep planning's database for the next run.
savePlanning :: DistDirLayout -> TaskDatabase -> IO ()
savePlanning layout db = do
    createDirectoryIfMissing True (takeDirectory (planningFile layout))
    file <- fromFilePath (planningFile layout)
    saveTaskDatabase file db

-- | The register of the running @latti@, which every planning task needs
-- (DESIGN.md §11): a task that another @latti@ computed is computed
-- again.
--
-- What tells one @latti@ from another is its version line and a
-- fingerprint of its executable, which is its path, its size and its
-- modification time. The version alone would not do: every build of a
-- development version has one version, and a @latti@ built again from
-- changed sources has to plan from nothing too. The executable is not
-- read, as the toolchain's programs are not ("Latti.Toolchain"): a copy
-- of it elsewhere, or with another time, is another @latti@, which costs
-- one planning from nothing.
--
-- A @latti@ that cannot find its own executable stands for no other,
-- itself in a later run included: the time takes the fingerprint's
-- place, and every run of it plans from nothing.
runningLatti :: Source ()
runningLatti = () <$ valueSource (hashDigests . map hashString) which
  where
    which :: IO [String]
    which = do
        found <- try $ do
            path <- getExecutablePath
            file <- fromFilePath path
            modified <- getModificationTime file
            size <- getFileSize file
            return [path, show size, show modified]
        (versionLine :) <$> case found of
            Right fingerprint -> return fingerprint
            Left (_ :: IOException) -> (\now -> ["unknown", show now]) <$> getPOSIXTime
