-- | Where latti keeps things outside the project.
--
-- latti has its own cache root, holding the package cache (the Hackage index
-- and downloaded tarballs) and the build logs. Nothing is shared with
-- cabal-install: the package cache holds files the two tools write in
-- different formats, and each rewrote the other's index cache
-- (@01-index.cache@) when they shared it. There is no store: every unit
-- builds under the project's build directory (DESIGN.md §17, 2026-10-15).
module Latti.Directories (
    defaultLattiCacheDir,
    defaultLogsDir,
    defaultPackageCacheDir,
) where

import System.Directory (
    XdgDirectory (..),
    getXdgDirectory,
    makeAbsolute,
 )
import System.Environment (lookupEnv)
import System.FilePath ((</>))

-- | latti's cache root: @LATTI_CACHE_DIR@ if set, otherwise the XDG cache
-- directory @latti@ (on Windows, under @%LOCALAPPDATA%@). Always absolute,
-- so that nothing depends on where latti was started.
defaultLattiCacheDir :: IO FilePath
defaultLattiCacheDir = do
    mDir <- lookupEnv "LATTI_CACHE_DIR"
    case mDir of
        Just dir | not (null dir) -> makeAbsolute dir
        _ -> getXdgDirectory XdgCache "latti"

-- | Build logs of the units that are not the project's own.
defaultLogsDir :: IO FilePath
defaultLogsDir = (</> "logs") <$> defaultLattiCacheDir

-- | The Hackage index and downloaded package tarballs.
defaultPackageCacheDir :: IO FilePath
defaultPackageCacheDir = (</> "packages") <$> defaultLattiCacheDir
