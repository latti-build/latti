{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | Planning's third stage (DESIGN.md §8): the configured target graph,
-- which is the units of the resolved plan and their edges
-- ("Latti.Unit.Make").
--
-- The stage is one planning task ("Latti.Engine.Task"; DESIGN.md §11),
-- in one key space with the stages before it ("Latti.Resolution"), so
-- that one session brings all three up to date and one database keeps
-- them. It reads the resolution, the lock for the tarball hashes it
-- pins, the workspace, the toolchain's probe, the configuration, the
-- releases the lock pins, and a register of its own, the package
-- options. Its value is every unit, as planning keeps them
-- ("Latti.Unit.Kept"): a change to any of these makes all of them
-- again.
--
-- The task is the lock's: its value is the graph of the resolution the
-- lock records, when the lock fits. With no lock, or with one the
-- command solves around, the command makes the graph of the solver's
-- resolution with the same function ('configuredGraph'), and nothing of
-- it is kept until a lock records that resolution.
--
-- What goes wrong making the units is the task's value too
-- ('GraphError'), kept with its message like any other and made again
-- when an input changes.
module Latti.TargetGraph (
    -- * Keys
    Key (..),
    planningTasks,

    -- * The register
    Options (..),

    -- * The graph
    GraphError (..),
    configuredGraph,
) where

import Data.Binary (Binary)
import qualified Data.Map.Strict as Map
import Data.Map.Strict (Map)
import Data.Maybe (catMaybes)
import GHC.Generics (Generic)
import Text.PrettyPrint (render)

import Distribution.Package (PackageId)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (compilerInfo)
import Distribution.Types.PackageName (PackageName)
import Distribution.Utils.LogProgress (LogMsg (..), runLogProgressPure)

import Distribution.Client.Dependency (DepResolverParams (..))
import Distribution.Client.HashValue (HashValue)
import Distribution.Client.ProjectConfig.Types (PackageConfig)
import Distribution.Client.ProjectPlanning.SetupPolicy (checkCustomSetup)
import Distribution.Client.ProjectPlanning.SolverParams (solverParams)
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.PackageSpecifier (PackageSpecifier)
import Distribution.Client.Types.SourcePackageDb (SourcePackageDb (..))
import qualified Distribution.Solver.Types.PackageIndex as PackageIndex
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))

import Latti.Engine.Digest (hashString)
import Latti.Engine.Task
import Latti.Lock (Lock (..), parseLock)
import Latti.LockedPlan (LockProblem (..), Resolution, planFromResolution)
import Latti.Locking (lockFileName, lockSourceHashes)
import Latti.Resolution (Configuration (..), workspaceRoots)
import qualified Latti.Resolution as R
import Latti.Resolved (ResolvedPackage (..), ResolvedPlan (..), planNamespaces)
import Latti.Toolchain (Installation, Toolchain (..))
import Latti.Unit.Kept (KeptGraph, keepPlan)
import Latti.Unit.Make (makeUnits)
import Latti.Workspace (binary)
import qualified Latti.Workspace as W

-- | The package options, as making the units reads them: whether
-- packages are built component by component, and the options the
-- configuration gives every package, the workspace packages, and each
-- package it names.
data Options = Options
    { optionsPerComponent :: Bool
    , optionsEveryPackage :: PackageConfig
    , optionsWorkspace :: PackageConfig
    , optionsNamed :: Map PackageName PackageConfig
    }

-- | Why there is no configured target graph.
data GraphError
    = -- | The lock gives no resolution: the task has no graph to make,
      -- and the command solves.
      Unresolved
    | -- | The resolution gives no plan, or a plan this @latti@ does not
      -- build: the message, as resolving reports one.
      Unplannable String
    | -- | The units of the plan cannot be made: what making them warned
      -- of before it stopped, and the message, with the package and the
      -- stanza it is about.
      Unconfigurable [String] String
    deriving (Generic)

instance Binary GraphError

data Key a where
    -- | A key of the stages before.
    Earlier :: R.Key a -> Key a
    -- | Register: the package options.
    PackageOptions :: Key Options
    -- | The configured target graph of the resolution the lock records.
    Graph :: Key (Either GraphError KeptGraph)

-- | The keys of planning's stages, for the running @latti@, the
-- toolchain's installation, a project root and its project file, and the
-- registers of the second stage and of this one. Fetching a key of a
-- stage runs the action that gives its registers, which may fail until
-- they are known.
planningTasks :: Source () -> Source Installation -> FilePath -> FilePath -> IO R.Registers -> IO Options -> Tasks Key
planningTasks latti toolchainInstallation root projectFile registers options =
    Tasks
        { keyName = \case
            Earlier k -> keyName earlier k
            PackageOptions -> KeyName "package-options"
            Graph -> KeyName "target-graph"
        , keyNamed = \name@(KeyName text) -> case text of
            "package-options" -> Just (SomeKey PackageOptions)
            "target-graph" -> Just (SomeKey Graph)
            _ -> (\(SomeKey k) -> SomeKey (Earlier k)) <$> keyNamed earlier name
        , keyDefinition = definition
        }
  where
    earlier = R.planningTasks latti toolchainInstallation root projectFile registers

    definition :: Key a -> Definition Key a
    definition = \case
        Earlier k -> mapDefinition Earlier (keyDefinition earlier k)
        -- The options' types have no serialised form but their 'Show',
        -- which is a function of the value.
        PackageOptions -> Input . source $ \_ -> do
            value@(Options perComponent everyPackage workspace named) <- options
            return (hashString (show (perComponent, everyPackage, workspace, named)), return value)
        Graph -> Kept binary graph

    -- Two rounds: the lock names the releases it pins. Every task needs
    -- the running latti, so that no trace another latti made stands.
    graph :: Task Key (Either GraphError KeptGraph)
    graph =
        needing
            ( need (Earlier (R.FirstStage W.Latti))
                *> ( (,,,,,)
                        <$> need (Earlier R.Resolved)
                        <*> need (Earlier R.LockFile)
                        <*> need (Earlier (R.FirstStage W.Packages))
                        <*> need (Earlier R.Probe)
                        <*> need (Earlier R.Settings)
                        <*> need PackageOptions
                   )
            )
            $ \case
                (Right resolution, Just bytes, Right workspace, toolchain, configuration, packageOptions)
                    | Right lock <- parseLock bytes ->
                        compute (traverse (need . Earlier . R.Pinned) (Map.keys (lockPackages lock))) $
                            fromResolution resolution lock workspace toolchain configuration packageOptions . catMaybes
                _ -> done (Left Unresolved)

    -- The plan of the resolution, over the source index the solver would
    -- have been given, with the releases the lock pins, and its units,
    -- with the tarball hashes the lock pins.
    fromResolution ::
        Resolution ->
        Lock ->
        W.Workspace ->
        Toolchain ->
        Configuration ->
        Options ->
        [SourcePackage PackageLocation] ->
        Either GraphError KeptGraph
    fromResolution resolution lock workspace toolchain configuration packageOptions pinned =
        let roots = workspaceRoots root workspace ++ configurationNamed configuration
            sources = SourcePackageDb{packageIndex = PackageIndex.fromList pinned, packagePreferences = mempty, packageBlocks = mempty}
            params = solverParams (configurationSolver configuration) (toolchainInstalled toolchain) sources roots (configurationStanzas configuration)
            hashes = lockSourceHashes lock
         in case planFromResolution
                (toolchainPlatform toolchain)
                (compilerInfo (toolchainCompiler toolchain))
                (depResolverInstalledPkgIndex params)
                (depResolverSourcePkgIndex params)
                roots
                (depResolverConstraints params)
                -- The resolution task checked the pins.
                (const (Right ()))
                resolution of
                Left problems -> Left (Unplannable (unlines ("the solver's resolution does not give a plan:" : map (("  " ++) . problemText) problems)))
                Right plan -> case [pid | (pid, package) <- Map.toList (planBuilt plan), RepoTarballPackage{} <- [srcpkgSource (resolvedSource package)], Map.notMember pid hashes] of
                    [] -> configuredGraph toolchain packageOptions roots hashes plan
                    -- A lock pins a release with its tarball's hash.
                    unpinned -> Left (Unplannable (lockFileName ++ " pins no tarball hash for " ++ unwords (map prettyShow unpinned) ++ "."))

    problemText (Misfit m) = m
    problemText (PinMismatch m) = m

-- | The configured target graph of a resolved plan, as planning keeps
-- it: its units, for the toolchain, the package options, the project's
-- packages and the hash of each repository tarball.
configuredGraph ::
    Toolchain ->
    Options ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    Map PackageId HashValue ->
    ResolvedPlan ->
    Either GraphError KeptGraph
configuredGraph Toolchain{toolchainPlatform, toolchainCompiler, toolchainPrograms} Options{optionsPerComponent, optionsEveryPackage, optionsWorkspace, optionsNamed} roots hashes plan =
    -- Solved or read from the lock, the plan may not use a Custom or
    -- Hooks package that does not say what its Setup is compiled
    -- against.
    case checkCustomSetup plan of
        problems@(_ : _) -> Left (Unplannable (unlines problems))
        [] ->
            case runLogProgressPure (makeUnits toolchainPlatform toolchainCompiler toolchainPrograms plan roots hashes optionsPerComponent optionsEveryPackage optionsWorkspace optionsNamed) of
                (messages, Left problem) -> Left (Unconfigurable (warnings messages) (render problem))
                (messages, Right units) -> Right (keepPlan units (planNamespaces plan) (warnings messages))
  where
    warnings messages = [render warning | WarnMsg warning <- messages]
