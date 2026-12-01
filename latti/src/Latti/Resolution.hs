{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RankNTypes #-}

-- | Planning's second stage (DESIGN.md §8): resolution, whose value is
-- what @latti.lock@ records. With a lock that fits the workspace, the
-- value is read from the lock; with one that does not, it is what does
-- not fit, and the command solves.
--
-- The stage is planning tasks ("Latti.Engine.Task"; DESIGN.md §11), in
-- one key space with the first stage's ("Latti.Workspace"), so that one
-- session brings both up to date and one database keeps them. What it
-- reads of the world is its inputs: the lock, the releases the lock
-- pins, and two registers, the toolchain and the configuration. A
-- register is read, never bound on: its value is what the toolchain's
-- probe found and what the project file and the command line configure,
-- and its digest is that of its value.
--
-- The registers are known only once the first stage is read: the
-- configuration is the project file's, and the toolchain is probed with
-- the compiler it names. The keys of both stages are one 'Tasks', made
-- when planning starts, and the registers are given to it later, before
-- a key of this stage is fetched ('planningTasks').
--
-- A pinned release is an input named by the version alone. Its digest is
-- the index state and the stamp of the index files, so it is read only by
-- a task that computes; the lock names the index state, and a version
-- read at a state is the same while the index files are.
module Latti.Resolution (
    -- * Keys
    Key (..),
    planningTasks,

    -- * Registers
    Registers (..),
    ToolchainRegister (..),
    Configuration (..),
    Pins (..),

    -- * The roots
    workspaceRoots,
) where

import qualified Data.Binary as Binary
import Data.ByteString (ByteString)
import qualified Data.Map.Strict as Map
import Data.Map.Strict (Map)
import Data.Maybe (catMaybes)
import System.FilePath ((</>))

import Distribution.Compiler (CompilerInfo)
import Distribution.Parsec (simpleParsec)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import Distribution.System (Platform)
import Distribution.Types.PackageId (PackageIdentifier)
import Distribution.Types.PackageName (PackageName)

import Distribution.Client.Dependency (DepResolverParams (..))
import Distribution.Client.ProjectConfig.Types (SolverSettings)
import Distribution.Client.ProjectPlanning.SolverParams (solverParams)
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.PackageSpecifier (PackageSpecifier (..))
import Distribution.Client.Types.SourcePackageDb (SourcePackageDb (..))
import Distribution.Solver.Types.OptionalStanza (OptionalStanza)
import qualified Distribution.Solver.Types.PackageIndex as PackageIndex
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))

import Latti.Engine.Digest (Digest, hashDigests, hashLazyBytes, hashString)
import Latti.Engine.Task
import Latti.Lock (Lock (..), parseLock)
import Latti.LockedPlan (LockProblem (..), Resolution, planFromLock, resolutionFromLock)
import Latti.Locking (lockFileName)
import Latti.Package.Read (modelPackageId)
import Latti.Path (fromFilePath)
import Latti.Workspace (Member (..), binary)
import qualified Latti.Workspace as W

-- | The toolchain, as resolution reads it: the target platform, the
-- compiler, and the packages installed with it.
data ToolchainRegister = ToolchainRegister
    { resolvingPlatform :: Platform
    , resolvingCompiler :: CompilerInfo
    , resolvingInstalled :: InstalledPackageIndex
    }

-- | The configuration, as resolution reads it: the solver's settings
-- (constraints, flag assignments, allow-newer and allow-older), the
-- optional stanzas each workspace package enables, and the packages
-- @packages:@ lists by name.
data Configuration = Configuration
    { configurationSolver :: SolverSettings
    , configurationStanzas :: Map PackageName (Map OptionalStanza Bool)
    , configurationNamed :: [PackageSpecifier (SourcePackage PackageLocation)]
    }

-- | How the releases a lock pins are read: a stamp that is the same while
-- what a version reads is, and the reading.
data Pins = Pins
    { pinsStamp :: String
    , pinsRead :: PackageIdentifier -> IO (Maybe (SourcePackage PackageLocation))
    }

-- | What the stage reads that the first stage decides.
data Registers = Registers
    { registerToolchain :: ToolchainRegister
    , registerConfiguration :: Configuration
    , registerPins :: Pins
    }

data Key a where
    -- | A key of the first stage.
    FirstStage :: W.Key a -> Key a
    -- | Input: @latti.lock@'s contents, if there is one. The name is
    -- fixed, as the project file's is.
    LockFile :: Key (Maybe ByteString)
    -- | Register: the toolchain.
    Toolchain :: Key ToolchainRegister
    -- | Register: the configuration.
    Settings :: Key Configuration
    -- | Input: a release the lock pins, at the lock's index state, if
    -- the index has it.
    Pinned :: PackageIdentifier -> Key (Maybe (SourcePackage PackageLocation))
    -- | The resolution the lock records, when it fits the workspace; what
    -- does not fit, or the pins the index disagrees with, when it does
    -- not.
    Resolved :: Key (Either [LockProblem] Resolution)

-- | The keys of the first two stages, for the running @latti@, a project
-- root and its project file, and the registers. Fetching a key of this
-- stage runs the action that gives the registers, which may fail until
-- they are known.
planningTasks :: Source () -> FilePath -> FilePath -> IO Registers -> Tasks Key
planningTasks latti root projectFile registers =
    Tasks
        { keyName = \case
            FirstStage k -> keyName workspace k
            LockFile -> KeyName "lock-file"
            Toolchain -> KeyName "toolchain"
            Settings -> KeyName "configuration"
            Pinned pid -> KeyName ("pinned " ++ prettyShow pid)
            Resolved -> KeyName "resolution"
        , keyNamed = \name@(KeyName text) -> case break (== ' ') text of
            ("lock-file", "") -> Just (SomeKey LockFile)
            ("toolchain", "") -> Just (SomeKey Toolchain)
            ("configuration", "") -> Just (SomeKey Settings)
            ("pinned", ' ' : pid) -> SomeKey . Pinned <$> simpleParsec pid
            ("resolution", "") -> Just (SomeKey Resolved)
            _ -> (\(SomeKey k) -> SomeKey (FirstStage k)) <$> keyNamed workspace name
        , keyDefinition = definition
        }
  where
    workspace = W.workspaceTasks latti root projectFile

    definition :: Key a -> Definition Key a
    definition = \case
        FirstStage k -> mapDefinition FirstStage (keyDefinition workspace k)
        LockFile -> Input (deferred (fileSource <$> fromFilePath (root </> lockFileName)))
        Toolchain -> Input (register registerToolchain digestToolchain)
        Settings -> Input (register registerConfiguration digestConfiguration)
        Pinned pid -> Input . source $ \_ -> do
            Pins{pinsStamp, pinsRead} <- registerPins <$> registers
            return (hashDigests [hashString "pinned", hashString (prettyShow pid), hashString pinsStamp], pinsRead pid)
        Resolved -> Kept binary resolved

    register :: (Registers -> r) -> (r -> Digest) -> Source r
    register get digest = source $ \_ -> do
        value <- get <$> registers
        return (digest value, return value)

    digestToolchain ToolchainRegister{resolvingPlatform, resolvingCompiler, resolvingInstalled} =
        hashLazyBytes (Binary.encode (resolvingPlatform, resolvingCompiler, resolvingInstalled))

    -- The settings' types have no serialised form but their 'Show',
    -- which is a function of the value.
    digestConfiguration Configuration{configurationSolver, configurationStanzas, configurationNamed} =
        hashString (show (configurationSolver, configurationStanzas, configurationNamed))

    -- Every task needs the running latti, so that no trace another latti
    -- made stands.
    first :: Needs Key x -> Needs Key x
    first needs = need (FirstStage W.Latti) *> needs

    -- Two rounds: the lock names the releases it pins.
    resolved :: Task Key (Either [LockProblem] Resolution)
    resolved =
        needing (first ((,,,) <$> need LockFile <*> need (FirstStage W.Packages) <*> need Toolchain <*> need Settings)) $ \case
            (Nothing, _, _, _) -> done (Left [Misfit (lockFileName ++ " is missing.")])
            (Just bytes, packages, tc, configuration) -> case (parseLock bytes, packages) of
                (Left _, _) -> done (Left [Misfit (lockFileName ++ " does not read.")])
                (_, Left _) -> done (Left [Misfit "The workspace does not read."])
                (Right lock, Right ws) ->
                    compute (traverse (need . Pinned) (Map.keys (lockPackages lock))) $
                        fits lock ws tc configuration . catMaybes

    -- The check is the plan's: the lock fits when a plan is made from it,
    -- with the source packages and the constraints the solver would be
    -- given.
    fits lock ws ToolchainRegister{resolvingPlatform, resolvingCompiler, resolvingInstalled} configuration pinned =
        let roots = workspaceRoots root ws ++ configurationNamed configuration
            sources = SourcePackageDb{packageIndex = PackageIndex.fromList pinned, packagePreferences = mempty, packageBlocks = mempty}
            params = solverParams (configurationSolver configuration) resolvingInstalled sources roots (configurationStanzas configuration)
         in resolutionFromLock lock
                <$ planFromLock
                    resolvingPlatform
                    resolvingCompiler
                    (depResolverInstalledPkgIndex params)
                    (depResolverSourcePkgIndex params)
                    roots
                    (depResolverConstraints params)
                    lock

-- | The workspace packages at a path, as the planner's roots, in the
-- order of @packages:@. A package whose file does not read is left out:
-- reading the workspace reports it.
workspaceRoots :: FilePath -> W.Workspace -> [PackageSpecifier (SourcePackage PackageLocation)]
workspaceRoots root W.Workspace{W.workspaceMembers} =
    [ SpecificSourcePackage
        SourcePackage
            { srcpkgPackageId = modelPackageId model
            , srcpkgModel = model
            , srcpkgSource = LocalUnpackedPackage (root </> memberDirectory)
            , srcpkgDescrOverride = Nothing
            }
    | Member{memberDirectory, memberPackage = Right (model, _)} <- workspaceMembers
    ]
