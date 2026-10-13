{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RecordWildCards #-}

-- | The @build@ and @test@ commands: plan, select targets, check what is out
-- of date, build, report failures.
--
-- A reduced form of cabal-install's @ProjectOrchestration@, @CmdBuild@ and
-- @CmdTest@. The phases are the same, with the lock added around planning:
--
-- 0. Read @latti.lock@, if there is one. With a lock, planning builds the
--    plan from it instead of solving ("Latti.LockedPlan").
-- 1. Plan the whole project with 'rebuildInstallPlan', independently of the
--    targets. This also writes @plan.json@ (cabal-install does it there too,
--    not after the build). Then make the lock from the plan and compare it
--    with the one read: write it if it changed, or with @--locked@, stop.
-- 2. Resolve the targets against the local packages of the plan
--    ("Latti.Targets") and prune the plan to them with
--    'pruneInstallPlanToTargets'.
-- 3. Dry run: 'rebuildTargetsDryRun' finds what is out of date, and
--    'improveInstallPlanWithUpToDatePackages' drops what is not.
-- 4. Print the plan. With @--dry-run@, stop here.
-- 5. Build with 'rebuildTargets' and report failures.
--
-- Unlike cabal-install, nothing here reads a configuration or project file:
-- the caller supplies the 'BaseContext'.
module Latti.Orchestration (
    -- * Context
    BaseContext (..),
    mkBaseContext,

    -- * Targets
    Target (..),
    parseTarget,

    -- * Commands
    Command (..),
    Options (..),
    runCommand,
) where

import Control.Exception (SomeException, displayException, fromException)
import Control.Monad (unless, when)
import Data.Foldable (Foldable (..), traverse_)
import Data.List (intercalate, partition)
import qualified Data.Map as Map
import qualified Data.Set as Set
import System.Directory (makeAbsolute)
import System.Exit (ExitCode (..))

import Distribution.Package (
    HasUnitId (..),
    Package (..),
    UnitId,
 )
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (
    OptimisationLevel (..),
    showCompilerId,
 )
import Distribution.Simple.Flag (flagToMaybe, pattern Flag, pattern NoFlag)
import Distribution.Simple.Utils (
    createDirectoryIfMissingVerbose,
    debugNoWrap,
    die',
    notice,
    noticeNoWrap,
 )
import Distribution.Solver.Types.OptionalStanza (showStanzas)
import Distribution.Types.Flag (
    FlagAssignment,
    diffFlagAssignment,
    showFlagAssignment,
 )
import Distribution.Types.PackageVersionConstraint (PackageVersionConstraint (..))
import Distribution.Verbosity (
    Verbosity,
    VerbosityLevel (..),
    modifyVerbosityFlags,
    verboseNoWrap,
    verbosityLevel,
 )

import Distribution.Client.DistDirLayout (
    CabalDirLayout (..),
    DistDirLayout (..),
    mkCabalDirLayout,
 )
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectPlanOutput (writePlanExternalRepresentation)
import Latti.ConcretePlan
import Distribution.Client.ProjectBuilding (
    BuildFailure (..),
    BuildFailureReason (..),
    BuildOutcomes,
    BuildReason (..),
    BuildStatus (..),
    BuildStatusMap,
    BuildStatusRebuild (..),
    MonitorChangedReason (..),
    improveInstallPlanWithUpToDatePackages,
    rebuildTargets,
    rebuildTargetsDryRun,
 )
import Distribution.Client.ProjectConfig (resolveBuildTimeSettings)
import Distribution.Client.ProjectConfig.Types (
    BuildTimeSettings,
    PackageConfig (..),
    ProjectConfig (..),
    ProjectConfigBuildOnly (..),
    ProjectConfigShared (..),
 )
import Distribution.Client.ProjectPlanning (
    TargetAction (..),
    pruneInstallPlanToTargets,
    rebuildInstallPlan,
 )
import Distribution.Client.ProjectPlanning.Types (
    ElaboratedComponent (..),
    ElaboratedConfiguredPackage (..),
    ElaboratedInstallPlan,
    ElaboratedPackageOrComponent (..),
    ElaboratedSharedConfig (..),
    elabBuildTargets,
    elabConfiguredName,
    elabFlagAssignment,
    elabFlagDefaults,
    elabPlanPackageName,
    elabStanzasEnabled,
    elabTestTargets,
    showComponentTarget,
 )
import Distribution.Client.Types.PackageLocation
    ( PackageLocation )
import Distribution.Client.Types.PackageSpecifier
    ( PackageSpecifier )
import Distribution.Client.Types.ReadyPackage
    ( GenericReadyPackage(..) )
import Distribution.Solver.Types.SourcePackage
    ( SourcePackage )

import qualified Latti.Lock as L
import Latti.Locking
import Latti.Targets

------------------------------------------------------------------------------
-- Context

-- | Everything the commands need to know about the project before planning.
-- The counterpart of cabal-install's @ProjectBaseContext@, minus the current
-- command and the pre-installed package index (always 'Nothing' here).
data BaseContext = BaseContext
    { ctxDistDirLayout :: DistDirLayout
    , ctxCabalDirLayout :: CabalDirLayout
    , ctxProjectConfig :: ProjectConfig
    , ctxLocalPackages :: [PackageSpecifier (SourcePackage PackageLocation)]
    -- ^ Every package of the project. Which of them the planner treats as
    -- local is decided by @shouldBeLocal@ in "Distribution.Client.ProjectPlanning".
    , ctxBuildSettings :: BuildTimeSettings
    }

-- | Build a 'BaseContext' the way cabal-install's
-- @establishProjectBaseContextWithRoot@ does, minus reading any file:
--
-- * fail if the project has no packages;
-- * create the dist directory and its cache directory (cabal-install does
--   this while reading the local packages, and 'rebuildInstallPlan' assumes
--   it has happened);
-- * lay out the store and logs directories from @projectConfigStoreDir@ and
--   @projectConfigLogsDir@, falling back to the defaults of 'mkCabalDirLayout';
-- * resolve the 'BuildTimeSettings' with 'resolveBuildTimeSettings'.
mkBaseContext ::
    Verbosity ->
    DistDirLayout ->
    ProjectConfig ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    IO BaseContext
mkBaseContext verbosity ctxDistDirLayout ctxProjectConfig ctxLocalPackages = do
    when (null ctxLocalPackages) $
        die' verbosity ("There are no packages in the project at " ++ distProjectRootDirectory ctxDistDirLayout ++ ".")
    createDirectoryIfMissingVerbose verbosity True (distDirectory ctxDistDirLayout)
    createDirectoryIfMissingVerbose verbosity True (distProjectCacheDirectory ctxDistDirLayout)
    let ProjectConfigShared{projectConfigStoreDir} = projectConfigShared ctxProjectConfig
        ProjectConfigBuildOnly{projectConfigLogsDir} = projectConfigBuildOnly ctxProjectConfig
    mstoreDir <- traverse makeAbsolute (flagToMaybe projectConfigStoreDir)
    ctxCabalDirLayout <- mkCabalDirLayout mstoreDir (flagToMaybe projectConfigLogsDir)
    let ctxBuildSettings = resolveBuildTimeSettings verbosity ctxCabalDirLayout ctxProjectConfig
    pure BaseContext{..}

------------------------------------------------------------------------------
-- Commands

data Command
    = -- | Build the selected components.
      Build
    | -- | Build the selected test suites and run them.
      Test
    | -- | Plan the project and bring @latti.lock@ up to date; build nothing.
      Lock
    deriving (Eq, Show)

data Options = Options
    { optDryRun :: Bool
    -- ^ Print the plan and stop. This, not @buildSettingDryRun@, decides.
    , optLocked :: Bool
    -- ^ Fail, rather than write @latti.lock@, if the lock is missing or
    -- planning would change it.
    , optTargets :: [Target]
    -- ^ No targets means every component (for 'Test', every test suite) of
    -- every project package.
    }

-- | Run a command. Exits through 'die'' (so with a non-zero code) on a bad
-- target, a lock that does not fit, or a failed build; returns normally
-- otherwise, including when 'Test' finds no test suite to run. 'Lock' stops
-- after phase 1.
runCommand :: Verbosity -> BaseContext -> Command -> Options -> IO ()
runCommand verbosity ctx@BaseContext{..} command Options{optDryRun, optLocked, optTargets} = do
    -- Phase 0: read the lock, if there is one. It replaces solving; with
    -- --locked, nothing else may.
    let root = distProjectRootDirectory ctxDistDirLayout
    oldLock <- either (dieNoWrap verbosity) pure =<< readLockFile root
    lockUse <- case oldLock of
        Nothing
            | optLocked -> dieNoWrap verbosity (lockFileName ++ " is missing, and --locked does not allow creating it.")
            | otherwise -> pure NoLock
        Just lock
            | optLocked -> pure (LockOnly lock)
            | otherwise -> pure (LockOrResolve lock)

    -- Phase 1: plan the whole project, independently of the targets, and
    -- bring the lock up to date with the plan. The lock comes from the plan
    -- with source packages: in the improved plan, packages already in the
    -- store are no longer 'Configured'.
    (elaboratedPlan, sourcePlan, elaboratedShared, env, totalIndexState, _) <-
        rebuildInstallPlan
            verbosity
            ctxDistDirLayout
            ctxCabalDirLayout
            ctxProjectConfig
            ctxLocalPackages
            lockUse
            Nothing
    newLock <-
        either (dieNoWrap verbosity) pure $
            lockFromPlan root sourcePlan elaboratedShared totalIndexState
    updateLock verbosity root optDryRun optLocked oldLock newLock
    -- plan.json describes the plan with source packages in this build
    -- environment; it is maintained on every run, not cached with the plan,
    -- because the environment is not.
    writePlanExternalRepresentation
        (distProjectCacheFile ctxDistDirLayout "plan.json")
        elaboratedShared
        (concretise ctxDistDirLayout env sourcePlan)
    unless (command == Lock) $
        buildTargets verbosity ctx command optDryRun optTargets elaboratedPlan env

-- | Phases 2 to 5: select the targets in the plan, find what is out of date,
-- print the plan, build.
buildTargets ::
    Verbosity ->
    BaseContext ->
    Command ->
    Bool ->
    [Target] ->
    ElaboratedInstallPlan ->
    BuildEnvironment ->
    IO ()
buildTargets verbosity ctx@BaseContext{..} command optDryRun optTargets elaboratedPlan env = do

    -- Phase 2: select what the targets ask for.
    let (select, action) = case command of
            Test -> (selectTestTargets, TargetActionTest)
            _ -> (selectBuildTargets, TargetActionBuild)
    let namedPackages =
            Set.fromList [pn | PackageVersionConstraint pn _ <- projectPackagesNamed ctxProjectConfig]
    TargetSelection{selectedTargets, selectionNotes} <-
        either (dieNoWrap verbosity . unlines) pure (select namedPackages elaboratedPlan optTargets)
    traverse_ (notice verbosity) selectionNotes

    if Map.null selectedTargets
        then -- Only 'Test' can get here; 'selectBuildTargets' never selects nothing.
            notice verbosity "No test suites to run."
        else do
            -- The plan so far is pure: what to build. From here on it is
            -- concrete: where things are, in this project and on this
            -- machine.
            let prunedPlan = concretise ctxDistDirLayout env (pruneInstallPlanToTargets action selectedTargets elaboratedPlan)

            -- Phase 3: find out what is out of date.
            pkgsBuildStatus <- rebuildTargetsDryRun prunedPlan
            let planToExecute = improveInstallPlanWithUpToDatePackages pkgsBuildStatus prunedPlan
            debugNoWrap verbosity (InstallPlan.showInstallPlan planToExecute)

            -- Phase 4: say what will happen.
            printPlan verbosity ctx optDryRun (envShared env) planToExecute pkgsBuildStatus

            -- Phase 5: do it.
            unless optDryRun $ do
                buildOutcomes <-
                    rebuildTargets
                        verbosity
                        ctxProjectConfig
                        env
                        planToExecute
                        pkgsBuildStatus
                        ctxBuildSettings
                reportBuildFailures verbosity planToExecute buildOutcomes

dieNoWrap :: Verbosity -> String -> IO a
dieNoWrap verbosity = die' (modifyVerbosityFlags verboseNoWrap verbosity)

------------------------------------------------------------------------------
-- The lock

-- | Compare the lock planning produced with the one on disk, and act:
-- nothing if they agree; with @--locked@, fail listing the changes; with
-- @--dry-run@, say what would change; otherwise write the new lock and say
-- what changed.
--
-- One check comes first, whatever the flags: a lock made with a newer index
-- than this machine has. Planning then falls back to the newest index state
-- it has, and writing that back would move the lock to an older index.
updateLock :: Verbosity -> FilePath -> Bool -> Bool -> Maybe L.Lock -> L.Lock -> IO ()
updateLock verbosity root dryRun locked oldLock newLock = do
    case oldLock of
        Just old
            | L.lockIndexState newLock < L.lockIndexState old ->
                dieNoWrap verbosity $
                    lockFileName
                        ++ " was made with the package index as of "
                        ++ prettyShow (L.lockIndexState old)
                        ++ ", and the newest index here is from "
                        ++ prettyShow (L.lockIndexState newLock)
                        ++ ". Run 'latti update'."
        _ -> pure ()
    case oldLock of
        Just old | old == newLock -> pure ()
        _
            | locked ->
                dieNoWrap verbosity $ case oldLock of
                    Nothing -> lockFileName ++ " is missing, and --locked does not allow creating it."
                    Just old ->
                        unlines $
                            (lockFileName ++ " would change, and --locked does not allow it:")
                                : map ("  " ++) (lockChanges old newLock)
            | dryRun -> noticeNoWrap verbosity (report "would be created" "would change")
            | otherwise -> do
                writeLockFile root newLock
                noticeNoWrap verbosity (report "created" "updated")
  where
    report created changed = case oldLock of
        Nothing ->
            lockFileName ++ " " ++ created ++ ", with " ++ show (Map.size (L.lockPackages newLock)) ++ " packages."
        Just old ->
            intercalate "\n" $
                (lockFileName ++ " " ++ changed ++ ":")
                    : map ("  " ++) (lockChanges old newLock)

------------------------------------------------------------------------------
-- Printing the plan

-- | A reduced cabal-install @printPlan@: the build profile, then one line per
-- unit to build, in order, with the reason it needs building.
--
-- Dropped relative to cabal-install: the configure flags (profiling) on each
-- line, Backpack instantiations, and the "(interactive)" marker for repl.
printPlan ::
    Verbosity ->
    BaseContext ->
    Bool ->
    ElaboratedSharedConfig ->
    ConcreteInstallPlan ->
    BuildStatusMap ->
    IO ()
printPlan verbosity BaseContext{ctxProjectConfig} dryRun elaboratedShared plan pkgsBuildStatus
    | null pkgs = notice verbosity "Up to date"
    | otherwise =
        noticeNoWrap verbosity
            $ unlines
            $ buildProfile
                : ("In order, the following " ++ wouldWill ++ " be built" ++ hint ++ ":")
                : map showPkgAndReason pkgs
  where
    pkgs = InstallPlan.executionOrder plan

    verbose = verbosityLevel verbosity >= Verbose
    hint = if verbose then "" else " (use -v for more details)"
    wouldWill = if dryRun then "would" else "will"

    buildProfile =
        "Build profile: -w "
            ++ showCompilerId (pkgConfigCompiler elaboratedShared)
            ++ " -O"
            ++ case packageConfigOptimization (projectConfigAllPackages ctxProjectConfig)
                <> packageConfigOptimization (projectConfigLocalPackages ctxProjectConfig) of
                Flag NoOptimisation -> "0"
                Flag NormalOptimisation -> "1"
                Flag MaximumOptimisation -> "2"
                NoFlag -> "1"

    showPkgAndReason :: ConcreteReadyPackage -> String
    showPkgAndReason (ReadyPackage ConcreteUnit{unitPlan = elab}) =
        unwords $
            filter
                (not . null)
                [ " -"
                , if verbosityLevel verbosity >= Deafening
                    then prettyShow (installedUnitId elab)
                    else prettyShow (packageId elab)
                , case elabPkgOrComp elab of
                    ElabPackage _ ->
                        showTargets elab ++ (if verbose then showStanzas (elabStanzasEnabled elab) else "")
                    ElabComponent comp ->
                        "(" ++ maybe "setup" prettyShow (compComponentName comp) ++ ")"
                , showFlagAssignment (nonDefaultFlags elab)
                , "(" ++ maybe "unknown status" showBuildStatus (Map.lookup (installedUnitId elab) pkgsBuildStatus) ++ ")"
                ]

    nonDefaultFlags :: ElaboratedConfiguredPackage -> FlagAssignment
    nonDefaultFlags elab = elabFlagAssignment elab `diffFlagAssignment` elabFlagDefaults elab

    -- Only per-package units (build-type Custom and friends) carry targets
    -- worth showing; a per-component unit is its target.
    showTargets :: ElaboratedConfiguredPackage -> String
    showTargets elab
        | null targets = ""
        | otherwise = "(" ++ intercalate ", " targets ++ ")"
      where
        targets =
            map (showComponentTarget (packageId elab)) (elabBuildTargets elab)
                ++ map (("run " ++) . showComponentTarget (packageId elab)) (elabTestTargets elab)

    showBuildStatus :: BuildStatus -> String
    showBuildStatus status = case status of
        BuildStatusPreExisting -> "existing package"
        BuildStatusInstalled -> "already installed"
        BuildStatusDownload{} -> "requires download & build"
        BuildStatusUnpack{} -> "requires build"
        BuildStatusRebuild _ rebuild -> case rebuild of
            BuildStatusConfigure (MonitoredValueChanged _) -> "configuration changed"
            BuildStatusConfigure mreason -> showMonitorChangedReason mreason
            BuildStatusBuild _ buildreason -> case buildreason of
                BuildReasonDepsRebuilt -> "dependency rebuilt"
                BuildReasonFilesChanged mreason -> showMonitorChangedReason mreason
                BuildReasonExtraTargets _ -> "additional components to build"
                BuildReasonEphemeralTargets -> "ephemeral targets"
        BuildStatusUpToDate{} -> "up to date" -- not reached: up-to-date units were dropped from the plan

    showMonitorChangedReason :: MonitorChangedReason a -> String
    showMonitorChangedReason reason = case reason of
        MonitoredFileChanged file -> "file " ++ file ++ " changed"
        MonitoredValueChanged _ -> "value changed"
        MonitorFirstRun -> "first run"
        MonitorCorruptCache -> "cannot read state cache"

------------------------------------------------------------------------------
-- Reporting failures

-- | A reduced cabal-install @dieOnBuildFailures@. For each unit that failed,
-- one paragraph: which component of which package, which phase, the exit code
-- or exception when it adds anything, and the build log when there is one.
-- Units skipped because a dependency failed are only counted, unless
-- verbose. Exits with 'die'' if anything failed.
--
-- Dropped relative to cabal-install: printing the build log inline, the
-- "simple case" that prints nothing, POSIX signal names, build reports.
reportBuildFailures :: Verbosity -> ConcreteInstallPlan -> BuildOutcomes -> IO ()
reportBuildFailures verbosity plan buildOutcomes
    | null failures = pure ()
    | otherwise = dieNoWrap verbosity message
  where
    failures :: [(ElaboratedConfiguredPackage, BuildFailure)]
    failures =
        [ (unitPlan unit, failure)
        | (uid, Left failure) <- Map.toList buildOutcomes
        , InstallPlan.Configured unit <- toList (InstallPlan.lookup plan uid)
        ]

    (dependentFailures, directFailures) =
        partition (isDependentFailure . buildFailureReason . snd) failures

    message =
        intercalate "\n" $
            map renderFailure directFailures ++ dependents

    dependents
        | null dependentFailures = []
        | verbosityLevel verbosity > Normal || null directFailures = map renderFailure dependentFailures
        | otherwise =
            [ show (length dependentFailures)
                ++ " more unit(s) were not built because a dependency failed (use -v to list them)."
            ]

    renderFailure :: (ElaboratedConfiguredPackage, BuildFailure) -> String
    renderFailure (elab, BuildFailure{buildFailureReason, buildFailureLogFile}) =
        case buildFailureReason of
            DependentFailed dep ->
                "Did not build " ++ name ++ " because its dependency " ++ prettyShow dep ++ " failed."
            GracefulFailure msg -> msg
            DownloadFailed e -> failed "Failed to download " e
            UnpackFailed e -> failed "Failed to unpack " e
            ConfigureFailed e -> failed "Failed to configure " e
            BuildFailed e -> failed "Failed to build " e
            TestsFailed e -> failed "Tests failed for " e
            InstallFailed e -> failed "Failed to install " e
      where
        name = elabConfiguredName verbosity elab
        failed what e =
            what
                ++ name
                ++ requiredBy (installedUnitId elab)
                ++ "."
                ++ exceptionDetail e
                ++ maybe "" ("\n  Build log: " ++) buildFailureLogFile

    -- Exit code 1 is an ordinary failure whose output the user has seen;
    -- anything else is worth spelling out.
    exceptionDetail :: SomeException -> String
    exceptionDetail e = case fromException e of
        Just ExitSuccess -> ""
        Just (ExitFailure 1) -> ""
        Just (ExitFailure n)
            | n < 0 -> " The process was terminated by signal " ++ show (negate n) ++ "."
            | otherwise -> " The process exited with code " ++ show n ++ "."
        Nothing -> "\n  " ++ displayException e

    -- For a dependency, name the targets that needed it (the units in the
    -- plan nothing else depends on).
    requiredBy :: UnitId -> String
    requiredBy uid = case ultimateDependents uid of
        [] -> ""
        [p1] -> " (required by " ++ p1 ++ ")"
        [p1, p2] -> " (required by " ++ p1 ++ " and " ++ p2 ++ ")"
        p1 : p2 : _ -> " (required by " ++ p1 ++ ", " ++ p2 ++ " and others)"

    ultimateDependents :: UnitId -> [String]
    ultimateDependents uid =
        [ elabPlanPackageName verbosity (elaboratedPlanPackage pkg)
        | pkg <- InstallPlan.reverseDependencyClosure plan [uid]
        , installedUnitId pkg /= uid
        , null (InstallPlan.revDirectDeps plan (installedUnitId pkg))
        ]

    isDependentFailure DependentFailed{} = True
    isDependentFailure _ = False
