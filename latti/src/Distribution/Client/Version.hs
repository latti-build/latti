-- | Provides the version number of @latti@.
--
-- cabal-install's module of the same name, without the compiler and git
-- information that only its @--version@ output used. The name
-- 'cabalInstallVersion' is kept because the HTTP user agent and @plan.json@
-- refer to it.
module Distribution.Client.Version (
    cabalInstallVersion,
) where

import Distribution.Version

import qualified Paths_latti as PackageInfo

-- | The version of the running @latti@.
cabalInstallVersion :: Version
cabalInstallVersion = mkVersion' PackageInfo.version
