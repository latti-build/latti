-- | The version of the running @latti@.
module Latti.Version (
    lattiVersion,
    versionLine,
) where

import Data.Version (showVersion)
import Distribution.Pretty (prettyShow)
import Distribution.System (buildPlatform)
import Distribution.Version (Version, mkVersion')
import System.Info (fullCompilerVersion)

import qualified Paths_latti as PackageInfo

-- | The version of the running @latti@.
lattiVersion :: Version
lattiVersion = mkVersion' PackageInfo.version

-- | What @latti --version@ prints: the version, and the compiler and
-- platform this @latti@ was built with and for, as uv names its target
-- (@DESIGN.md@ §13): @latti 0.1.0.0 (ghc-9.12.2, x86_64-linux)@. Enough
-- to tell two builds apart in a bug report, from facts the build already
-- has, without a commit hash it would have to be told.
versionLine :: String
versionLine =
    "latti " ++ prettyShow lattiVersion
        ++ " (ghc-" ++ showVersion fullCompilerVersion ++ ", " ++ prettyShow buildPlatform ++ ")"
