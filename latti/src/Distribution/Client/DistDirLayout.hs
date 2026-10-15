{-# LANGUAGE RecordWildCards #-}

-- |
--
-- The layout of the .\/dist\/ directory where cabal keeps all of its state
-- and build artifacts.
module Distribution.Client.DistDirLayout (
    -- * 'DistDirLayout'
    DistDirLayout (..),
    defaultDistDirLayout,
    unitDirectoryName,
    distProjectFileMain,

    -- * 'ProjectRoot'
    ProjectRoot (..),
    defaultProjectFile,

    -- * 'CabalDirLayout'
    CabalDirLayout (..),
    mkCabalDirLayout,
    defaultCabalDirLayout,
) where

import Distribution.Pretty (prettyShow)

import System.FilePath

import Data.Char (isHexDigit)
import Data.List (intercalate)
import Data.Maybe (fromMaybe)
import Distribution.Package (
    PackageId,
    PackageIdentifier,
    UnitId,
 )
import Latti.Directories (
    defaultLogsDir,
 )

-- | The layout of the project state directory. Traditionally this has been
-- called the @dist@ directory.
data DistDirLayout = DistDirLayout
    { distProjectRootDirectory :: FilePath
    -- ^ The root directory of the project. Many other files are relative to
    -- this location (e.g. the @cabal.project@ file).
    , distProjectFile :: String -> FilePath
    -- ^ The @cabal.project@ file and related like @cabal.project.freeze@.
    -- The parameter is for the extension, like \"freeze\", or \"\" for the
    -- main file.
    , distDirectory :: FilePath
    -- ^ The \"dist\" directory, which is the root of where cabal keeps all
    -- its state including the build artifacts from each package we build.
    , distBuildDirectory :: UnitId -> FilePath
    -- ^ A unit's directory: its build, its package db, its executables
    -- and its file monitors' state. One per unit, named by the unit id
    -- ('unitDirectoryName'), every one a sibling of the others under
    -- 'distBuildRootDirectory' (DESIGN.md §17, 2026-10-15).
    , distBuildRootDirectory :: FilePath
    , distDownloadSrcDirectory :: FilePath
    -- ^ The directory under dist where we download tarballs and source
    -- control repos to.
    , distUnpackedSrcDirectory :: PackageId -> FilePath
    -- ^ The directory under dist where we put the unpacked sources of
    -- packages, in those cases where it makes sense to keep the build
    -- artifacts to reduce rebuild times.
    , distUnpackedSrcRootDirectory :: FilePath
    , distProjectCacheFile :: String -> FilePath
    -- ^ The location for project-wide cache files (e.g. state used in
    -- incremental rebuilds).
    , distProjectCacheDirectory :: FilePath
    , distPackageCacheFile :: UnitId -> String -> FilePath
    -- ^ The location for unit-specific cache files (e.g. state used in
    -- incremental rebuilds).
    , distPackageCacheDirectory :: UnitId -> FilePath
    , distSdistFile :: PackageId -> FilePath
    -- ^ The location that sdists are placed by default.
    , distSdistDirectory :: FilePath
    , distTempDirectory :: FilePath
    , distBinDirectory :: FilePath
    , distHaddockOutputDir :: Maybe FilePath
    -- ^ Is needed when `--haddock-output-dir` flag is used.
    }

-- | What latti keeps under its cache root for a project's builds: the
-- build logs of the units that are not the project's own. There is no
-- store: every unit builds under the project's build directory
-- (DESIGN.md §17, 2026-10-15).
newtype CabalDirLayout = CabalDirLayout
    { cabalLogsDirectory :: FilePath
    }

-- | Information about the root directory of the project.
--
-- It can either be an implicit project root in the current dir if no
-- @cabal.project@ file is found, or an explicit root if either
-- the file is found or the project root directory was specified.
data ProjectRoot
    = -- | An implicit project root. It contains the absolute project
      -- root dir.
      ProjectRootImplicit FilePath
    | -- | An explicit project root. It contains the absolute project
      -- root dir and the relative @cabal.project@ file (or explicit override)
      ProjectRootExplicit FilePath FilePath
    | -- | An explicit, absolute project root dir and an explicit, absolute
      -- @cabal.project@ file.
      ProjectRootExplicitAbsolute FilePath FilePath
    deriving (Eq, Show)

defaultProjectFile :: FilePath
defaultProjectFile = "cabal.project"

-- | Make the default 'DistDirLayout' based on the project root dir and
-- optional overrides for the location of the @dist@ directory, the
-- @cabal.project@ file and the documentation directory.
defaultDistDirLayout ::
    -- | the project root
    ProjectRoot ->
    -- | the @dist@ directory (relative to package root)
    Maybe FilePath ->
    -- | the documentation directory
    Maybe FilePath ->
    DistDirLayout
defaultDistDirLayout projectRoot mdistDirectory haddockOutputDir =
    DistDirLayout{..}
  where
    (projectRootDir, projectFile) = case projectRoot of
        ProjectRootImplicit dir -> (dir, dir </> defaultProjectFile)
        ProjectRootExplicit dir file -> (dir, dir </> file)
        ProjectRootExplicitAbsolute dir file -> (dir, file)

    distProjectRootDirectory :: FilePath
    distProjectRootDirectory = projectRootDir

    distProjectFile :: String -> FilePath
    distProjectFile ext = projectFile <.> ext

    distDirectory :: FilePath
    distDirectory =
        distProjectRootDirectory
            </> fromMaybe "dist-latti" mdistDirectory
    -- TODO: switch to just dist at some point, or some other new name

    distBuildRootDirectory :: FilePath
    distBuildRootDirectory = distDirectory </> "build"

    distBuildDirectory :: UnitId -> FilePath
    distBuildDirectory uid = distBuildRootDirectory </> unitDirectoryName uid

    distUnpackedSrcRootDirectory :: FilePath
    distUnpackedSrcRootDirectory = distDirectory </> "src"

    distUnpackedSrcDirectory :: PackageId -> FilePath
    distUnpackedSrcDirectory pkgid =
        distUnpackedSrcRootDirectory
            </> prettyShow pkgid
    -- we shouldn't get name clashes so this should be fine:
    distDownloadSrcDirectory :: FilePath
    distDownloadSrcDirectory = distUnpackedSrcRootDirectory

    distProjectCacheDirectory :: FilePath
    distProjectCacheDirectory = distDirectory </> "cache"

    distProjectCacheFile :: FilePath -> FilePath
    distProjectCacheFile name = distProjectCacheDirectory </> name

    distPackageCacheDirectory :: UnitId -> FilePath
    distPackageCacheDirectory uid = distBuildDirectory uid </> "cache"

    distPackageCacheFile :: UnitId -> String -> FilePath
    distPackageCacheFile uid name = distPackageCacheDirectory uid </> name

    distSdistFile :: PackageIdentifier -> FilePath
    distSdistFile pid = distSdistDirectory </> prettyShow pid <.> "tar.gz"

    distSdistDirectory :: FilePath
    distSdistDirectory = distDirectory </> "sdist"

    distTempDirectory :: FilePath
    distTempDirectory = distDirectory </> "tmp"

    distBinDirectory :: FilePath
    distBinDirectory = distDirectory </> "bin"

    distHaddockOutputDir :: Maybe FilePath
    distHaddockOutputDir = haddockOutputDir

-- | The name of a unit's directory: its unit id, with every hash in it
-- cut to 16 hex digits, as cargo names its units. The platform, the
-- compiler, the optimisation level and a Backpack instantiation are
-- inputs to the hash, so they need no directory of their own, and two
-- configurations of one component get two directories. The full hash
-- stays in the unit id the record carries; the cut one keeps the paths
-- under a unit's directory short, which Windows needs (DESIGN.md §14).
--
-- >>> unitDirectoryName (mkUnitId "latti-0.1.0.0-e-latti-1b0f6579f62fe7824755d6d72467a51aabd0ba0b3fcbfc9f39f1aa94ec139618")
-- "latti-0.1.0.0-e-latti-1b0f6579f62fe782"
unitDirectoryName :: UnitId -> FilePath
unitDirectoryName = intercalate "+" . map (intercalate "-" . map cut . splitOn '-') . splitOn '+' . prettyShow
  where
    cut part
        | length part > 16, all isHexDigit part = take 16 part
        | otherwise = part
    splitOn c str = case break (== c) str of
        (part, []) -> [part]
        (part, _ : rest) -> part : splitOn c rest

defaultCabalDirLayout :: IO CabalDirLayout
defaultCabalDirLayout =
    mkCabalDirLayout Nothing

mkCabalDirLayout ::
    -- | Log directory
    Maybe FilePath ->
    IO CabalDirLayout
mkCabalDirLayout mlogDir = do
    cabalLogsDirectory <-
        maybe defaultLogsDir pure mlogDir
    pure $ CabalDirLayout{..}

-- | Given the 'DistDirLayout''s distProjectFile function, returns the
-- main project file (i.e. cabal.project).
distProjectFileMain :: (String -> FilePath) -> FilePath
distProjectFileMain f = f ""
