{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveFunctor #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}
{-# LANGUAGE TypeFamilies #-}

-- | Planning: the project's configuration, and the configured target
-- graph (DESIGN.md §8) in which every policy decision is made: what to
-- build, how each unit is configured, what it depends on, what its
-- identity is.
--
-- Building a project is split into three phases:
--
-- 1. The construction of the configured units, which is pure: from the
--    resolution, the project's configuration and the package models
--    ("Latti.Unit.Make"). It is locked and compared, so it says nothing
--    about where anything is on this machine.
-- 2. Attaching the build environment to it, once, after it is pruned to
--    the targets: "Latti.ConcretePlan".
-- 3. The execution of the concrete plan, done by "Latti.Build".
--
-- Beside the units, the plan has an 'ElaboratedSharedConfig': the
-- compiler and platform the plan is for, the same for every unit in it.
--
-- The build environment (the configured programs, the package dbs, a
-- scratch directory) is returned beside the plan by
-- 'rebuildInstallPlan', from the toolchain probes ("Latti.Toolchain").
module Distribution.Client.ProjectPlanning (
    ElaboratedSharedConfig (..),

    -- * Reading the project configuration
    -- $readingTheProjectConfiguration
    rebuildProjectConfig,

    -- * Making the configured target graph
    rebuildInstallPlan,
) where

import Distribution.Pretty (Pretty (..))
import Text.PrettyPrint (
    text,
    vcat,
    ($+$),
 )

import Latti.Lock (Lock (..))
import Latti.LockedPlan (LockProblem (..), checkPin, planFromResolution)
import Latti.Namespace (Namespaces)
import Latti.DerivedIndex (storedLookup)
import Latti.IndexByVersion (indexFilesStamp, openPinnedReader)
import Latti.Planning (Planning (..), keepPlanning, setRegisters, setToolchainSettings)
import Latti.Resolution (Configuration (..), Key (Pinned, Probe, Resolved), Pins (..), Registers (..))
import Latti.Engine.Task (fetch)
import Latti.Solve (World (..), resolveAroundLock)
import Distribution.Client.Types.AllowNewer (AllowNewer (..), AllowOlder (..))
import qualified Latti.Solve
import Latti.Locking (LockUse (..), lockFileName, lockSourceHashes, lockTotalIndexState, usedLock)
import Distribution.Client.Dependency
import Distribution.Client.DistDirLayout
import Distribution.Client.FetchUtils
import Distribution.Client.GlobalFlags (RepoContext (..))
import Distribution.Client.HashValue
import Distribution.Client.ProjectConfig
import Latti.ConcretePlan (BuildEnvironment, buildEnvironment, queryPkgConfig)
import Latti.Toolchain (Toolchain (..), toolchainSettings)
import Latti.Unit (Unit (unitDescription), UnitPlan)
import Latti.Unit.Make (makeUnits, renderUnitPlan)
import System.Directory (makeAbsolute)
import Distribution.Client.ProjectPlanning.SetupPolicy (checkCustomSetup)
import Distribution.Client.ProjectPlanning.SolverParams (solverParams)
import Distribution.Client.ProjectPlanning.Types as Ty
import Distribution.Client.Types.PackageLocation
    ( PackageLocation(..) )
import Distribution.Client.Types.PackageSpecifier
    ( pkgSpecifierTarget )
import Distribution.Client.Types.Repo
    ( Repo(RepoSecure), repoName )
import Distribution.Client.Types.SourcePackageDb
    ( SourcePackageDb (..) )
import Distribution.Client.Utils (concatMapM, duplicatesBy)
import Distribution.Simple.Setup

import qualified Distribution.Client.IndexUtils as IndexUtils
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.SolverInstallPlan (SolverInstallPlan)
import qualified Distribution.Client.SolverInstallPlan as SolverInstallPlan

import Distribution.Utils.LogProgress

import qualified Hackage.Security.Client as Sec

import Distribution.Solver.Types.OptionalStanza
import Distribution.Solver.Types.SolverPackage
import Distribution.Solver.Types.SourcePackage

import Distribution.Package
import Distribution.Simple.Compiler




import Distribution.Simple.Utils
import Latti.Logger (Logger, logDebug, logInfo)



import Control.Exception (onException)
import Data.Either (partitionEithers)
import Data.Foldable (Foldable (..))
import Data.Function (on)
import Data.List (sortBy)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as NE
import qualified Data.Map as Map
import Data.Map.Strict (Map)
import Data.Maybe (catMaybes, isJust)
import qualified Distribution.Solver.Types.PackageIndex as PackageIndex
import Data.Traversable (for)
import Distribution.Client.Errors
import qualified Text.PrettyPrint as Disp

-- $readingTheProjectConfiguration
--
-- The project configuration is assembled into a ProjectConfig as follows.
-- The caller builds the command-line configuration, layered over latti's
-- fixed defaults ('defaultProjectConfig'), and passes it to
-- "rebuildProjectConfig". That reads the project file with
-- "readWorkspace" and puts the command line on top. There are no
-- conditionals in latti's project file and no user-wide config file, so the
-- compiler is not needed to read the configuration.

-- | Return the up-to-date project config and information about the local
-- packages within the project.
rebuildProjectConfig ::
    Logger ->
    DistDirLayout ->
    Planning ->
    ProjectConfig ->
    IO
        ( ProjectConfig
        , [PackageSpecifier (SourcePackage PackageLocation)]
        )
rebuildProjectConfig logger distDirLayout planning cliConfig = do
    -- Through the engine, from what the last run's planning kept
    -- ("Latti.Planning").
    (projectConfig, sourcePackages) <- readWorkspace logger distDirLayout planning

    case duplicatesBy (comparing srcpkgPackageId) [pkg | SpecificSourcePackage pkg <- sourcePackages] of
        [] -> return ()
        duplicateSourcePkgs ->
            noticeDoc logger
                $ vcat
                    [ text "the project has multiple sources for"
                        Disp.<+> (pretty (srcpkgPackageId (NE.head dupeGroup)) <> text ":")
                        $+$ Disp.nest 2 (vcat [pretty (srcpkgSource srcpkg) | srcpkg <- toList dupeGroup])
                        $+$ text "the choice of source that will be used is undefined."
                    | dupeGroup <- duplicateSourcePkgs
                    ]

    return (projectConfig <> cliConfig, sourcePackages)

------------------------------------------------------------------------------

-- * Deciding what to do: making the configured units

------------------------------------------------------------------------------

-- | Return the configured target graph, with the solver's namespaces, the
-- shared configuration, the build environment, and the index state and
-- active repositories the source packages were read at. Planning ends
-- here.
rebuildInstallPlan ::
    Logger ->
    DistDirLayout ->
    ProjectConfig ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    -- | Planning's session, which read the workspace.
    Planning ->
    -- | The project's lock, if it has one. With a lock that fits the
    -- project the solver does not run: the plan is built from the lock
    -- ("Latti.LockedPlan").
    LockUse ->
    IO
        ( UnitPlan
        , Namespaces
        , ElaboratedSharedConfig
        , BuildEnvironment
        , IndexUtils.TotalIndexState
        )
rebuildInstallPlan logger distDirLayout projectConfig localPackages planning lockUse = do
    -- The toolchain, found by running programs, and resolution are
    -- planning tasks ("Latti.Toolchain", "Latti.Resolution"); what
    -- follows them is computed every run. Planning is kept when the
    -- solver fails too, so that the next run does not probe again.
    setToolchainSettings planning =<< toolchainSettings projectConfig
    toolchain <- fetch (planningSession planning) Probe
    (solverPlan, namespaces, totalIndexState) <-
        phaseRunSolver toolchain `onException` keepPlanning logger distDirLayout planning
    keepPlanning logger distDirLayout planning
    (units, elaboratedShared) <-
        phaseElaboratePlan toolchain solverPlan (usedLock lockUse)
    -- The build environment is where this plan is executed, not part of
    -- it.
    env <- phaseBuildEnvironment toolchain elaboratedShared units
    return (units, namespaces, elaboratedShared, env, totalIndexState)
      where
        -- The build environment: the configured programs, the package
        -- dbs and their installed packages, the scratch directory and
        -- what pkg-config says about the plan's pkgconfig-depends, for
        -- the plan's compiler. The scratch directory is under the
        -- project's build directory for now, where cabal-install keeps it.
        -- The package dbs are made absolute here: they end up in the
        -- registration records the analysis computes.
        phaseBuildEnvironment ::
            Toolchain ->
            ElaboratedSharedConfig ->
            UnitPlan ->
            IO BuildEnvironment
        phaseBuildEnvironment toolchain shared plan = do
            packageDBs <-
                (traverse . traverse . traverse)
                    makeAbsolute
                    (projectConfigPackageDBs (projectConfigShared projectConfig))
            -- Every unit the plan builds or has built: an installed
            -- unit's provider is computed from its node too.
            pkgConfigBuildInfo <-
                queryPkgConfig
                    logger
                    (toolchainPrograms toolchain)
                    [unitDescription unit | InstallPlan.Configured unit <- InstallPlan.toList plan]
            return $
                buildEnvironment
                    shared
                    (toolchainPrograms toolchain)
                    packageDBs
                    (distTempDirectory distDirLayout)
                    pkgConfigBuildInfo
                    (toolchainInstalled toolchain)

        -- Get the solver's install plan: from the lock when there is one,
        -- without solving, or else by running the solver.
        --
        -- With a lock, whether it fits is planning's resolution task
        -- ("Latti.Resolution"), kept between runs: over a lock, a
        -- workspace, a toolchain and a configuration that stand, it is not
        -- computed. The source packages are read at the lock's index
        -- state, and only the versions it pins (DESIGN.md §5): the index
        -- by version ("Latti.IndexByVersion") finds them without reading
        -- the rest of the index. The plan is built from the task's
        -- resolution and the source index the solver would have been
        -- given ('solverParams'), so that it holds the same package
        -- models (relaxed bounds). The whole index is read only to solve:
        -- with no lock, or around a lock that does not fit.
        --
        phaseRunSolver ::
            Toolchain ->
            IO (SolverInstallPlan, Namespaces, IndexUtils.TotalIndexState)
        phaseRunSolver
            Toolchain{toolchainCompiler = compiler, toolchainPlatform = platform, toolchainInstalled = installedPkgIndex, toolchainPkgConfig = pkgConfigDB} =
                do
                        let readIndex =
                                getSourcePackages
                                    logger
                                    withRepoCtx
                                    (maybe (solverSettingIndexState solverSettings) lockTotalIndexState (usedLock lockUse))
                            -- How the versions the lock pins are read, at its
                            -- index state: through the index by version, or
                            -- from the whole index when they cannot be read
                            -- alone.
                            openPins lock = do
                                pinned <- case lockTotalIndexState lock of
                                    Nothing -> return Nothing
                                    Just indexState ->
                                        withRepoCtx $ \ctx ->
                                            openPinnedReader logger ctx indexState >>= \case
                                                Nothing -> return Nothing
                                                Just reader -> do
                                                    stamp <- indexFilesStamp ctx
                                                    return (Just (Pins (unwords [show indexState, stamp]) reader, indexState))
                                case pinned of
                                    Just found -> return found
                                    Nothing -> do
                                        (sourcePkgDb, tis) <- readIndex
                                        stamp <- withRepoCtx indexFilesStamp
                                        return
                                            ( Pins
                                                (unwords [show tis, stamp, "whole"])
                                                (return . PackageIndex.lookupPackageId (packageIndex sourcePkgDb))
                                            , tis
                                            )
                            paramsOf sourcePkgDb =
                                solverParams
                                    solverSettings
                                    installedPkgIndex
                                    sourcePkgDb
                                    localPackages
                                    localPackagesEnabledStanzas

                        -- TODO: [code cleanup] it'd be better if the Compiler contained the
                        -- ConfiguredPrograms that it needs, rather than relying on the progdb
                        -- since we don't need to depend on all the programs here, just the
                        -- ones relevant for the compiler.

                        let worldOf sourcePkgDb = do
                                -- The derived index stores the bounds each release's
                                -- author wrote, which allow-newer and allow-older
                                -- rewrite (removeBounds); it is not consulted for a
                                -- release they may apply to.
                                stored <-
                                    storedLookup
                                        ( \pid ->
                                            relaxesPackage (unAllowNewer (solverSettingAllowNewer solverSettings)) pid
                                                || relaxesPackage (unAllowOlder (solverSettingAllowOlder solverSettings)) pid
                                        )
                                        sourcePkgDb
                                let params = paramsOf sourcePkgDb
                                return
                                    ( params
                                    , World
                                        { wPlatform = platform
                                        , wCompiler = compilerInfo compiler
                                        , wPkgConfig = pkgConfigDB
                                        , wInstalled = depResolverInstalledPkgIndex params
                                        , wSources = depResolverSourcePkgIndex params
                                        , wRoots = localPackages
                                        , wConstraints = depResolverConstraints params
                                        , wStored = stored
                                        }
                                    )
                            -- A resolution the solver just made: the pins
                            -- of the packages it kept from an old lock are
                            -- checked, and nothing else is.
                            planResolution params pinCheck resolution =
                                case planFromResolution
                                    platform
                                    (compilerInfo compiler)
                                    (depResolverInstalledPkgIndex params)
                                    (depResolverSourcePkgIndex params)
                                    localPackages
                                    (depResolverConstraints params)
                                    pinCheck
                                    resolution of
                                    Right plan -> return plan
                                    Left problems ->
                                        dieWithException . PhaseRunSolverErr . unlines $
                                            "the solver's resolution does not give a plan:"
                                                : map (("  " ++) . lockProblemText) problems
                            lockProblemText (Misfit m) = m
                            lockProblemText (PinMismatch m) = m
                            solve = do
                                (sourcePkgDb, tis) <- readIndex
                                (params, world) <- worldOf sourcePkgDb
                                Latti.Solve.solve logger world >>= \case
                                    Left msg -> dieWithException (PhaseRunSolverErr msg)
                                    Right resolution -> (,tis) <$> planResolution params (const (Right ())) resolution
                            -- The resolution is the task's; the plan is
                            -- made from it, with the releases it read.
                            fromLock lock onMisfit = do
                                (pins, tis) <- openPins lock
                                setRegisters
                                    planning
                                    Registers
                                        { registerConfiguration =
                                            Configuration
                                                { configurationSolver = solverSettings
                                                , configurationStanzas = localPackagesEnabledStanzas
                                                , configurationNamed = [named | named@NamedPackage{} <- localPackages]
                                                }
                                        , registerPins = pins
                                        }
                                fetch session Resolved >>= \case
                                    Right resolution -> do
                                        pinned <- for (Map.keys (lockPackages lock)) (fetch session . Pinned)
                                        let params =
                                                paramsOf
                                                    SourcePackageDb
                                                        { packageIndex = PackageIndex.fromList (catMaybes pinned)
                                                        , packagePreferences = mempty
                                                        , packageBlocks = mempty
                                                        }
                                        -- The task checked the pins.
                                        (,tis) <$> planResolution params (const (Right ())) resolution
                                    Left problems
                                        | mismatches@(_ : _) <- [m | PinMismatch m <- problems] ->
                                            dieWithException . PhaseRunSolverErr . unlines $
                                                (lockFileName ++ " pins packages the package index disagrees with:")
                                                    : map ("  " ++) mismatches
                                        | otherwise -> onMisfit [m | Misfit m <- problems]
                            doesNotFit misfits =
                                (lockFileName ++ " does not fit the project:") : map ("  " ++) misfits

                        ((plan, namespaces), tis) <- case lockUse of
                            NoLock -> do
                                logInfo logger "Resolving dependencies..."
                                solve
                            LockOnly lock ->
                                fromLock lock $
                                    dieWithException . PhaseRunSolverErr . unlines
                                        . (++ ["--locked does not allow solving around it."])
                                        . doesNotFit
                            LockOrResolve lock ->
                                fromLock lock $ \misfits -> do
                                    logInfo logger . unlines $
                                        doesNotFit misfits
                                            ++ ["Resolving dependencies, keeping the locked versions the solver does not have to move..."]
                                    (sourcePkgDb, tis) <- readIndex
                                    (params, world) <- worldOf sourcePkgDb
                                    resolveAroundLock logger world lock >>= \case
                                        Left msg -> dieWithException $ PhaseRunSolverErr msg
                                        Right (resolution, _released) -> (,tis) <$> planResolution params (checkPin lock) resolution
                        -- Solved or read from the lock, the plan may not
                        -- use a Custom or Hooks package that does not say
                        -- what its Setup is compiled against.
                        case checkCustomSetup plan of
                            [] -> return ()
                            problems -> dieWithException . PhaseRunSolverErr $ unlines problems
                        return (plan, namespaces, tis)
              where
                session = planningSession planning

                withRepoCtx :: (RepoContext -> IO a) -> IO a
                withRepoCtx =
                    projectConfigWithSolverRepoContext
                        logger
                        (projectConfigShared projectConfig)
                        (projectConfigBuildOnly projectConfig)

                solverSettings = resolveSolverSettings projectConfig

                localPackagesEnabledStanzas =
                    Map.fromList
                        [ (pkgname, stanzas)
                        | pkg <- localPackages
                        , -- TODO: misnomer: we should separate
                        -- builtin/global/inplace/local packages
                        -- and packages explicitly mentioned in the project
                        --
                        let pkgname = pkgSpecifierTarget pkg
                            testsEnabled =
                                lookupLocalPackageConfig
                                    packageConfigTests
                                    projectConfig
                                    pkgname
                            benchmarksEnabled =
                                lookupLocalPackageConfig
                                    packageConfigBenchmarks
                                    projectConfig
                                    pkgname
                            isLocal = isJust (shouldBeLocal pkg)
                            stanzas
                                | isLocal =
                                    Map.fromList $
                                        [ (TestStanzas, enabled)
                                        | enabled <- flagToList testsEnabled
                                        ]
                                            ++ [ (BenchStanzas, enabled)
                                               | enabled <- flagToList benchmarksEnabled
                                               ]
                                | otherwise = Map.fromList [(TestStanzas, False), (BenchStanzas, False)]
                        ]

        -- The configured units of the resolved plan ("Latti.Unit.Make").
        phaseElaboratePlan ::
            Toolchain ->
            SolverInstallPlan ->
            Maybe Lock ->
            IO
                ( UnitPlan
                , ElaboratedSharedConfig
                )
        phaseElaboratePlan
            Toolchain{toolchainCompiler = compiler, toolchainPlatform = platform, toolchainPrograms = configuredCompilerProgDb}
            solverPlan
            mbLock = do
                logDebug logger "Making the configured units..."

                -- A lock carries the tarball hashes of the packages it pins,
                -- read from the index once when the lock was made. Only the
                -- others are looked up: all of them without a lock, the ones
                -- the solver added when it solved around one.
                let pinnedHashes = maybe Map.empty lockSourceHashes mbLock
                    unpinned =
                        [ loc
                        | loc@(pkgid, RepoTarballPackage{}) <- packageLocationsSignature solverPlan
                        , not (Map.member pkgid pinnedHashes)
                        ]
                lookedUpHashes <-
                    if null unpinned
                        then return Map.empty
                        else getPackageSourceHashes logger withRepoCtx unpinned
                let sourcePackageHashes = Map.union pinnedHashes lookedUpHashes

                units <-
                    runLogProgress logger $
                        makeUnits
                            platform
                            compiler
                            configuredCompilerProgDb
                            solverPlan
                            localPackages
                            sourcePackageHashes
                            (projectConfigShared projectConfig)
                            (projectConfigAllPackages projectConfig)
                            (projectConfigLocalPackages projectConfig)
                            (getMapMappend (projectConfigSpecificPackage projectConfig))
                logDebug logger (renderUnitPlan units)
                return (units, ElaboratedSharedConfig{pkgConfigPlatform = platform, pkgConfigCompiler = compiler})
              where
                withRepoCtx :: (RepoContext -> IO a) -> IO a
                withRepoCtx =
                    projectConfigWithSolverRepoContext
                        logger
                        (projectConfigShared projectConfig)
                        (projectConfigBuildOnly projectConfig)

getSourcePackages ::
    Logger ->
    (forall a. (RepoContext -> IO a) -> IO a) ->
    Maybe IndexUtils.TotalIndexState ->
    IO (SourcePackageDb, IndexUtils.TotalIndexState)
getSourcePackages logger withRepoCtx idxState =
    withRepoCtx $ \repoctx ->
        IndexUtils.getSourcePackagesAtIndexState logger repoctx idxState

-- | The location of each package the solver plan configures, for looking up
-- its source hash.
packageLocationsSignature ::
    SolverInstallPlan ->
    [(PackageId, PackageLocation)]
packageLocationsSignature solverPlan =
    [ (packageId pkg, srcpkgSource pkg)
    | SolverInstallPlan.Configured (SolverPackage{solverPkgSource = pkg}) <-
        SolverInstallPlan.toList solverPlan
    ]

-- | Get the 'HashValue' for all the source packages where we use hashes,
-- and download any packages required to do so.
--
-- Note that we don't get hashes for local unpacked packages.
getPackageSourceHashes ::
    Logger ->
    (forall a. (RepoContext -> IO a) -> IO a) ->
    [(PackageId, PackageLocation)] ->
    IO (Map PackageId PackageSourceHash)
getPackageSourceHashes logger withRepoCtx allPkgLocations = do
    -- Determine if and where to get the package's source hash from.
    --
    let -- Tarballs from repositories, either where the repository provides
        -- hashes as part of the repo metadata, or where we will have to
        -- download and hash the tarball.
        repoTarballPkgsWithMetadataUnvalidated :: [(Repo, [PackageId])]
        repoTarballPkgsWithoutMetadata :: [(Repo, PackageId)]
        ( repoTarballPkgsWithMetadataUnvalidated
            , repoTarballPkgsWithoutMetadata
            ) =
                partitionEithers
                    [ case repo of
                        RepoSecure{} -> Left (repo, [pkgid])
                        _ -> Right (repo, pkgid)
                    | (pkgid, RepoTarballPackage repo _) <- allPkgLocations
                    ]

        -- Group up the unvalidated packages by repo so we only read the remote
        -- index once per repo (see #10110). The packages are ungrouped here and then regrouped
        -- below, it would be better in future to refactor this whole code path so that we don't
        -- repeatedly group and ungroup.
        repoTarballPkgsWithMetadataUnvalidatedMap = Map.fromListWith (++) repoTarballPkgsWithMetadataUnvalidated

    (repoTarballPkgsWithMetadata, repoTarballPkgsToDownloadWithMeta) <- fmap partitionEithers $
            withRepoCtx $ \repoctx ->
                flip concatMapM (Map.toList repoTarballPkgsWithMetadataUnvalidatedMap) $
                    uncurry (verifyFetchedTarballs logger repoctx)

    -- For tarballs from repos that do not have hashes available we now have
    -- to check if the packages were downloaded already.
    --
    ( repoTarballPkgsToDownloadWithNoMeta
        , repoTarballPkgsDownloaded
        ) <-
        partitionEithers
            <$> sequence
                [ do
                    mtarball <- checkRepoTarballFetched repo pkgid
                    case mtarball of
                        Nothing -> return (Left (repo, pkgid))
                        Just tarball -> return (Right (pkgid, tarball))
                | (repo, pkgid) <- repoTarballPkgsWithoutMetadata
                ]

    let repoTarballPkgsToDownload = repoTarballPkgsToDownloadWithMeta ++ repoTarballPkgsToDownloadWithNoMeta
    ( hashesFromRepoMetadata
        , repoTarballPkgsNewlyDownloaded
        ) <-
        -- Avoid having to initialise the repository (ie 'withRepoCtx') if we
        -- don't have to. (The main cost is configuring the http client.)
        if null repoTarballPkgsToDownload && null repoTarballPkgsWithMetadata
            then return (Map.empty, [])
            else withRepoCtx $ \repoctx -> do
                -- For tarballs from repos that do have hashes available as part of the
                -- repo metadata we now load up the index for each repo and retrieve
                -- the hashes for the packages
                --
                hashesFromRepoMetadata <-
                    Sec.uncheckClientErrors
                        $ fmap (Map.fromList . concat) -- TODO: [code cleanup] wrap in our own exceptions
                        $ sequence
                            -- Reading the repo index is expensive so we group the packages by repo
                            [ repoContextWithSecureRepo repoctx repo $ \secureRepo ->
                                Sec.withIndex secureRepo $ \repoIndex ->
                                    sequence
                                        [ do
                                            hash <-
                                                Sec.trusted
                                                    <$> Sec.indexLookupHash repoIndex pkgid -- strip off Trusted tag

                                            -- Note that hackage-security currently uses SHA256
                                            -- but this API could in principle give us some other
                                            -- choice in future.
                                            return (pkgid, hashFromTUF hash)
                                        | pkgid <- pkgids
                                        ]
                            | (repo, pkgids) <-
                                map (\grp@((repo, _) :| _) -> (repo, map snd (NE.toList grp)))
                                    . NE.groupBy ((==) `on` (repoName . fst))
                                    . sortBy (compare `on` (repoName . fst))
                                    $ repoTarballPkgsWithMetadata
                            ]

                -- For tarballs from repos that do not have hashes available, download
                -- the ones we previously determined we need.
                --
                repoTarballPkgsNewlyDownloaded <-
                    sequence
                        [ do
                            tarball <- fetchRepoTarball logger repoctx repo pkgid
                            return (pkgid, tarball)
                        | (repo, pkgid) <- repoTarballPkgsToDownload
                        ]

                return
                    ( hashesFromRepoMetadata
                    , repoTarballPkgsNewlyDownloaded
                    )

    -- Hash tarball files for packages where we have to do that: tarballs
    -- from repos, either previously cached or freshly downloaded.
    --
    let allTarballFilePkgs :: [(PackageId, FilePath)]
        allTarballFilePkgs =
            repoTarballPkgsDownloaded
                ++ repoTarballPkgsNewlyDownloaded
    hashesFromTarballFiles <-
        Map.fromList
            <$> sequence
                [ do
                    srchash <- readFileHashValue tarball
                    return (pkgid, srchash)
                | (pkgid, tarball) <- allTarballFilePkgs
                ]

    -- Return the combination
    return $!
        hashesFromRepoMetadata
            <> hashesFromTarballFiles

-- | The workspace package at a path, when the specifier is one.
shouldBeLocal :: PackageSpecifier (SourcePackage PackageLocation) -> Maybe PackageId
shouldBeLocal NamedPackage{} = Nothing
shouldBeLocal (SpecificSourcePackage pkg) = case srcpkgSource pkg of
    LocalUnpackedPackage _ -> Just (packageId pkg)
    _ -> Nothing
