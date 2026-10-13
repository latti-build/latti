-- | Where latti keeps things outside the project.
--
-- latti has its own cache root, holding the package cache (the Hackage index
-- and downloaded tarballs), the store, the build logs and the cached Setup
-- executables. Nothing is shared with cabal-install. A store entry must never
-- be shared between two tools that might disagree on what its hash means, and
-- the package cache holds files the two tools write in different formats:
-- each rewrote the other's index cache (@01-index.cache@) when they shared it.
module Latti.Directories (
    defaultLattiCacheDir,
    defaultStoreDir,
    defaultLogsDir,
    defaultSetupExeCacheDir,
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
-- directory @latti@ (on Windows, under @%LOCALAPPDATA%@). Always absolute:
-- the store's paths end up in registration records and build products,
-- which must not depend on where latti was started.
defaultLattiCacheDir :: IO FilePath
defaultLattiCacheDir = do
    mDir <- lookupEnv "LATTI_CACHE_DIR"
    case mDir of
        Just dir | not (null dir) -> makeAbsolute dir
        _ -> getXdgDirectory XdgCache "latti"

-- | The global store of built packages.
defaultStoreDir :: IO FilePath
defaultStoreDir = (</> "store") <$> defaultLattiCacheDir

-- | Build logs of store packages.
defaultLogsDir :: IO FilePath
defaultLogsDir = (</> "logs") <$> defaultLattiCacheDir

-- | Compiled Setup executables, shared between packages with the same build
-- type, compiler and Cabal version.
defaultSetupExeCacheDir :: IO FilePath
defaultSetupExeCacheDir = (</> "setup-exe-cache") <$> defaultLattiCacheDir

-- | The Hackage index and downloaded package tarballs.
defaultPackageCacheDir :: IO FilePath
defaultPackageCacheDir = (</> "packages") <$> defaultLattiCacheDir
