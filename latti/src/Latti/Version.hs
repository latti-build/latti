-- | The version of the running @latti@.
module Latti.Version (
    lattiVersion,
) where

import Distribution.Version (Version, mkVersion')

import qualified Paths_latti as PackageInfo

-- | The version of the running @latti@.
lattiVersion :: Version
lattiVersion = mkVersion' PackageInfo.version
