-- | Where latti keeps things outside the project.
--
-- latti has its own cache root, holding the store, the build logs and the
-- cached Setup executables. It is kept apart from cabal's: the plans latti
-- computes are close to cabal-install's but not identical, and a store entry
-- must never be shared between two tools that might disagree on what its hash
-- means.
--
-- The package cache (the Hackage index and downloaded tarballs) is the
-- exception: it is cabal's, located exactly as cabal-install locates it, so
-- that the two tools share one index and one set of downloads. Its contents
-- are verified by hash, so sharing is safe.
module Latti.Directories (
    defaultLattiCacheDir,
    defaultStoreDir,
    defaultLogsDir,
    defaultSetupExeCacheDir,
    defaultPackageCacheDir,
) where

import System.Directory (
    XdgDirectory (..),
    doesDirectoryExist,
    doesFileExist,
    getAppUserDataDirectory,
    getXdgDirectory,
 )
import System.Environment (lookupEnv)
import System.FilePath ((</>))

-- | latti's cache root: @LATTI_CACHE_DIR@ if set, otherwise the XDG cache
-- directory @latti@ (on Windows, under @%LOCALAPPDATA%@).
defaultLattiCacheDir :: IO FilePath
defaultLattiCacheDir = do
    mDir <- lookupEnv "LATTI_CACHE_DIR"
    case mDir of
        Just dir | not (null dir) -> return dir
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

-- | cabal-install's package cache, found the way cabal-install finds it:
-- @$CABAL_DIR/packages@ if @CABAL_DIR@ is set; @~/.cabal/packages@ if
-- @~/.cabal@ exists and there is no XDG cabal config file (cabal's backward
-- compatibility rule); otherwise the XDG cache directory @cabal/packages@.
defaultPackageCacheDir :: IO FilePath
defaultPackageCacheDir = do
    mDir <- lookupEnv "CABAL_DIR"
    case mDir of
        Just dir | not (null dir) -> return (dir </> "packages")
        _ -> do
            dotCabal <- getAppUserDataDirectory "cabal"
            dotCabalExists <- doesDirectoryExist dotCabal
            xdgConfigExists <- doesFileExist =<< getXdgDirectory XdgConfig ("cabal" </> "config")
            if dotCabalExists && not xdgConfigExists
                then return (dotCabal </> "packages")
                else getXdgDirectory XdgCache ("cabal" </> "packages")
