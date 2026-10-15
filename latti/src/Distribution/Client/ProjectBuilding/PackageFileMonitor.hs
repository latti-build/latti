{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

module Distribution.Client.ProjectBuilding.PackageFileMonitor where

import Distribution.Client.ProjectBuilding.Types
import Distribution.Client.ProjectPlanning
import Distribution.Client.ProjectPlanning.Types
import Distribution.Client.FileMonitor
import Distribution.Client.Types.BuildResults
    ( DocsResult, TestsResult )

import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.Simple.LocalBuildInfo (
    ComponentName (..),
 )
import Distribution.Simple.Utils (removeFileForcibly)

import Data.Function (on)
import Data.Functor (void)
import Data.Set (Set)
import qualified Data.Set as Set
import System.FilePath ((</>))

-----------------------------
-- Package change detection
--

-- | As part of the dry run for local unpacked packages we have to check if the
-- package config or files have changed. That is the purpose of
-- 'PackageFileMonitor' and 'checkPackageFileMonitorChanged'.
--
-- When a package is (re)built, the monitor must be updated to reflect the new
-- state of the package. Because we sometimes build without reconfiguring the
-- state updates are split into two, one for package config changes and one
-- for other changes. This is the purpose of 'updatePackageConfigFileMonitor'
-- and 'updatePackageBuildFileMonitor'.
data PackageFileMonitor = PackageFileMonitor
    { pkgFileMonitorConfig :: FileMonitor ElaboratedConfiguredPackage ()
    , pkgFileMonitorBuild :: FileMonitor (Set ComponentName) BuildResultMisc
    , pkgFileMonitorReg :: FileMonitor FilePath (Maybe [InstalledPackageInfo])
    -- ^ Keyed by the unit's own package db ('Latti.ConcretePlan.unitPackageDB'),
    -- and watching it: a registration stands as long as the db it went into
    -- is there.
    }

-- | This is all the components of the 'BuildResult' other than the
-- @['InstalledPackageInfo']@.
--
-- We have to split up the 'BuildResult' components since they get produced
-- at different times (or rather, when different things change).
type BuildResultMisc = (DocsResult, TestsResult)

-- | The file monitors of a unit, kept in its cache directory
-- ('Latti.ConcretePlan.unitCacheDirectory').
newPackageFileMonitor ::
    FilePath ->
    PackageFileMonitor
newPackageFileMonitor cacheDir =
    PackageFileMonitor
        { pkgFileMonitorConfig =
            FileMonitor
                { fileMonitorCacheFile = cacheDir </> "config"
                , fileMonitorKeyValid = (==) `on` normaliseConfiguredPackage
                , fileMonitorCheckIfOnlyValueChanged = False
                }
        , pkgFileMonitorBuild =
            FileMonitor
                { fileMonitorCacheFile = cacheDir </> "build"
                , fileMonitorKeyValid = \componentsToBuild componentsAlreadyBuilt ->
                    componentsToBuild `Set.isSubsetOf` componentsAlreadyBuilt
                , fileMonitorCheckIfOnlyValueChanged = True
                }
        , pkgFileMonitorReg =
            newFileMonitor (cacheDir </> "registration")
        }

-- | Helper function for 'checkPackageFileMonitorChanged',
-- 'updatePackageConfigFileMonitor' and 'updatePackageBuildFileMonitor'.
--
-- It selects the info from a 'ElaboratedConfiguredPackage' that are used by
-- the 'FileMonitor's (in the 'PackageFileMonitor') to detect value changes.
packageFileMonitorKeyValues ::
    ElaboratedConfiguredPackage ->
    (ElaboratedConfiguredPackage, Set ComponentName)
packageFileMonitorKeyValues elab =
    (elab_config, buildComponents)
  where
    -- The first part is the value used to guard (re)configuring the package.
    -- That is, if this value changes then we will reconfigure.
    -- The ElaboratedConfiguredPackage consists mostly (but not entirely) of
    -- information that affects the (re)configure step. But those parts that
    -- do not affect the configure step need to be nulled out. Those parts are
    -- the specific targets that we're going to build.
    --

    -- Additionally we null out the parts that don't affect the configure step because they're simply
    -- about how tests or benchmarks are run

    -- TODO there may be more things to null here too, in the future.

    elab_config :: ElaboratedConfiguredPackage
    elab_config =
        onConfiguration
            ( \cfg ->
                cfg
                    { cfgBuildHaddocks = False
                    , cfgTestMachineLog = Nothing
                    , cfgTestHumanLog = Nothing
                    , cfgTestShowDetails = Nothing
                    , cfgTestKeepTix = False
                    , cfgTestTestOptions = []
                    , cfgBenchmarkOptions = []
                    }
            )
            ( onTargets
                ( \targets ->
                    targets
                        { targetsBuild = []
                        , targetsTest = []
                        , targetsBench = []
                        }
                )
                elab
            )

    -- The second part is the value used to guard the build step. So this is
    -- more or less the opposite of the first part, as it's just the info about
    -- what targets we're going to build.
    --
    buildComponents :: Set ComponentName
    buildComponents = elabBuildTargetWholeComponents elab

-- | Do all the checks on whether a package has changed and thus needs either
-- rebuilding or reconfiguring and rebuilding.
checkPackageFileMonitorChanged ::
    PackageFileMonitor ->
    ElaboratedConfiguredPackage ->
    FilePath ->
    -- | The unit's own package db.
    FilePath ->
    [BuildStatus] ->
    IO (Either BuildStatusRebuild BuildResult)
checkPackageFileMonitorChanged
    PackageFileMonitor{..}
    pkg
    srcdir
    db
    depsBuildStatus = do
        -- TODO: [nice to have] some debug-level message about file
        -- changes, like rerunIfChanged
        configChanged <-
            checkFileMonitorChanged
                pkgFileMonitorConfig
                srcdir
                pkgconfig
        case configChanged of
            MonitorChanged monitorReason ->
                return (Left (BuildStatusConfigure $ void monitorReason))
            MonitorUnchanged () _
                -- The configChanged here includes the identity of the dependencies,
                -- so depsBuildStatus is just needed for the changes in the content
                -- of dependencies.
                | any buildStatusRequiresBuild depsBuildStatus -> do
                    regChanged <- checkFileMonitorChanged pkgFileMonitorReg srcdir db
                    let mreg = changedToMaybe regChanged
                    return (Left (BuildStatusBuild mreg BuildReasonDepsRebuilt))
                | otherwise -> do
                    buildChanged <-
                        checkFileMonitorChanged
                            pkgFileMonitorBuild
                            srcdir
                            buildComponents
                    regChanged <-
                        checkFileMonitorChanged
                            pkgFileMonitorReg
                            srcdir
                            db
                    let mreg = changedToMaybe regChanged
                    case (buildChanged, regChanged) of
                        (MonitorChanged (MonitoredValueChanged prevBuildComponents), _) ->
                            return (Left (BuildStatusBuild mreg buildReason))
                          where
                            buildReason = BuildReasonExtraTargets prevBuildComponents
                        (MonitorChanged monitorReason, _) ->
                            return (Left (BuildStatusBuild mreg buildReason))
                          where
                            buildReason = BuildReasonFilesChanged $ void monitorReason
                        (MonitorUnchanged _ _, MonitorChanged monitorReason) ->
                            -- this should only happen if the file is corrupt or been
                            -- manually deleted. We don't want to bother with another
                            -- phase just for this, so we'll reregister by doing a build.
                            return (Left (BuildStatusBuild Nothing buildReason))
                          where
                            buildReason = BuildReasonFilesChanged $ void monitorReason
                        (MonitorUnchanged _ _, MonitorUnchanged _ _)
                            | pkgHasEphemeralBuildTargets pkg ->
                                return (Left (BuildStatusBuild mreg buildReason))
                          where
                            buildReason = BuildReasonEphemeralTargets
                        (MonitorUnchanged buildResult _, MonitorUnchanged _ _) ->
                            return $
                                Right
                                    BuildResult
                                        { buildResultDocs = docsResult
                                        , buildResultTests = testsResult
                                        , buildResultLogFile = Nothing
                                        }
                          where
                            (docsResult, testsResult) = buildResult
      where
        (pkgconfig, buildComponents) = packageFileMonitorKeyValues pkg
        changedToMaybe :: MonitorChanged a b -> Maybe b
        changedToMaybe (MonitorChanged _) = Nothing
        changedToMaybe (MonitorUnchanged x _) = Just x

updatePackageConfigFileMonitor ::
    PackageFileMonitor ->
    FilePath ->
    ElaboratedConfiguredPackage ->
    IO ()
updatePackageConfigFileMonitor
    PackageFileMonitor{pkgFileMonitorConfig}
    srcdir
    pkg =
        updateFileMonitor
            pkgFileMonitorConfig
            srcdir
            Nothing
            []
            pkgconfig
            ()
      where
        (pkgconfig, _buildComponents) = packageFileMonitorKeyValues pkg

updatePackageBuildFileMonitor ::
    PackageFileMonitor ->
    FilePath ->
    MonitorTimestamp ->
    ElaboratedConfiguredPackage ->
    BuildStatusRebuild ->
    [MonitorFilePath] ->
    BuildResultMisc ->
    IO ()
updatePackageBuildFileMonitor
    PackageFileMonitor{pkgFileMonitorBuild}
    srcdir
    timestamp
    pkg
    pkgBuildStatus
    monitors
    buildResult =
        updateFileMonitor
            pkgFileMonitorBuild
            srcdir
            (Just timestamp)
            monitors
            buildComponents'
            buildResult
      where
        (_pkgconfig, buildComponents) = packageFileMonitorKeyValues pkg

        -- If the only thing that's changed is that we're now building extra
        -- components, then we can avoid later unnecessary rebuilds by saving the
        -- total set of components that have been built, namely the union of the
        -- existing ones plus the new ones. If files also changed this would be
        -- the wrong thing to do. Note that we rely on the
        -- fileMonitorCheckIfOnlyValueChanged = True mode to get this guarantee
        -- that it's /only/ the value that changed not any files that changed.
        buildComponents' =
            case pkgBuildStatus of
                BuildStatusBuild _ (BuildReasonExtraTargets prevBuildComponents) ->
                    buildComponents `Set.union` prevBuildComponents
                _ -> buildComponents

-- | Record a registration into the unit's own package db (DESIGN.md §9),
-- keyed by the db and watching its cache file, so that a db that is gone,
-- or a registration from before the unit had a db of its own, means
-- registering again.
updatePackageRegFileMonitor ::
    PackageFileMonitor ->
    FilePath ->
    -- | The unit's own package db.
    FilePath ->
    Maybe [InstalledPackageInfo] ->
    IO ()
updatePackageRegFileMonitor
    PackageFileMonitor{pkgFileMonitorReg}
    srcdir
    db
    mipkg =
        updateFileMonitor
            pkgFileMonitorReg
            srcdir
            Nothing
            [monitorFileExistence (db </> "package.cache") | Just _ <- [mipkg]]
            db
            mipkg

invalidatePackageRegFileMonitor :: PackageFileMonitor -> IO ()
invalidatePackageRegFileMonitor PackageFileMonitor{pkgFileMonitorReg} =
    removeFileForcibly (fileMonitorCacheFile pkgFileMonitorReg)
