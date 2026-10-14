{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RecordWildCards #-}

-- | The @build@ and @test@ commands: plan, select targets, check what is out
-- of date, build, report failures. @latti run@ ("Latti.Run") uses the same
-- phases with a selection of its own.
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

    -- * Phases, for @latti run@
    namedPackages,
    planProject,
    buildSelected,
) where

import System.Directory (createDirectoryIfMissing)
import Control.Exception (SomeException, displayException, fromException)
import Control.Monad (unless, when)
import Data.Foldable (Foldable (..), traverse_)
import Data.List (intercalate, partition)
import Data.Map (Map)
import qualified Data.Map as Map
import Latti.Analysis (UnitBuild, analysePlan)
import qualified Latti.Analysis as A
import Data.Set (Set)
import qualified Data.Set as Set
import System.Directory (makeAbsolute)
import System.Exit (ExitCode (..))

import Distribution.Package (
    HasUnitId (..),
    Package (..),
    PackageName,
    UnitId,
 )
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (
    OptimisationLevel (..),
    showCompilerId,
 )
import Distribution.Simple.Flag (flagToMaybe, pattern Flag, pattern NoFlag)
import Distribution.Simple.Utils (
    die'
   )
import Distribution.Solver.Types.OptionalStanza (showStanzas)
import Distribution.Types.Flag (
    FlagAssignment,
    diffFlagAssignment,
    showFlagAssignment,
 )
import Distribution.Types.PackageVersionConstraint (PackageVersionConstraint (..))
import Latti.Logger (LockOutcome (..), LockReport (..), Logger, Message (..), PlanReport (..), PlanUnit (..), logDebug, logInfo, (<&))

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
    ComponentTarget,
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
    Logger ->
    DistDirLayout ->
    ProjectConfig ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    IO BaseContext
mkBaseContext logger ctxDistDirLayout ctxProjectConfig ctxLocalPackages = do
    when (null ctxLocalPackages) $
        die' ("There are no packages in the project at " ++ distProjectRootDirectory ctxDistDirLayout ++ ".")
    createDirectoryIfMissing True (distDirectory ctxDistDirLayout)
    createDirectoryIfMissing True (distProjectCacheDirectory ctxDistDirLayout)
    let ProjectConfigShared{projectConfigStoreDir} = projectConfigShared ctxProjectConfig
        ProjectConfigBuildOnly{projectConfigLogsDir} = projectConfigBuildOnly ctxProjectConfig
    mstoreDir <- traverse makeAbsolute (flagToMaybe projectConfigStoreDir)
    ctxCabalDirLayout <- mkCabalDirLayout mstoreDir (flagToMaybe projectConfigLogsDir)
    let ctxBuildSettings = resolveBuildTimeSettings logger ctxCabalDirLayout ctxProjectConfig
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
    , optVerbose :: Bool
    -- ^ Say more in the plan and in the failure report: stanzas and flags,
    -- and every unit that was not built because a dependency failed.
    , optTargets :: [Target]
    -- ^ No targets means every component (for 'Test', every test suite) of
    -- every project package.
    }

-- | Run a command. Exits through 'die'' (so with a non-zero code) on a bad
-- target, a lock that does not fit, or a failed build; returns normally
-- otherwise, including when 'Test' finds no test suite to run. 'Lock' stops
-- after phase 1.
runCommand :: Logger -> BaseContext -> Command -> Options -> IO ()
runCommand logger ctx command opts@Options{optDryRun, optVerbose, optTargets} = do
    (elaboratedPlan, env) <- planProject logger ctx opts
    unless (command == Lock) $ do
        -- Phase 2: select what the targets ask for.
        let (select, action) = case command of
                Test -> (selectTestTargets, TargetActionTest)
                _ -> (selectBuildTargets, TargetActionBuild)
        TargetSelection{selectedTargets, selectionNotes} <-
            either (die' . unlines) pure (select (namedPackages ctx) elaboratedPlan optTargets)
        traverse_ (logInfo logger) selectionNotes
        if Map.null selectedTargets
            then -- Only 'Test' can get here; 'selectBuildTargets' never selects nothing.
                logInfo logger "No test suites to run."
            else () <$ buildSelected logger ctx optDryRun optVerbose True action selectedTargets elaboratedPlan env

-- | The packages @packages:@ lists by name. They are project packages
-- (DESIGN.md §4), as the local ones are.
namedPackages :: BaseContext -> Set PackageName
namedPackages BaseContext{ctxProjectConfig} =
    Set.fromList [pn | PackageVersionConstraint pn _ <- projectPackagesNamed ctxProjectConfig]

-- | Phases 0 and 1: read the lock, plan the whole project independently of
-- any target, bring the lock up to date and write @plan.json@. Returns the
-- plan and the environment it is to be built in.
planProject :: Logger -> BaseContext -> Options -> IO (ElaboratedInstallPlan, BuildEnvironment)
planProject logger BaseContext{..} Options{optDryRun, optLocked} = do
    -- Phase 0: read the lock, if there is one. It replaces solving; with
    -- --locked, nothing else may.
    let root = distProjectRootDirectory ctxDistDirLayout
    oldLock <- either die' pure =<< readLockFile root
    lockUse <- case oldLock of
        Nothing
            | optLocked -> die' (lockFileName ++ " is missing, and --locked does not allow creating it.")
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
            logger
            ctxDistDirLayout
            ctxCabalDirLayout
            ctxProjectConfig
            ctxLocalPackages
            lockUse
            Nothing
    newLock <-
        either die' pure $
            lockFromPlan root sourcePlan elaboratedShared totalIndexState
    updateLock logger root optDryRun optLocked oldLock newLock
    -- plan.json describes the plan with source packages in this build
    -- environment; it is maintained on every run, not cached with the plan,
    -- because the environment is not.
    writePlanExternalRepresentation
        (distProjectCacheFile ctxDistDirLayout "plan.json")
        elaboratedShared
        (concretise ctxDistDirLayout env sourcePlan)
    pure (elaboratedPlan, env)

-- | Phases 3 to 5 for the units a selection names: prune the plan to them,
-- find what is out of date, print the plan, build. Returns the pruned plan,
-- concrete: everything the selection needs, built unless this is a dry
-- run. With @reportUpToDate@ false, nothing is printed when nothing needs
-- building.
buildSelected ::
    Logger ->
    BaseContext ->
    Bool ->
    Bool ->
    Bool ->
    TargetAction ->
    Map UnitId [ComponentTarget] ->
    ElaboratedInstallPlan ->
    BuildEnvironment ->
    IO ConcreteInstallPlan
buildSelected logger ctx@BaseContext{..} optDryRun optVerbose reportUpToDate action selectedTargets elaboratedPlan env = do
    -- The plan so far is pure: what to build. From here on it is concrete:
    -- where things are, in this project and on this machine.
    let prunedPlan = concretise ctxDistDirLayout env (pruneInstallPlanToTargets action selectedTargets elaboratedPlan)

    -- Phase 3: find out what is out of date.
    pkgsBuildStatus <- rebuildTargetsDryRun prunedPlan
    let planToExecute = improveInstallPlanWithUpToDatePackages pkgsBuildStatus prunedPlan
    logDebug logger (InstallPlan.showInstallPlan planToExecute)

    -- Phase 4: the analysis of what is left, what building each unit
    -- consists of (DESIGN.md §8), and say what will happen.
    builds <- either die' return (analysePlan env ctxBuildSettings planToExecute)
    unless (not reportUpToDate && null (InstallPlan.executionOrder planToExecute)) $
        printPlan logger optVerbose ctx optDryRun (envShared env) planToExecute builds pkgsBuildStatus

    -- Phase 5: do it.
    unless optDryRun $ do
        buildOutcomes <-
            rebuildTargets
                logger
                ctxProjectConfig
                env
                planToExecute
                builds
                pkgsBuildStatus
                ctxBuildSettings
        reportBuildFailures optVerbose planToExecute buildOutcomes
    pure prunedPlan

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
updateLock :: Logger -> FilePath -> Bool -> Bool -> Maybe L.Lock -> L.Lock -> IO ()
updateLock logger root dryRun locked oldLock newLock = do
    case oldLock of
        Just old
            | L.lockIndexState newLock < L.lockIndexState old ->
                die' $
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
                die' $ case oldLock of
                    Nothing -> lockFileName ++ " is missing, and --locked does not allow creating it."
                    Just old ->
                        unlines $
                            (lockFileName ++ " would change, and --locked does not allow it:")
                                : map ("  " ++) (lockChanges old newLock)
            | dryRun -> logger <& LockEvent (report LockWouldBeCreated LockWouldChange)
            | otherwise -> do
                writeLockFile root newLock
                logger <& LockEvent (report LockCreated LockUpdated)
  where
    report created changed =
        LockReport
            { lockReportFile = lockFileName
            , lockReportOutcome = maybe created (const changed) oldLock
            , lockReportPackages = Map.size (L.lockPackages newLock)
            , lockReportChanges = maybe [] (`lockChanges` newLock) oldLock
            }

------------------------------------------------------------------------------
-- Printing the plan

-- | A reduced cabal-install @printPlan@, as a 'Plan' event: the build
-- profile and the units to build, in order, each with the reason it needs
-- building. The terminal renders it as cabal did; the JSON sink as data.
--
-- Dropped relative to cabal-install: the configure flags (profiling) on each
-- line, Backpack instantiations, and the "(interactive)" marker for repl.
printPlan ::
    Logger ->
    Bool ->
    BaseContext ->
    Bool ->
    ElaboratedSharedConfig ->
    ConcreteInstallPlan ->
    Map UnitId UnitBuild ->
    BuildStatusMap ->
    IO ()
printPlan logger verbose BaseContext{ctxProjectConfig} dryRun elaboratedShared plan builds pkgsBuildStatus =
    logger
        <& PlanEvent
            PlanReport
                { planDryRun = dryRun
                , planCompiler = showCompilerId (pkgConfigCompiler elaboratedShared)
                , planOptimisation = optimisation
                , planVerbose = verbose
                , planUnits = map unit (InstallPlan.executionOrder plan)
                }
  where
    optimisation =
        case packageConfigOptimization (projectConfigAllPackages ctxProjectConfig)
            <> packageConfigOptimization (projectConfigLocalPackages ctxProjectConfig) of
            Flag NoOptimisation -> "0"
            Flag NormalOptimisation -> "1"
            Flag MaximumOptimisation -> "2"
            NoFlag -> "1"

    unit :: ConcreteReadyPackage -> PlanUnit
    unit (ReadyPackage ConcreteUnit{unitPlan = elab}) =
        PlanUnit
            { unitPackage = prettyShow (packageId elab)
            , unitComponent = case elabPkgOrComp elab of
                ElabPackage _ -> Nothing
                ElabComponent comp -> Just (maybe "setup" prettyShow (compComponentName comp))
            , unitTargets = targets elab
            , unitStanzas = case elabPkgOrComp elab of
                ElabPackage _ | verbose -> showStanzas (elabStanzasEnabled elab)
                _ -> ""
            , unitFlags = showFlagAssignment (nonDefaultFlags elab)
            , unitReason = maybe "unknown status" showBuildStatus (Map.lookup (installedUnitId elab) pkgsBuildStatus)
            , unitSteps = maybe [] A.unitSteps (Map.lookup (installedUnitId elab) builds)
            }

    nonDefaultFlags :: ElaboratedConfiguredPackage -> FlagAssignment
    nonDefaultFlags elab = elabFlagAssignment elab `diffFlagAssignment` elabFlagDefaults elab

    -- Only per-package units (build-type Custom and friends) carry targets
    -- worth showing; a per-component unit is its target.
    targets :: ElaboratedConfiguredPackage -> [String]
    targets elab =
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
reportBuildFailures :: Bool -> ConcreteInstallPlan -> BuildOutcomes -> IO ()
reportBuildFailures verbose plan buildOutcomes
    | null failures = pure ()
    | otherwise = die' message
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
        | verbose || null directFailures = map renderFailure dependentFailures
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
        name = elabConfiguredName verbose elab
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
        [ elabPlanPackageName verbose (elaboratedPlanPackage pkg)
        | pkg <- InstallPlan.reverseDependencyClosure plan [uid]
        , installedUnitId pkg /= uid
        , null (InstallPlan.revDirectDeps plan (installedUnitId pkg))
        ]

    isDependentFailure DependentFailed{} = True
    isDependentFailure _ = False
