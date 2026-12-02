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
--    targets: the configured target graph ("Latti.Unit"). This also writes @plan.json@ (cabal-install does it there too,
--    not after the build). Then make the lock from the plan and compare it
--    with the one read: write it if it changed, or with @--locked@, stop.
-- 2. Resolve the targets against the workspace packages of the plan
--    ("Latti.Targets").
-- 3. Prune the plan to them ("Latti.Prune"), and analyse
--    it into unit records ("Latti.Analysis") and its action graph
--    ("Latti.Export"), the one @latti plan@ exports, with the sources of
--    every unit in place first.
-- 4. Dry run: the engine says which units it would build and why, from
--    its traces ("Latti.Build"). Print the plan. With @--dry-run@, stop.
-- 5. Build the graph with the engine and report failures.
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

import System.Directory (createDirectoryIfMissing, makeAbsolute)
import Control.Exception (SomeException, displayException, fromException)
import Control.Monad (unless, when)
import Data.Foldable (Foldable (..), traverse_)
import Data.List (intercalate, partition)
import Data.Map (Map)
import qualified Data.Map as Map
import GHC.Clock (getMonotonicTime)
import Latti.Analysis (UnitBuild, analysePlan)
import qualified Latti.Analysis as A
import Latti.Console (Console)
import Latti.Build (BuildFailure (..), BuildFailureReason (..), BuildOutcomes, Checked (..), UnitStatus (..), buildGraph, checkGraph, demandTests, ensureSources, loadTraces, prepareGraph, saveTraces)
import Latti.Export (planGraph)
import Data.Set (Set)
import qualified Data.Set as Set
import System.Exit (ExitCode (..))

import Distribution.Package (
    HasUnitId (..),
    Package (..),
    PackageName,
    UnitId,
    packageName,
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
import Distribution.Types.ComponentName (ComponentName)
import Distribution.Types.PackageVersionConstraint (PackageVersionConstraint (..))
import Latti.Logger (FinishedReport (..), LockOutcome (..), LockReport (..), Logger, Message (..), PlanReport (..), PlanUnit (..), logDebug, logInfo, (<&))

import Distribution.Client.DistDirLayout (
    CabalDirLayout (..),
    DistDirLayout (..),
    mkCabalDirLayout,
 )
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectPlanOutput (writePlanExternalRepresentation)
import Latti.ConcretePlan
import Distribution.Client.ProjectConfig (resolveBuildTimeSettings)
import Distribution.Client.ProjectConfig.Types (
    BuildTimeSettings,
    PackageConfig (..),
    ProjectConfig (..),
    ProjectConfigBuildOnly (..),
 )
import Distribution.Client.ProjectPlanning (rebuildInstallPlan)
import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..))
import Distribution.Client.Types.PackageLocation
    ( PackageLocation )
import Distribution.Client.Types.PackageSpecifier
    ( PackageSpecifier )
import Distribution.Client.Types.ReadyPackage
    ( GenericReadyPackage(..) )
import Distribution.Solver.Types.SourcePackage
    ( SourcePackage )

import Distribution.Client.IndexUtils.Timestamp (Timestamp (NoTimestamp))
import qualified Latti.Lock as L
import Latti.Engine.Task (fetch)
import Latti.Locking
import Latti.Planning (Planning (..))
import Latti.Resolution (Key (LockFile))
import Latti.TargetGraph (Key (Earlier))
import Latti.Prune (TargetAction (..), pruneToTargets)
import Latti.Targets
import Latti.Unit (Unit, UnitPlan)
import qualified Latti.Unit as Unit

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
    , ctxPlanning :: Planning
    -- ^ Planning's session, which read the workspace and goes on to
    -- resolution.
    }

-- | Build a 'BaseContext' the way cabal-install's
-- @establishProjectBaseContextWithRoot@ does, minus reading any file:
--
-- * fail if the project has no packages;
-- * create the dist directory and its cache directory (cabal-install does
--   this while reading the local packages, and 'rebuildInstallPlan' assumes
--   it has happened);
-- * lay out the logs directory from @projectConfigLogsDir@, falling back
--   to the default of 'mkCabalDirLayout';
-- * resolve the 'BuildTimeSettings' with 'resolveBuildTimeSettings'.
mkBaseContext ::
    Logger ->
    DistDirLayout ->
    ProjectConfig ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    Planning ->
    IO BaseContext
mkBaseContext logger ctxDistDirLayout ctxProjectConfig ctxLocalPackages ctxPlanning = do
    when (null ctxLocalPackages) $
        die' ("There are no packages in the project at " ++ distProjectRootDirectory ctxDistDirLayout ++ ".")
    createDirectoryIfMissing True (distDirectory ctxDistDirLayout)
    createDirectoryIfMissing True (distProjectCacheDirectory ctxDistDirLayout)
    let ProjectConfigBuildOnly{projectConfigLogsDir} = projectConfigBuildOnly ctxProjectConfig
    ctxCabalDirLayout <- mkCabalDirLayout (flagToMaybe projectConfigLogsDir)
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
    -- every workspace package.
    , optConsole :: Maybe Console
    -- ^ The live area of the terminal, for a build that has one
    -- (DESIGN.md §13, "Terminal output").
    }

-- | Run a command. Exits through 'die'' (so with a non-zero code) on a bad
-- target, a lock that @--locked@ does not let change, or a failed build;
-- returns normally otherwise, including when 'Test' finds no test suite to
-- run. 'Lock' stops after phase 1.
runCommand :: Logger -> BaseContext -> Command -> Options -> IO ()
runCommand logger ctx command opts@Options{optDryRun, optVerbose, optTargets, optConsole} = do
    (unitPlan, env) <- planProject logger ctx opts
    unless (command == Lock) $ do
        -- Phase 2: select what the targets ask for.
        let (select, action) = case command of
                Test -> (selectTestTargets, TargetActionTest)
                _ -> (selectBuildTargets, TargetActionBuild)
        TargetSelection{selectedTargets, selectionNotes} <-
            either (die' . unlines) pure (select (namedPackages ctx) unitPlan optTargets)
        traverse_ (logInfo logger) selectionNotes
        if Map.null selectedTargets
            then -- Only 'Test' can get here; 'selectBuildTargets' never selects nothing.
                logInfo logger "No test suites to run."
            else () <$ buildSelected logger ctx optConsole optDryRun optVerbose True action selectedTargets unitPlan env

-- | The packages @packages:@ lists by name. They are workspace packages
-- (DESIGN.md §4), as the ones at a path are.
namedPackages :: BaseContext -> Set PackageName
namedPackages BaseContext{ctxProjectConfig} =
    Set.fromList [pn | PackageVersionConstraint pn _ <- projectPackagesNamed ctxProjectConfig]

-- | Phases 0 and 1: read the lock, plan the whole project independently of
-- any target, bring the lock up to date and write @plan.json@. Returns the
-- plan and the environment it is to be built in.
planProject :: Logger -> BaseContext -> Options -> IO (UnitPlan, BuildEnvironment)
planProject logger BaseContext{..} Options{optDryRun, optLocked} = do
    -- Phase 0: read the lock, if there is one. It replaces solving; with
    -- --locked, nothing else may. It is an input of planning, read through
    -- its session, so that resolution reads the bytes read here.
    let root = distProjectRootDirectory ctxDistDirLayout
    oldLock <- either die' pure . readLockBytes root =<< fetch (planningSession ctxPlanning) (Earlier LockFile)
    lockUse <- case oldLock of
        Nothing
            | optLocked -> die' (lockFileName ++ " is missing, and --locked does not allow creating it.")
            | otherwise -> pure NoLock
        Just lock
            | optLocked -> pure (LockOnly lock)
            | otherwise -> pure (LockOrResolve lock)

    -- Phase 1: plan the whole project, independently of the targets, and
    -- bring the lock up to date with the plan.
    (unitPlan, namespaces, elaboratedShared, env, totalIndexState) <-
        rebuildInstallPlan
            logger
            ctxDistDirLayout
            ctxProjectConfig
            ctxLocalPackages
            ctxPlanning
            lockUse
    planned <-
        either die' pure $
            lockFromPlan root unitPlan namespaces elaboratedShared totalIndexState
    -- With a lock, planning read the index at the lock's index state, which
    -- need not be the timestamp of an entry: then the plan's state is the
    -- last entry before it. Both name the same index, and the lock keeps
    -- the one it has, as uv's lock keeps the exclude-newer it was given.
    let newLock = case oldLock of
            Just old
                | L.lockIndexState old /= NoTimestamp ->
                    planned{L.lockIndexState = L.lockIndexState old}
            _ -> planned
    updateLock logger root optDryRun optLocked oldLock newLock
    -- plan.json describes the plan in this build environment; it is
    -- maintained on every run, not cached with the plan, because the
    -- environment is not.
    writePlanExternalRepresentation
        (distProjectCacheFile ctxDistDirLayout "plan.json")
        elaboratedShared
        (concretise ctxDistDirLayout env unitPlan)
    pure (unitPlan, env)

-- | Phases 3 to 5 for the units a selection names: prune the plan to them,
-- find what is out of date, report the plan, build, and say how it went.
-- Returns the pruned plan, concrete: everything the selection needs, built
-- unless this is a dry run. With @reportUpToDate@ false, nothing is
-- printed when nothing needs building.
buildSelected ::
    Logger ->
    BaseContext ->
    Maybe Console ->
    Bool ->
    Bool ->
    Bool ->
    TargetAction ->
    Map UnitId [ComponentName] ->
    UnitPlan ->
    BuildEnvironment ->
    IO ConcreteInstallPlan
buildSelected logger ctx@BaseContext{..} console optDryRun optVerbose reportUpToDate action selectedTargets unitPlan env = do
    -- The plan so far is pure: what to build. From here on it is concrete:
    -- where things are, in this project and on this machine.
    let prunedPlan = concretise ctxDistDirLayout env (pruneToTargets action selectedTargets unitPlan)

    logDebug logger (InstallPlan.showInstallPlan prunedPlan)

    -- Phase 3: the analysis, what building each unit consists of
    -- (DESIGN.md §8), and the action graph, the one @latti plan@ exports.
    -- The sources come first: the inventory of a component reads them.
    builds <- either die' return (analysePlan env ctxBuildSettings prunedPlan)
    ensureSources logger ctxProjectConfig ctxBuildSettings prunedPlan builds
    root <- makeAbsolute (distProjectRootDirectory ctxDistDirLayout)
    -- The build reads and writes files: its paths are absolute.
    graph <- planGraph logger root (distDirectory ctxDistDirLayout) env ctxBuildSettings prunedPlan builds

    -- Phase 4: what the engine would build, from its traces, and say so.
    -- The test runs asked for run every time.
    demandTests graph
    traces <- loadTraces logger ctxDistDirLayout
    prepared <- prepareGraph logger ctxBuildSettings env graph
    Checked{checkedUnits = statuses, checkedCurrent, checkedDatabase, checkedRefreshed} <- checkGraph prepared traces
    let stale = Map.filter (\s -> case s of UnitStale _ -> True; UnitUpToDate -> False) statuses
    unless (not reportUpToDate && Map.null stale) $
        printPlan logger optVerbose ctx optDryRun (envShared env) prunedPlan builds stale

    -- Phase 5: do it, unless the dry run found nothing to do, when the
    -- build would run nothing and keep the database the dry run returned.
    -- The traces are kept before the failures are reported, which exits: a
    -- failed build ends with its error.
    when (not optDryRun && checkedCurrent && checkedRefreshed) $
        saveTraces ctxDistDirLayout checkedDatabase
    unless (optDryRun || checkedCurrent) $ do
        start <- getMonotonicTime
        (buildOutcomes, traces') <- buildGraph console (Map.mapMaybe reason stale) prepared checkedDatabase
        saveTraces ctxDistDirLayout traces'
        reportBuildFailures optVerbose prunedPlan buildOutcomes
        end <- getMonotonicTime
        let (compiler, optimisation) = buildProfile ctx (envShared env)
        unless (Map.null stale) $
            logger
                <& FinishedEvent
                    FinishedReport
                        { finishedUnits = Map.size stale
                        , finishedSeconds = end - start
                        , finishedCompiler = compiler
                        , finishedOptimisation = optimisation
                        }
    pure prunedPlan
  where
    reason (UnitStale why) = Just why
    reason UnitUpToDate = Nothing

------------------------------------------------------------------------------
-- The lock

-- | Compare the lock planning produced with the one on disk, and act:
-- nothing if they agree; with @--locked@, fail listing the changes; with
-- @--dry-run@, say what would change; otherwise write the new lock and say
-- what changed. A lock asking for a newer index than this machine has
-- never gets here: reading the index refuses it (@dieIfRequestedIdxIsNewer@
-- in "Distribution.Client.IndexUtils").
updateLock :: Logger -> FilePath -> Bool -> Bool -> Maybe L.Lock -> L.Lock -> IO ()
updateLock logger root dryRun locked oldLock newLock = do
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
-- building. The terminal renders it as cabal did under @--dry-run@ and
-- @-v@, and says only @Up to date@ otherwise (@DESIGN.md@ §13, "Terminal
-- output"); the JSON sink renders it as data.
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
    -- | The units that would build, and why.
    Map UnitId UnitStatus ->
    IO ()
printPlan logger verbose ctx dryRun elaboratedShared plan builds stale =
    logger
        <& PlanEvent
            PlanReport
                { planDryRun = dryRun
                , planCompiler = compiler
                , planOptimisation = optimisation
                , planVerbose = verbose
                , planUnits = [unit pkg | pkg <- InstallPlan.executionOrder plan, Map.member (installedUnitId pkg) stale]
                }
  where
    (compiler, optimisation) = buildProfile ctx elaboratedShared

    unit :: ConcreteReadyPackage -> PlanUnit
    unit (ReadyPackage ConcreteUnit{unitConfigured = elab}) =
        PlanUnit
            { unitPackage = prettyShow (packageId elab)
            , unitComponent = Unit.unitComponentLabel elab
            , unitTargets = targets elab
            , unitStanzas = case Unit.unitScope elab of
                Unit.WholePackage parts | verbose -> showStanzas (Unit.partStanzas parts)
                _ -> ""
            , unitFlags = showFlagAssignment (nonDefaultFlags elab)
            , unitReason = case Map.lookup (installedUnitId elab) stale of
                Just (UnitStale why) -> why
                _ -> "up to date"
            , unitSteps = maybe [] A.unitSteps (Map.lookup (installedUnitId elab) builds)
            }

    nonDefaultFlags :: Unit -> FlagAssignment
    nonDefaultFlags elab = Unit.unitFlags elab `diffFlagAssignment` Unit.unitFlagDefaults elab

    -- Only per-package units (build-type Custom and friends) carry targets
    -- worth showing; a per-component unit is its target.
    targets :: Unit -> [String]
    targets elab =
        map (Unit.showTarget (packageId elab)) (Unit.buildTargets (Unit.unitTargets elab))
            ++ map (("run " ++) . Unit.showTarget (packageId elab)) (Unit.testTargets (Unit.unitTargets elab))

-- | The build profile as the plan and the closing line show it: the
-- compiler id, @ghc-9.12.2@, and the optimisation level, @0@, @1@ or @2@.
buildProfile :: BaseContext -> ElaboratedSharedConfig -> (String, String)
buildProfile BaseContext{ctxProjectConfig} elaboratedShared = (showCompilerId (pkgConfigCompiler elaboratedShared), optimisation)
  where
    optimisation =
        case packageConfigOptimization (projectConfigAllPackages ctxProjectConfig)
            <> packageConfigOptimization (projectConfigLocalPackages ctxProjectConfig) of
            Flag NoOptimisation -> "0"
            Flag NormalOptimisation -> "1"
            Flag MaximumOptimisation -> "2"
            NoFlag -> "1"

------------------------------------------------------------------------------
-- Reporting failures

-- | A reduced cabal-install @dieOnBuildFailures@. For each unit that failed,
-- one paragraph: which component of which package, which phase, the exit code
-- or exception when it adds anything, and the build log when there is one.
-- Units skipped because a dependency failed, and units a failure stopped
-- before they started, are only counted, unless verbose. Exits with
-- 'die'' if anything failed.
--
-- Dropped relative to cabal-install: printing the build log inline, the
-- "simple case" that prints nothing, POSIX signal names, build reports.
reportBuildFailures :: Bool -> ConcreteInstallPlan -> BuildOutcomes -> IO ()
reportBuildFailures verbose plan buildOutcomes
    | null failures = pure ()
    | otherwise = die' message
  where
    failures :: [(Unit, BuildFailure)]
    failures =
        [ (unitConfigured unit, failure)
        | (uid, Left failure) <- Map.toList buildOutcomes
        , InstallPlan.Configured unit <- toList (InstallPlan.lookup plan uid)
        ]

    (stoppedFailures, otherFailures) =
        partition (isStopped . buildFailureReason . snd) failures

    (dependentFailures, directFailures) =
        partition (isDependentFailure . buildFailureReason . snd) otherFailures

    message =
        intercalate "\n" $
            map renderFailure directFailures ++ dependents ++ stopped

    dependents
        | null dependentFailures = []
        | verbose || null directFailures = map renderFailure dependentFailures
        | otherwise =
            [ show (length dependentFailures)
                ++ " more unit(s) were not built because a dependency failed (use -v to list them)."
            ]

    stopped
        | null stoppedFailures = []
        | verbose = map renderFailure stoppedFailures
        | otherwise =
            [ show (length stoppedFailures)
                ++ " more unit(s) were not built because the build stopped at the first failure"
                ++ " (use --keep-going to build them, -v to list them)."
            ]

    renderFailure :: (Unit, BuildFailure) -> String
    renderFailure (elab, BuildFailure{buildFailureReason, buildFailureLogFile, buildFailureLogTail}) =
        case buildFailureReason of
            DependentFailed dep ->
                "Did not build " ++ name ++ " because its dependency " ++ prettyShow dep ++ " failed."
            BuildStopped ->
                "Did not build " ++ name ++ " because the build stopped at the first failure."
            GracefulFailure msg -> msg
            ConfigureFailed e -> failed "Failed to configure " e
            BuildFailed e -> failed "Failed to build " e
            TestsFailed e -> failed "Tests failed for " e
            InstallFailed e -> failed "Failed to install " e
      where
        name = Unit.unitDisplayName verbose elab
        failed what e =
            what
                ++ name
                ++ requiredBy (installedUnitId elab)
                ++ "."
                ++ exceptionDetail e
                ++ logTail
                ++ maybe "" ("\n  Build log: " ++) buildFailureLogFile
        -- The end of the log, where the error is, before its path: the
        -- most important line last.
        logTail
            | null buildFailureLogTail = ""
            | otherwise = "\n  The end of its build log:" ++ concatMap ("\n    " ++) buildFailureLogTail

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
        [ planPackageName pkg
        | pkg <- InstallPlan.reverseDependencyClosure plan [uid]
        , installedUnitId pkg /= uid
        , null (InstallPlan.revDirectDeps plan (installedUnitId pkg))
        ]

    -- A unit of the plan to a person; an installed package by its name.
    planPackageName :: ConcretePlanPackage -> String
    planPackageName pkg = case pkg of
        InstallPlan.PreExisting ipkg
            | verbose -> prettyShow (installedUnitId ipkg)
            | otherwise -> prettyShow (packageName ipkg)
        InstallPlan.Configured unit -> Unit.unitDisplayName verbose (unitConfigured unit)
        InstallPlan.Installed unit -> Unit.unitDisplayName verbose (unitConfigured unit)

    isDependentFailure DependentFailed{} = True
    isDependentFailure _ = False

    isStopped BuildStopped = True
    isStopped _ = False
