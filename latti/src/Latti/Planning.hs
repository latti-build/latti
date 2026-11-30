{-# LANGUAGE ScopedTypeVariables #-}

-- | What planning keeps between runs (DESIGN.md §11, "Planning tasks"):
-- the engine's database of planning tasks, which is their traces, their
-- values and the stamps of the files they read, and the register that
-- says which @latti@ is running.
--
-- The database is one file of the project's cache directory, beside the
-- actions' traces ("Latti.Build") and until the store of DESIGN.md §9
-- holds both. Its encoding is the engine's.
module Latti.Planning (
    -- * The database
    planningFile,
    loadPlanning,
    savePlanning,

    -- * The running latti
    runningLatti,
) where

import Control.Exception (IOException, try)
import Data.Time.Clock.POSIX (getPOSIXTime)
import System.Directory (createDirectoryIfMissing)
import System.Directory.OsPath (getFileSize, getModificationTime)
import System.Environment (getExecutablePath)
import System.FilePath (takeDirectory)

import Distribution.Client.DistDirLayout (DistDirLayout (..))
import Latti.Engine.Digest (hashDigests, hashString)
import Latti.Engine.Task (Source, TaskDatabase, emptyTaskDatabase, loadTaskDatabase, saveTaskDatabase, valueSource)
import Latti.Logger (Logger, logWarn)
import Latti.Path (fromFilePath)
import Latti.Version (versionLine)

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
