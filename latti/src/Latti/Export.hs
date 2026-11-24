{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveFoldable #-}
{-# LANGUAGE DeriveFunctor #-}
{-# LANGUAGE DeriveTraversable #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | The action graph of a whole plan, as data (DESIGN.md §8, §13): every
-- unit's edges, from the fetch of its tarball to the run of its test
-- suites, with their inputs and outputs as files and their commands as
-- programs with arguments. "Latti.Export.Ninja" renders it as a Ninja
-- build and "Latti.Export.Json" as JSON; @latti plan@ ("Latti.Plan")
-- computes it.
--
-- The graph is what @latti build@ would do, taken apart. The unit
-- records come from "Latti.Analysis"; the component actions from
-- "Latti.Analysis.Component" over the inventory of the unpacked sources;
-- the Setup phases of a Custom or Hooks unit are one edge each, with a
-- stamp for an output where the phase has none to declare. What the
-- build does in-process that the graph has to say in files: an
-- in-library unit's registration is the write of its
-- @${pkgroot}@-relative records into its own db and a @ghc-pkg recache@
-- over it; the generated modules and headers are written at export time
-- and copied into place; a dependency edge between units is every
-- program-running edge of the dependent reading the dependency's
-- @package.cache@, its record, and its stamp ('unitStamp'), which stands
-- for what its build wrote. The edges are made with
-- absolute paths, which the build and the JSON export take as they are;
-- for the Ninja export, 'rootGraph' gives each its root ('Root'), and
-- the renderer makes them relative to the project root.
module Latti.Export (
    -- * The graph
    Graph (..),
    UnitGraph (..),
    Edge (..),
    edge,
    Discovered (..),
    Pool (..),
    Command (..),
    Run (..),
    Program (..),

    -- * Roots
    Root (..),
    Roots,
    rootDirectories,
    graphLayout,
    rootGraph,

    -- * Computing it
    planGraph,
    spelledGraph,

    -- * Paths
    relativePath,
    isUnder,
    spellPath,
) where

import Distribution.Client.HashValue (hashValue, showHashValue)
import qualified Distribution.Client.InLibrary as InLibrary
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectBuilding.SetupFlags (setupHsRegisterFlags)
import Distribution.Client.ProjectBuilding.UnpackedPackage
import Distribution.Client.ProjectConfig.Types (BuildTimeSettings (..))
import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..))
import Latti.Unit (Unit (unitCabalFile, unitDescription))
import Distribution.Client.SetupCompat (filterBuildFlags, filterConfigureFlags, filterRegisterFlags, filterTestFlags)
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.Repo (RemoteRepo (..), Repo (..))
import Distribution.Client.Utils (readMaybe)
import Latti.Action
import Latti.Analysis
import qualified Latti.Analysis.Graph as G
import Latti.Analysis.Autogen (generatedFiles, generatedModules)
import Latti.Analysis.Component (Discovery (..), componentActions, namesCompilerPlugin)
import Latti.Analysis.Sources (ComponentSources (..), inventory)
import Latti.Analysis.UnitOptions (UnitOptions (..), unitOptions)
import Latti.Cmd (Arg, argInputs, argOutputs, argText, inputArg, outputArg, pathArg, pieces, textArg)
import qualified Latti.Cmd as Cmd
import Latti.ConcretePlan
import Latti.Invocation (EnvValue (..))
import Latti.Logger (Logger)
import Latti.Path (RelPath, Rooted (..), dropSegments, fromFilePath, isPlain, pathText, relPath, renderRelPath, resolve, segments, textPath)
import Latti.Plugin (pluginDependencies, pluginModule, pluginPackage, pluginSource, pluginSupported)
import Latti.Process (detached)
import Latti.Provider (Providers, dependencyIndex, localBuildInfo, providers, unitRecords)

import Distribution.InstalledPackageInfo (InstalledPackageInfo, showInstalledPackageInfo)
import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Pretty (prettyShow)
import Distribution.Simple.BuildPaths (mkSharedLibName)
import Distribution.Simple.BuildWay (BuildWay (..))
import Distribution.Simple.Compiler
import Distribution.Simple.ConfigureScript (ConfigureInvocation (..), configureScriptArgument, configureScriptInvocation)
import Distribution.Simple.Flag (fromFlag, pattern Flag, pattern NoFlag)
import Distribution.Simple.LocalBuildInfo
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.PreProcess (Preprocessor (..))
import Distribution.Simple.PreProcess.Unlit (unlit)
import Distribution.Simple.Program hiding (Program)
import qualified Distribution.Simple.Program
import Distribution.Simple.Program.Db (configuredPrograms)
import Distribution.Simple.Program.GHC (ghcArgs, ghcReadsResponseFiles, splitRTSArgsBy)
import Distribution.Simple.Register (relocatableRecord)
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Simple.Utils (dieWithException, die', findHookedPackageDesc, ordNub, toUTF8LBS)
import Distribution.System (OS (..), Platform (..))
import Distribution.Types.BuildType (BuildType (..))
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.ParStrat (ParStratX (..))
import Distribution.Types.LocalBuildInfo (allTargetsInBuildOrder')
import Distribution.Types.TargetInfo (TargetInfo (..))
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.LogProgress (runLogProgress)
import Distribution.Utils.Path hiding ((<.>), (</>))
import qualified Distribution.Utils.Path as Path
import Network.URI (uriToString)

import Control.Monad (foldM, guard, unless, void, when)
import Control.Monad.State.Strict (StateT, evalStateT, get, gets, modify', put)
import Control.Monad.Trans.Class (lift)
import Data.Foldable (for_)
import qualified Data.ByteString.Lazy as LBS
import Data.List (dropWhileEnd, isPrefixOf, partition, sortOn, stripPrefix)
import Data.Map (Map)
import qualified Data.Map as Map
import Data.Maybe (fromMaybe, isJust, mapMaybe, maybeToList)
import qualified Data.Set as Set
import Data.Traversable (for)
import System.Directory (doesFileExist)
import System.OsPath (OsPath, OsString)
import System.FilePath (dropTrailingPathSeparator, hasTrailingPathSeparator, isAbsolute, joinPath, normalise, pathSeparator, splitDirectories, takeDirectory, takeFileName, (<.>), (</>))
import System.IO (stderr)
import Text.PrettyPrint (render)

--------------------------------------------------------------------------------
-- The graph

-- | The action graph of a plan, its paths of type @p@. 'planGraph'
-- gives it with paths ('OsPath'), absolute, which is what the build
-- runs. It is made with its paths as the code that names them spells
-- them ('FilePath', by 'spelledGraph'), since that code is Cabal's, and
-- that is the graph a renderer takes, which writes text: the JSON
-- export as it is, the Ninja export rooted ('Rooted' 'Root', by
-- 'rootGraph').
data Graph p = Graph
    { graphRoot :: FilePath
    -- ^ The project root, absolute. A path under it is the project's and
    -- is rendered relative to it.
    , graphRoots :: Roots
    -- ^ Where each root of the graph's paths is.
    , graphDistDirectory :: FilePath
    -- ^ The project's build directory, under the root.
    , graphPlatform :: Platform
    , graphCompilerId :: CompilerId
    , graphCompilerLibDir :: FilePath
    -- ^ The compiler's library directory, which the boot packages'
    -- records point into: the one path of the machine the commands
    -- name that is neither under the root nor a tool.
    , graphPrograms :: [(String, FilePath)]
    -- ^ The programs of the machine the build was configured with, by
    -- name: what the commands name a tool by its path may refer to.
    , graphSources :: [Edge p]
    -- ^ The fetch and unpack edges, one set per package from a repository.
    , graphHelpers :: [Edge p]
    -- ^ The edges of what the units' edges run that no unit builds: the
    -- dependency plugin, when a discovery edge runs it (DESIGN.md §10).
    , graphUnits :: [UnitGraph p]
    -- ^ The units, in the plan's order.
    }
    deriving (Functor, Foldable, Traversable)

-- | One unit's edges.
data UnitGraph p = UnitGraph
    { unitGraphUnit :: ConcreteUnit
    , unitGraphBuild :: UnitBuild
    , unitGraphEdges :: [Edge p]
    , unitGraphOutputs :: [p]
    -- ^ What building the unit means: the files its phony target names.
    , unitGraphTests :: [p]
    -- ^ The stamps of its test runs.
    }
    deriving (Functor, Foldable, Traversable)

-- | One build statement: what it writes, what it reads, and the commands
-- that do it, in Ninja's vocabulary. The explicit inputs are the files
-- the command names; the implicit ones are read but not named; the
-- order-only ones must exist first and do not make the edge stale.
data Edge p = Edge
    { edgeRule :: String
    -- ^ The kind of edge, for a reader: @ghc@, @preprocess@, @copy@, ...
    , edgeDescription :: String
    , edgeOutputs :: [p]
    , edgeImplicitOutputs :: [p]
    , edgeInputs :: [p]
    , edgeImplicitInputs :: [p]
    , edgeOrderOnly :: [p]
    , edgeCommands :: [Command p]
    -- ^ Run in order; the first that fails fails the edge.
    , edgePool :: Maybe Pool
    , edgeDyndep :: Maybe p
    -- ^ A file, written by a discovery edge this one depends on, that
    -- adds to this edge's inputs: the sources and CPP includes of a
    -- component's modules ('MakefileDyndep').
    , edgeDiscovered :: [Discovered p]
    -- ^ Where the edge says, once it ran, what it read that it could
    -- not name before (DESIGN.md §11).
    , edgeReadsSourceTree :: Bool
    -- ^ The edge reads files of its unit's sources that it neither
    -- names nor discovers, so the build takes a workspace unit's whole
    -- source tree as its input: preprocessing, a configure script, the
    -- Setup phases, an extra source that is neither C nor C++, a link
    -- with a library directory inside the package.
    }
    deriving (Functor, Foldable, Traversable)

-- | A file an edge writes about what it read.
data Discovered p
    = -- | A dependency file in Make's syntax, its relative paths relative
      -- to the directory: the C compiler's @-MD@, or a discovery edge's
      -- own. Ninja's @depfile@, when the directory is the root.
      Depfile p p
    | -- | GHC's interface dumps (@-ddump-hi@), whose @addDependentFile@
      -- usages are the files Template Haskell read: in the dump
      -- directory, as GHC names them from each module's source, which
      -- the makefile of the component's discovery edge names. GHC runs
      -- in the last directory.
      InterfaceDumps
        { dumpsMakefile :: p
        , dumpsDirectory :: p
        , dumpsRunDirectory :: p
        }
    deriving (Functor, Foldable, Traversable)

-- | An edge with nothing but its rule, description, outputs, inputs and
-- commands; the rest is empty.
edge :: String -> String -> [p] -> [p] -> [Command p] -> Edge p
edge rule description outputs inputs commands =
    Edge
        { edgeRule = rule
        , edgeDescription = description
        , edgeOutputs = outputs
        , edgeImplicitOutputs = []
        , edgeInputs = inputs
        , edgeImplicitInputs = []
        , edgeOrderOnly = []
        , edgeCommands = commands
        , edgePool = Nothing
        , edgeDyndep = Nothing
        , edgeDiscovered = []
        , edgeReadsSourceTree = False
        }

data Pool
    = -- | The terminal: test suites.
      ConsolePool
    | -- | A few at a time: downloads.
      FetchPool
    deriving (Eq, Show)

-- | What an edge runs. A program with its arguments, or one of the few
-- things the build does itself, which the renderer spells per platform.
data Command p
    = Exec (Run p)
    | -- | Write these bytes to this file: a generated input (an
      -- autogenerated module, a package db entry), written at export
      -- time and copied into place by the edge.
      Write p LBS.ByteString
    | Copy p p
    | CopyTree p p
    | Move p p
    | RemoveFile p
    | RemoveTree p
    | -- | Create the file, empty, or update its time: the output of an
      -- edge whose program writes nothing the graph can name.
      Touch p
    | -- | A file that changes whenever the edge's inputs do: @latti
      -- build@ writes their digests into it, since the engine compares
      -- contents; the export touches it, since Ninja compares times.
      Stamp p
    | -- | Write a response file of these arguments, for programs that
      -- run in the directory: an argument's path is spelled from it, as
      -- it would be on their command lines.
      ResponseFile
        { responseFileTo :: p
        , responseFileDirectory :: p
        , responseFileArguments :: [Arg p]
        }
    | -- | Download the URL to the file, which exists afterwards only if
      -- its SHA-256 is the one given.
      Fetch
        { fetchUrl :: String
        , fetchSha256 :: Maybe String
        , fetchTo :: p
        }
    | -- | Extract a tarball under a directory, leaving out one member.
      Unpack
        { unpackTarball :: p
        , unpackInto :: p
        , unpackExclude :: Maybe String
        -- ^ A member, as named in the archive.
        }
    | -- | The dyndep file of a component's compile edges, from the
      -- makefile @ghc -M@ wrote in the directory: each edge's output
      -- gains the modules' sources and CPP includes. Also writes a
      -- dependency file of the same files, the discovery edge's own.
      MakefileDyndep
        { dyndepMakefile :: p
        , dyndepDirectory :: p
        , dyndepTargets :: [p]
        , dyndepTo :: p
        , dyndepDepfile :: p
        }
    deriving (Functor, Foldable, Traversable)

-- | A program run in a directory.
data Run p = Run
    { runDirectory :: p
    , runProgram :: Program p
    , runArguments :: [Arg p]
    -- ^ Its paths are pieces (DESIGN.md §8, commands are values), each
    -- spelled by the renderer; some still hold paths as text: a
    -- preprocessor's, as Cabal's code builds them, and a Setup's or a
    -- configure script's, absolute by contract.
    , runResponseFile :: Maybe [Arg p]
    -- ^ Arguments the program reads from a response file, given after
    -- the others.
    , runEnvironment :: [(String, EnvValue)]
    , runAbsolute :: Bool
    -- ^ The program wants the paths under the root absolute, as a
    -- configure script and a Setup want their install directories: the
    -- shell supplies the root when the command runs.
    }
    deriving (Functor, Foldable, Traversable)

-- | What runs: a tool of the machine, named for the variable that stands
-- for it in the export, with the path latti found it at; or a file the
-- graph builds, or the user names, by its path.
data Program p
    = Tool String FilePath
    | Path p
    deriving (Functor, Foldable, Traversable)

--------------------------------------------------------------------------------
-- Roots

-- | Where a path of the graph is rooted (DESIGN.md §8, rooted paths): the
-- project, its build directory, a unit's directory below that, a
-- package's sources, or, for a file of the machine (a tool, the
-- compiler's installation), the whole path. The edges are made from
-- absolute paths, and 'rootGraph' roots each by the deepest root it lies
-- under ('rootIn'), at that one place, for the export: the build takes
-- them absolute, and has no use for their roots. Of a component's steps,
-- the paths the constructor is given (an output, an artifact, a file a
-- command reads or writes) are rooted by the same rule where they enter
-- its unit's analysis, from the unit's own roots ('rootStepPath'), and
-- resolved for the edge; the others, most of a command's arguments, are
-- only made absolute ('stepFilePath'). An edge of a unit written by
-- hand is rooted the same way where it enters ('actionIn'). Rooted
-- paths in the analysis itself are TASK-48 of the backlog.
data Root
    = Project
    | BuildDir
    | UnitDir UnitId
    | Sources PackageId
    | Unrooted FilePath
    deriving (Eq, Ord, Show)

-- | Where each root is, absolute, and the root of each such directory.
data Roots = Roots
    { rootsLayout :: Map Root FilePath
    , rootsPaths :: Map Root OsPath
    -- ^ The layout as a rooted path resolves against it, each directory
    -- by its text ('textPath'), as a rooted path's segments are: these
    -- paths are compared and spelled again, and never opened.
    , rootsByDirectory :: Directories
    , rootsUnder :: [(FilePath, Directories)]
    -- ^ The build directory and the project, the deeper first: each as
    -- the layout has it, with a separator, and its directory of the
    -- trie. Nearly every path of a plan is under one of them, spelled
    -- plainly, and is rooted from there without being normalised
    -- ('rootIn').
    }

-- | The roots by their directories' segments, a segment a level: the
-- root at this directory, if any, and the directories below it. Every
-- path of the graph is rooted, so a path is looked up a segment at a
-- time, once, rather than by each of its prefixes in turn.
data Directories = Directories (Maybe Root) (Map OsString Directories)

-- | The roots at these directories. Where two share a directory (a
-- package at the project root), the earlier is the directory's root. A
-- directory is kept normalised and without a trailing separator, which
-- 'normalise' leaves on @dir/.@.
rootsFrom :: [(Root, FilePath)] -> Roots
rootsFrom dirs =
    Roots
        { rootsLayout = layout
        , rootsPaths = Map.map textPath layout
        , rootsByDirectory = trie
        , rootsUnder =
            sortOn
                (negate . length . fst)
                [ (dir ++ [pathSeparator], below)
                | root <- [BuildDir, Project]
                , Just dir <- [Map.lookup root layout]
                , not (hasTrailingPathSeparator dir)
                , Just below <- [descend trie (directorySegments dir)]
                ]
        }
  where
    layout = Map.fromList [(root, directory dir) | (root, dir) <- dirs]
    trie = foldl (\t (root, dir) -> insert root (directorySegments (directory dir)) t) (Directories Nothing Map.empty) dirs
    descend d segs = case segs of
        [] -> Just d
        seg : rest | Directories _ below <- d -> Map.lookup seg below >>= \d' -> descend d' rest
    directory = dropTrailingPathSeparator . normalise
    insert root segs (Directories here below) = case segs of
        [] -> Directories (Just (fromMaybe root here)) below
        seg : rest -> Directories here (Map.insert seg (insert root rest (Map.findWithDefault (Directories Nothing Map.empty) seg below)) below)

-- | The segments of a directory as the trie keys them.
directorySegments :: FilePath -> [OsString]
directorySegments = map textPath . splitDirectories

-- | Each root and its directory.
rootDirectories :: Roots -> [(Root, FilePath)]
rootDirectories = Map.toList . rootsLayout

-- | Where a root is.
rootLayout :: Roots -> Root -> FilePath
rootLayout Roots{rootsLayout} root = case root of
    Unrooted path -> path
    _ -> fromMaybe (error ("rootLayout: no directory for " ++ show root)) (Map.lookup root rootsLayout)

-- | Where a root is, as a path.
rootPath :: Roots -> Root -> OsPath
rootPath Roots{rootsPaths} root = case root of
    Unrooted path -> textPath path
    _ -> fromMaybe (error ("rootPath: no directory for " ++ show root)) (Map.lookup root rootsPaths)

-- | Where the graph's roots are.
graphLayout :: Graph p -> Root -> OsPath
graphLayout = rootPath . graphRoots

-- | An absolute path under the deepest root it lies under, without
-- climbing; the whole path, 'Unrooted' and normalised, under none.
rootIn :: Roots -> FilePath -> Rooted Root
rootIn Roots{rootsByDirectory = Directories _ top, rootsUnder} path
    -- A path spelled plainly under the build directory or the project is
    -- normalised already, and every root it lies under is at or below
    -- that directory.
    | rooted : _ <-
        [ rooted
        | (prefix, below) <- rootsUnder
        , Just rest <- [stripPrefix prefix path]
        , isPlain rest
        , Right rel <- [relPath rest]
        , Just rooted <- [rootBelow below rel]
        ] =
        rooted
    | otherwise = case [Rooted root rel | (root, rest) <- under top (splitDirectories normalised) [], Right rel <- [relPath (joinPath rest)]] of
        rooted : _ -> rooted
        [] -> Rooted (Unrooted normalised) mempty
  where
    normalised = normalise path
    -- The roots the path lies under, deepest first, each with the rest
    -- of the path below it.
    under below segs found = case segs of
        seg : rest
            | Just (Directories here below') <- Map.lookup (textPath seg) below ->
                under below' rest (maybe found (\root -> (root, rest) : found) here)
        _ -> found

-- | The directory of the trie at an absolute directory, if any root is
-- at it or below it.
directoryAt :: Roots -> FilePath -> Maybe Directories
directoryAt Roots{rootsByDirectory} dir = go rootsByDirectory (directorySegments (dropTrailingPathSeparator (normalise dir)))
  where
    go d [] = Just d
    go (Directories _ below) (seg : rest) = Map.lookup seg below >>= \d -> go d rest

-- | A path below a directory of the trie, under the deepest root it lies
-- under: the directory's own, unless one is below it on the way.
rootBelow :: Directories -> RelPath -> Maybe (Rooted Root)
rootBelow (Directories here below) rel = go below 0 (segments rel) (fmap (\root -> (root, 0)) here)
  where
    go m depth segs found = case segs of
        seg : rest
            | Just (Directories here' below') <- Map.lookup seg m ->
                go below' (depth + 1) rest (maybe found (\root -> Just (root, depth + 1)) here')
        _ -> fmap (\(root, n) -> Rooted root (dropSegments n rel)) found

-- | The graph with its paths rooted: for the Ninja export.
rootGraph :: Graph FilePath -> Graph (Rooted Root)
rootGraph g = fmap (rootIn (graphRoots g)) g

--------------------------------------------------------------------------------
-- Computing it

-- | The graph of a concrete plan, given the record of every unit in it.
-- The sources of every unit must be in place: the inventory of each
-- component reads them.
--
-- The code that names the graph's paths holds 'FilePath's, Cabal's among
-- it, and here, once, each becomes the path it names, by the encoding
-- the file system gives a 'FilePath' ('fromFilePath'). Past this point
-- a path of the graph is an 'OsPath'.
planGraph ::
    Logger ->
    -- | The project root, absolute.
    FilePath ->
    -- | The project's build directory.
    FilePath ->
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    Map UnitId UnitBuild ->
    IO (Graph OsPath)
planGraph logger root dist env settings plan builds =
    -- Without the fetch and unpack edges, which only an export runs
    -- (DESIGN.md §8): a build fetches in-process, and working out what
    -- each unpack edge writes is most of the cost of making them.
    traverse fromFilePath =<< unitsGraph logger root dist env settings plan builds

-- | The graph as it is made, its paths as spelled: for a renderer,
-- which writes them as text and opens none.
spelledGraph ::
    Logger ->
    FilePath ->
    FilePath ->
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    Map UnitId UnitBuild ->
    IO (Graph FilePath)
spelledGraph logger root dist env settings plan builds = do
    g <- unitsGraph logger root dist env settings plan builds
    sources <- sourceEdges (graphRoots g) dist (graphUnits g)
    return g{graphSources = sources}

-- | The graph of the plan's units and of what their edges run that no
-- unit builds, with no fetch or unpack edge.
unitsGraph ::
    Logger ->
    FilePath ->
    FilePath ->
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    Map UnitId UnitBuild ->
    IO (Graph FilePath)
unitsGraph logger root dist env settings plan builds = do
    let provs = providers env plan
        units =
            [ (unit, build)
            | InstallPlan.Configured unit <- InstallPlan.reverseTopologicalOrder plan
            , Just build <- [Map.lookup (installedUnitId unit) builds]
            ]
        -- A unit's directory is below the build directory, and a
        -- package's sources may be the project root, or below it.
        roots =
            rootsFrom $
                [(UnitDir (installedUnitId unit), unitBuildDirectory unit) | (unit, _) <- units]
                    ++ [(Sources (packageId unit), getSymbolicPath (unitWorkDir build)) | (unit, build) <- units]
                    ++ [(BuildDir, dist), (Project, root)]
        unitRoots = Set.fromList [UnitDir (installedUnitId unit) | (unit, _) <- units]
    plugin <- dependencyPlugin roots dist env
    -- Dependencies first: a unit reads of the units it depends on what
    -- their analyses provide (@done@).
    unitGraphs <-
        reverse . snd
            <$> foldM
                ( \(done, gs) (unit, build) -> do
                    (g, provides) <- unitGraph logger root roots unitRoots env settings plan provs plugin done unit build
                    return (provide (installedUnitId unit) provides done, g : gs)
                )
                (Done{doneUnits = Map.empty, doneByPath = maybe Set.empty pluginProvides plugin, doneDbs = Map.empty}, [])
                units
    -- The plugin's edges, when an edge runs it: a plan of dependencies
    -- alone has no discovery edge.
    let helpers = case plugin of
            Just Plugin{pluginReads, pluginEdges}
                | or [any (`elem` pluginReads) (edgeImplicitInputs e) | g <- unitGraphs, e <- unitGraphEdges g] -> pluginEdges
            _ -> []
    return
        Graph
            { graphRoot = root
            , graphRoots = roots
            , graphDistDirectory = dist
            , graphPlatform = pkgConfigPlatform (envShared env)
            , graphCompilerId = compilerId (pkgConfigCompiler (envShared env))
            , graphCompilerLibDir = fromMaybe "" (Map.lookup "LibDir" (compilerProperties (pkgConfigCompiler (envShared env))))
            , graphPrograms = [(programId prog, programPath prog) | prog <- configuredPrograms (envPrograms env)]
            , graphSources = []
            , graphHelpers = helpers
            , graphUnits = unitGraphs
            }

-- | What a unit's analysis hands the units that depend on it: the files
-- of its provider (DESIGN.md §8), each the path of an artifact its own
-- actions write. A dependent's analysis makes its artifacts of these
-- ('G.provided'), and of no path it works out: a file under another
-- unit's directory that the unit does not provide is an error of the
-- analysis.
data Provided = Provided
    { providedDirectory :: FilePath
    -- ^ The unit's directory.
    , providedRegistered :: Maybe Registered
    -- ^ What a dependent reads of it as a unit of its closure, when it
    -- registers.
    , providedLinked :: [Rooted Root]
    -- ^ What it links: an executable another unit runs as a build tool
    -- among them.
    , providedData :: [Rooted Root]
    -- ^ The data files it copies into its directory, which its
    -- executables read.
    , providedBySetup :: Bool
    -- ^ A Setup builds it, whose phases install files no action
    -- declares: an executable of its is read undeclared
    -- ('G.undeclared').
    }

-- | What a dependent reads of a unit that registers (DESIGN.md §8, "What
-- a dependent reads of a unit").
data Registered = Registered
    { registeredDb :: !(Rooted Root)
    -- ^ The unit's package db.
    , registeredRecord :: !(Rooted Root)
    -- ^ The db's cache, which is the unit's record as GHC reads it:
    -- written before the unit's build.
    , registeredHeaders :: [Rooted Root]
    -- ^ The headers it installs, which a module of a dependent may
    -- include through CPP: copies, which wait for no compile.
    , registeredLibraries :: [Rooted Root]
    -- ^ What a link reads of it: the libraries its actions archive and
    -- link, or its stamp when a Setup builds it, whose phases declare
    -- no library.
    , registeredStamp :: !(Rooted Root)
    -- ^ The unit's stamp ('unitStamp'): the unit whole.
    }

-- | What a unit provides, from the artifacts its actions wrote, and
-- evaluated: it outlives the unit's analysis, and a list left
-- unevaluated would keep the whole of the analysis's state with it, for
-- every unit of the plan.
unitProvides :: FilePath -> Maybe Registered -> [G.Artifact Root] -> [G.Artifact Root] -> Bool -> Provided
unitProvides directory registered' linked copied bySetup =
    registered' `seq` each linked' `seq` each copied' `seq` Provided{providedDirectory = directory, providedRegistered = registered', providedLinked = linked', providedData = copied', providedBySetup = bySetup}
  where
    linked' = map G.artifactPath linked
    copied' = map G.artifactPath copied
    each = foldr seq ()

-- | What the units analysed so far provide, for the ones after them.
data Done = Done
    { doneUnits :: Map UnitId Provided
    , doneByPath :: Set.Set (Rooted Root)
    -- ^ Every file they provide, and the plugin's: for a path a step
    -- holds.
    , doneDbs :: Map (Rooted Root) Registered
    -- ^ The unit that registers into each package db, as a dependent
    -- reads it.
    }

provide :: UnitId -> Provided -> Done -> Done
provide uid p@Provided{providedRegistered, providedLinked, providedData} Done{doneUnits, doneByPath, doneDbs} =
    units `seq` byPath `seq` dbs `seq` Done{doneUnits = units, doneByPath = byPath, doneDbs = dbs}
  where
    units = Map.insert uid p doneUnits
    byPath = foldl' (flip Set.insert) doneByPath (concat [registeredRecord : registeredStamp : registeredHeaders ++ registeredLibraries | Just Registered{registeredRecord, registeredStamp, registeredHeaders, registeredLibraries} <- [providedRegistered]] ++ providedLinked ++ providedData)
    dbs = maybe doneDbs (\registered' -> Map.insert (registeredDb registered') registered' doneDbs) providedRegistered

-- | A file a unit reads of another.
data Reads
    = -- | What the other unit's analysis provides.
      Provides (Rooted Root)
    | -- | What a Setup phase of the other unit installs, which no action
      -- declares.
      Installs (Rooted Root)
    | -- | A file under no unit's directory: of the machine.
      Outside (Rooted Root)

-- | What the unit's edges have in common.
data Context = Context
    { ctxRoot :: FilePath
    , ctxUnit :: ConcreteUnit
    , ctxUnitDir :: FilePath
    -- ^ The unit's directory under the project's build directory.
    , ctxSourceDir :: FilePath
    -- ^ Where its sources are: where its programs run.
    , ctxWorkDir :: SymbolicPath CWD (Dir Pkg)
    , ctxLocal :: Bool
    -- ^ A workspace unit, whose sources may change under the build: its
    -- compiles discover what they read (DESIGN.md §11). A
    -- tarball's sources are pinned by its hash, which the plan holds.
    , ctxPlatform :: Platform
    , ctxCompiler :: Compiler
    , ctxClosure :: [Registered]
    -- ^ The units of its closure that the plan builds, by the dbs of
    -- its stack: what an edge of the unit reads of the units it depends
    -- on, each what its unit provides ('Provided').
    , ctxTools :: [Reads]
    -- ^ The executables it depends on, with their data files.
    , ctxUnpacked :: Maybe FilePath
    -- ^ What must be in place first: the unpacked sources, by the file
    -- that says they are.
    , ctxProvided :: Set.Set (Rooted Root)
    -- ^ Every file the units before this one provide: for a path a step
    -- holds.
    , ctxDbs :: Map (Rooted Root) Registered
    -- ^ The unit that registers into each package db, of those.
    , ctxElsewhere :: Set.Set Root
    -- ^ The directories of the other units: a file under one that its
    -- unit does not provide is no source.
    , ctxDataDirs :: [(String, EnvValue)]
    -- ^ The @<pkg>_datadir@ variables of the plan's units with data
    -- files, for the programs the plan builds.
    , ctxPlugin :: Maybe Plugin
    -- ^ The dependency plugin, when the compiler can run it: what a
    -- workspace component's discovery edge runs in place of @ghc -M@.
    , ctxRoots :: Roots
    , ctxSourceRoots :: Maybe Directories
    -- ^ The roots at and below the unit's sources, where a relative path
    -- of its steps lies.
    , ctxUnitPrefix :: FilePath
    -- ^ The unit's directory as the layout has it, with a separator: the
    -- prefix of an absolute path of its steps under it.
    , ctxSourcePrefix :: Maybe FilePath
    -- ^ The directory of the unit's sources as the layout has it, with a
    -- separator, when a root is at it: what a relative path of its steps
    -- is below ('stepFilePath').
    }

-- | A unit's edges, and what it provides.
unitGraph ::
    Logger ->
    FilePath ->
    Roots ->
    -- | The directory of every unit of the plan.
    Set.Set Root ->
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    Providers ->
    Maybe Plugin ->
    -- | What the units before this one provide.
    Done ->
    ConcreteUnit ->
    UnitBuild ->
    IO (UnitGraph FilePath, Provided)
unitGraph logger root roots unitRoots env settings plan provs plugin done@Done{doneUnits, doneByPath, doneDbs} unit build@UnitBuild{..} = do
    -- What it reads of the units it depends on, each from what its unit
    -- provides: the dbs of its stack that the plan builds; a build tool
    -- the plan builds, its executable and the data files its unit
    -- copies, which the tool reads through its @<pkg>_datadir@ variable.
    closure <- for [db | SpecificPackageDB db <- unitPackageDBStack unit, db `isUnder` root] (registered roots done)
    exes <- for [exe | (_, exe, _) <- unitExeDependencies plan unit] $ \exe ->
        let path = rootIn roots exe
         in case path of
                _ | Set.member path doneByPath -> return (Provides path)
                Rooted (UnitDir uid) _ -> case Map.lookup uid doneUnits of
                    Just Provided{providedBySetup = True} -> return (Installs path)
                    _ -> die' ("the executable " ++ exe ++ " is under the directory of a unit that does not link it")
                _ -> return (Outside path)
    let dataFiles =
            [ Provides file
            | dir <- unitExeDependencyPaths unit
            , Provided{providedDirectory, providedData} <- Map.elems doneUnits
            , dir `isUnder` providedDirectory
            , file <- providedData
            ]
        ctx =
            Context
                { ctxRoot = root
                , ctxUnit = unit
                , ctxUnitDir = unitBuildDirectory unit
                , ctxSourceDir = getSymbolicPath unitWorkDir
                , ctxWorkDir = unitWorkDir
                , ctxLocal = case unitSource of
                    LocalSource -> True
                    TarballSource{} -> False
                , ctxPlatform = pkgConfigPlatform (envShared env)
                , ctxCompiler = pkgConfigCompiler (envShared env)
                , ctxClosure = closure
                , ctxTools = exes ++ dataFiles
                , ctxUnpacked = unpackedStamp unit build
                , ctxProvided = doneByPath
                , ctxDbs = doneDbs
                , ctxElsewhere = Set.delete (UnitDir (installedUnitId unit)) unitRoots
                , ctxDataDirs = [(var, EnvSet dir) | (var, Just dir) <- dataDirsEnvironment plan]
                , ctxPlugin = plugin
                , ctxRoots = roots
                , ctxSourceRoots = directoryAt roots (getSymbolicPath unitWorkDir)
                , ctxUnitPrefix = rootLayout roots (UnitDir (installedUnitId unit)) ++ [pathSeparator]
                , ctxSourcePrefix = case directoryAt roots (getSymbolicPath unitWorkDir) of
                    Just (Directories (Just sourceRoot) _) -> Just (rootLayout roots sourceRoot ++ [pathSeparator])
                    _ -> Nothing
                }
    ((edges, outputs, tests), provides) <- case unitSetup of
        InLibrary -> inLibraryGraph logger env settings plan provs ctx build
        SetupExecutable{} -> setupGraph env settings plan ctx build
    return
        ( UnitGraph
            { unitGraphUnit = unit
            , unitGraphBuild = build
            , unitGraphEdges = edges
            , unitGraphOutputs = outputs
            , unitGraphTests = tests
            }
        , provides
        )

-- | What a dependent reads of a package db under the project: what the
-- unit that registers into it provides.
registered :: Roots -> Done -> FilePath -> IO Registered
registered roots Done{doneDbs} db = case Map.lookup (rootIn roots db) doneDbs of
    Just unit -> return unit
    Nothing -> die' ("the package db " ++ db ++ " is under the project, and no unit of the plan registers into it")

-- | The file whose existence says a tarball unit's sources are unpacked:
-- the package's @.cabal@ file, written last by the unpack edge.
unpackedStamp :: ConcreteUnit -> UnitBuild -> Maybe FilePath
unpackedStamp unit UnitBuild{unitSource, unitWorkDir} = case unitSource of
    LocalSource -> Nothing
    TarballSource{} -> Just (getSymbolicPath unitWorkDir </> prettyShow (packageName unit) <.> "cabal")

--------------------------------------------------------------------------------
-- The dependency plugin

-- | The dependency plugin as a build makes it (DESIGN.md §10): from the
-- source latti carries ("Latti.Plugin"), compiled
-- against the compiler's boot packages into a shared library, and
-- registered in a package db of its own, which a discovery edge names.
data Plugin = Plugin
    { pluginDB :: FilePath
    , pluginReads :: [FilePath]
    -- ^ What a discovery edge reads of it: the db's cache, and the
    -- library, which may change when the record does not.
    , pluginProvides :: Set.Set (Rooted Root)
    -- ^ The same files, as its actions wrote them: a discovery edge's
    -- step names them by path.
    , pluginEdges :: [Edge FilePath]
    }

-- | The plugin, under the project's build directory, when the compiler
-- can run it ('pluginSupported') and the boot packages it imports are
-- installed, the dependencies of the compiler's own @ghc@ package.
-- Otherwise a discovery edge runs @ghc -M@.
dependencyPlugin :: Roots -> FilePath -> BuildEnvironment -> IO (Maybe Plugin)
dependencyPlugin roots dist env = for (pluginActions dist env) $ \(db, reads', edges) -> do
    (written, sectioned) <-
        runAnalysisOf "the dependency plugin" roots (const False) False $
            concatMap (uncurry (++)) <$> mapM (actionOf scope Building) edges
    let wrote = Set.fromList (map G.artifactPath written)
    provides <- for reads' $ \file ->
        if Set.member (rootIn roots file) wrote
            then return (rootIn roots file)
            else die' ("no action of the dependency plugin writes " ++ file)
    return Plugin{pluginDB = db, pluginReads = reads', pluginProvides = Set.fromList provides, pluginEdges = map snd sectioned}
  where
    scope = Scope{scopeRoots = roots, scopeProvided = Set.empty, scopeUnitDir = Nothing}

-- | The plugin's db, what a discovery edge reads of it, and its actions
-- with their paths as spelled.
pluginActions :: FilePath -> BuildEnvironment -> Maybe (FilePath, [FilePath], [Edge FilePath])
pluginActions dist BuildEnvironment{envShared, envPrograms, envInstalled} = do
    let comp = pkgConfigCompiler envShared
        platform = pkgConfigPlatform envShared
    guard (pluginSupported comp)
    ghc <- lookupProgram ghcProgram envPrograms
    ghcPkg <- lookupProgram ghcPkgProgram envPrograms
    ghcInfo <-
        case [ipi | (version, ipis) <- PackageIndex.lookupPackageName envInstalled (mkPackageName "ghc"), version == compilerVersion comp, ipi <- ipis] of
            ipi : _ -> Just ipi
            [] -> Nothing
    let ghcDeps = ghcInfo : mapMaybe (PackageIndex.lookupUnitId envInstalled) (IPI.depends ghcInfo)
    deps <- for pluginDependencies $ \name ->
        case [IPI.installedUnitId ipi | ipi <- ghcDeps, packageName ipi == name] of
            uid : _ -> Just uid
            [] -> Nothing
    let dir = dist </> "helpers" </> pluginPackage
        source = dir </> "Latti" </> "Plugin" </> "MakeDeps.hs"
        objectDir = dir </> "build"
        library = objectDir </> mkSharedLibName platform (compilerId comp) (mkUnitId pluginPackage)
        interface = objectDir </> "Latti" </> "Plugin" </> "MakeDeps.dyn_hi"
        object = objectDir </> "Latti" </> "Plugin" </> "MakeDeps.dyn_o"
        db = dir </> "package.db"
        conf = db </> pluginPackage <.> "conf"
        cache = db </> "package.cache"
        what = "the dependency plugin"
        run program args responseArgs =
            Run
                { runDirectory = dir
                , runProgram = Tool (programId program) (programPath program)
                , runArguments = args
                , runResponseFile = responseArgs
                , runEnvironment = []
                , runAbsolute = False
                }
        -- Built as the Makefile of ghc-make-deps builds it: in the way
        -- the compiler loads plugins, with the dynamic suffixes it looks
        -- for, against the boot packages by id and nothing else.
        compile =
            run ghc [] . Just $
                map textArg ["--make", "-shared", "-dynamic", "-fPIC", "-dynload", "deploy", "-hisuf", "dyn_hi", "-osuf", "dyn_o"]
                    ++ map textArg ["-hide-all-packages", "-no-user-package-db", "-package-env", "-"]
                    ++ concat [[textArg "-package-id", textArg (prettyShow uid)] | uid <- deps]
                    ++ [textArg "-this-unit-id", textArg pluginPackage, textArg "-outputdir", pathArg objectDir, textArg "-o", outputArg library, inputArg source]
        recache = run ghcPkg [textArg "recache", textArg "--package-db=" <> pathArg db] Nothing
        record =
            unlines
                [ "name: " ++ pluginPackage
                , "version: 0"
                , "id: " ++ pluginPackage
                , "key: " ++ pluginPackage
                , "exposed: True"
                , "exposed-modules: " ++ pluginModule
                , "import-dirs: ${pkgroot}/build"
                , "library-dirs: ${pkgroot}/build"
                , "dynamic-library-dirs: ${pkgroot}/build"
                , "hs-libraries: HS" ++ pluginPackage
                , "depends: " ++ unwords (map prettyShow deps)
                ]
    return
        ( db
        , [cache, library]
        ,
            [ edge "write" ("write " ++ what) [source] [] [Write source pluginSource]
            , (edge "ghc" ("ghc dyn: " ++ what) [library, interface] [source] [Exec compile])
                { edgeImplicitOutputs = [object]
                }
            , edge "write" ("write " ++ takeFileName conf ++ ": " ++ what) [conf] [] [Write conf (toUTF8LBS record)]
            , (edge "ghc-pkg" ("register " ++ what) [cache] [conf] [Exec recache])
                { edgeImplicitInputs = [library, interface]
                }
            ]
        )

--------------------------------------------------------------------------------
-- In-library units

-- | The edges of a unit built in the library: the configure script of a
-- Configure unit, each component's actions, the registration, the test
-- runs.
inLibraryGraph ::
    Logger ->
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    Providers ->
    Context ->
    UnitBuild ->
    IO (([Edge FilePath], [FilePath], [FilePath]), Provided)
inLibraryGraph
    logger
    env
    BuildTimeSettings{buildSettingToolVerbosity, buildSettingKeepTempFiles}
    plan
    provs
    ctx@Context{ctxRoot, ctxUnit = unit, ctxUnitDir, ctxSourceDir, ctxWorkDir, ctxLocal, ctxPlugin}
    UnitBuild{unitDistDir, unitConfigure, unitBuildStep, unitRegister, unitTest} = do
        -- The programs: the build tools the plan builds at their paths,
        -- built or not.
        progdb <- unitProgramDb logger env unit (unitExeDependencies plan unit)
        index <- either (die' . render) return (dependencyIndex provs plan unit)
        lbi0 <-
            runLogProgress logger $
                localBuildInfo logger buildSettingToolVerbosity env plan index unit ctxWorkDir unitDistDir progdb buildSettingKeepTempFiles

        -- A Configure unit's script runs now, as the build would run it,
        -- so that what its .buildinfo adds is in the actions; the export
        -- runs it again before the compiles. Its edge is made after the
        -- components', which say what else it wrote.
        (lbi, configureEdge) <- case unitConfigure of
            ConfigureScript -> do
                lbi <- InLibrary.configureAction logger (detached stderr) False lbi0
                ConfigureInvocation{..} <-
                    configureScriptInvocation logger (configFlags lbi0) (flagAssignment lbi0) (withPrograms lbi0) (hostPlatform lbi0)
                buildinfo <- findHookedPackageDesc (Just ctxWorkDir) (buildDir lbi0)
                let stamp = ctxUnitDir </> "configure.stamp"
                    e =
                        (edge "configure" ("configure " ++ prettyShow (packageId unit)) [stamp] [configureScript] [])
                            { edgeImplicitOutputs = map (interpretSymbolicPath (Just ctxWorkDir)) (maybeToList buildinfo)
                            , edgeReadsSourceTree = True
                            , edgeCommands =
                                [ Exec
                                    Run
                                        { runDirectory = configureDirectory
                                        , runProgram = Tool "sh" (programPath configureShell)
                                        , runArguments = map textArg (configureScriptArgument configureScript : configureArguments)
                                        , runResponseFile = Nothing
                                        , runEnvironment = configureEnvironment
                                        , runAbsolute = True
                                        }
                                , Touch stamp
                                ]
                            }
                return (lbi, Just e)
            _ -> return (lbi0, Nothing)

        -- The export's @Paths_<pkg>@ names its directories relative to
        -- the project root, where the export runs: a committed export
        -- holds no absolute path (DESIGN.md §13). The build's bakes them
        -- absolute (latti/README.md); @<pkg>_datadir@ overrides both.
        let exportTemplates = fmap (toPathTemplate . relativeToRoot ctxRoot . fromPathTemplate)
            lbiExport = withInstallDirTemplates exportTemplates lbi
            pathsDirs = fmap (relativeToRoot ctxRoot) (unitInstallDirs unit)
            toolVersions = Map.fromList [(programId prog, v) | prog <- configuredPrograms progdb, Just v <- [programVersion prog]]

        -- What the components' GHC options are made from: the unit, its
        -- programs, its components, and its dependencies' providers.
        -- Its install directories are the export's too, which a package
        -- built whole names its own libraries' runtime paths by.
        let options0 = unitOptions env buildSettingToolVerbosity progdb unit index (allTargetsInBuildOrder' (localPkgDescr lbi) lbi)
            options = options0{optInstallDirs = exportTemplates (optInstallDirs options0)}

        -- The components, in build order.
        components <- case unitBuildStep of
            Nothing -> return []
            Just BuildStep{buildFlags} -> do
                targets <- InLibrary.componentTargets logger buildFlags lbi
                let distPref = fromFlag (Cabal.buildDistPref buildFlags)
                    numJobs = Cabal.toFlag $ case Cabal.buildNumJobs buildFlags of
                        Flag n -> NumJobs n
                        NoFlag -> Serial
                    discovery
                        | ctxLocal =
                            Just
                                Discovery
                                    { discoveryPlugin = fmap (\Plugin{pluginDB, pluginReads} -> (pluginDB, pluginReads)) ctxPlugin
                                    , discoveryRoot = relativePath ctxSourceDir ctxRoot
                                    }
                        | otherwise = Nothing
                for (zip (True : repeat False) targets) $ \(first, target) -> do
                    generated <-
                        either die' return $
                            generatedFiles env plan unit toolVersions pathsDirs (componentName (targetComponent target))
                    sources <- inventory logger (not ctxLocal) (generatedModules generated) lbi target
                    actions <-
                        either dieWithException return $
                            componentActions numJobs distPref first discovery generated target options lbiExport sources
                    return (target, sources, actions)

        -- The analysis: the configure script's known outputs, the
        -- components' nodes, and the configure action after them, once
        -- the components have said what they read under the unit's
        -- directory that no other action writes, which the script wrote
        -- (network's generated header, copied as an install-include), so
        -- that a tree where it has not run has a rule for them; then the
        -- registration, the records @${pkgroot}@-relative into the
        -- unit's db, and the test runs. What the unit provides is the
        -- artifacts those actions wrote.
        (provides, sectioned) <- runUnitAnalysis ctx (isJust configureEdge) $ do
            known <- declarePaths (map (rootAt ctx) (concat [edgeOutputs e ++ edgeImplicitOutputs e | Just e <- [configureEdge]]))
            let (stamps, buildinfo) = splitAt (length (concatMap edgeOutputs configureEdge)) known
            dependencies <- dependencyArtifacts ctx
            unpacked <- unpackedArtifact ctx
            -- A component comes after the configure script.
            for_ components $ \(target, sources, actions) ->
                componentNodes ctx dependencies (unpacked ++ map G.output stamps) lbi target sources actions
            for_ configureEdge $ \e -> do
                wrote <- gets (reverse . fromMaybe [] . declaredConfigure)
                inputs <- mapM (artifactAt ctx . rootAt ctx) (edgeInputs e)
                lift $
                    G.action
                        G.noInputs{G.explicitInputs = inputs, G.implicitInputs = dependenciesWhole dependencies, G.orderOnlyInputs = unpacked}
                        (G.Outputs stamps (buildinfo ++ wrote))
                        (Configuring, e)
            -- The record needs nothing the build writes; the stamp
            -- stands for everything it does.
            built <- gets (reverse . declaredBuilt)
            headers <- gets (reverse . declaredHeaders)
            libraries <- gets (reverse . declaredLibraries)
            db <- for unitRegister $ \RegisterStep{registerDB} -> do
                record <- registration ctx registerDB (unitRecords ctxWorkDir lbi)
                stamp <- unitStamp ctx built
                return (unitRegistered ctx registerDB record headers libraries stamp)
            for_ (maybe [] testRuns unitTest) (actionOf (unitScope ctx) Testing . testRunEdge ctx)
            linked <- gets (reverse . declaredLinked)
            copied <- gets (reverse . declaredData)
            return $! unitProvides ctxUnitDir db linked copied False
        let section s = [e | (s', e) <- sectioned, s' == s]
            buildEdges = section Building
            registerEdges = section Registering
            testEdges = section Testing
        return
            (
                ( section Configuring ++ buildEdges ++ registerEdges ++ testEdges
                , unitOutputs registerEdges (concatMap edgeOutputs buildEdges)
                , concatMap edgeOutputs testEdges
                )
            , provides
            )

-- | What building a unit means: its registration, when it registers,
-- else what its components produced.
unitOutputs :: [Edge FilePath] -> [FilePath] -> [FilePath]
unitOutputs registerEdges buildOutputs
    | null registerEdges = buildOutputs
    | otherwise = concatMap edgeOutputs registerEdges

-- | The 'LocalBuildInfo' with its install directory templates mapped.
withInstallDirTemplates :: (InstallDirTemplates -> InstallDirTemplates) -> LocalBuildInfo -> LocalBuildInfo
withInstallDirTemplates f lbi =
    lbi
        { localBuildDescr =
            (localBuildDescr lbi)
                { LBC.packageBuildDescr =
                    (LBC.packageBuildDescr (localBuildDescr lbi))
                        { LBC.installDirTemplates = f (LBC.installDirTemplates (LBC.packageBuildDescr (localBuildDescr lbi)))
                        }
                }
        }

-- | Where a path of a unit's analysis is.
unitLayout :: Context -> G.Layout Root
unitLayout = rootPath . ctxRoots

-- | A path the inherited code names, rooted where it enters.
rootAt :: Context -> FilePath -> Rooted Root
rootAt = rootIn . ctxRoots

-- | A path of a component's steps, rooted where it enters: Cabal's code
-- names it relative to the package's sources, or absolute, and most of
-- the absolute ones are under the unit's directory. Those two are rooted
-- from the unit's own roots, a relative path under the deepest root
-- below the sources (a package at the project root has the build
-- directory below them); any other path by every root of the plan
-- ('rootIn'), as is a path that climbs.
rootStepPath :: Context -> FilePath -> Rooted Root
rootStepPath ctx@Context{ctxSourceDir, ctxSourceRoots, ctxUnitPrefix, ctxUnit} path
    | isAbsolute path = case stripPrefix ctxUnitPrefix path of
        Just rest | Right rel <- relPath rest -> Rooted (UnitDir (installedUnitId ctxUnit)) rel
        _ -> rootAt ctx path
    | Right rel <- relPath path
    , Just roots <- ctxSourceRoots
    , Just rooted <- rootBelow roots rel =
        rooted
    | otherwise = rootAt ctx (ctxSourceDir </> path)

-- | Where a path of a component's steps is, absolute: what resolving it
-- rooted ('rootStepPath') gives. Nearly every such path is already
-- spelled as a resolved path is, under the unit's directory or relative
-- to its sources, and those are told by one pass over the path, without
-- rooting it: a command's arguments are most of the paths of a plan, and
-- nothing asks for their roots.
stepFilePath :: Context -> FilePath -> FilePath
stepFilePath ctx@Context{ctxUnitPrefix, ctxSourcePrefix} path
    | Just rest <- stripPrefix ctxUnitPrefix path, isPlain rest = path
    | Just prefix <- ctxSourcePrefix, isPlain path = prefix ++ path
    | otherwise = pathText (resolve (unitLayout ctx) (rootStepPath ctx path))

-- | A unit's analysis: the constructor, with what the unit declared so
-- far by path, since the inherited steps name what they read by path.
-- An action carries its edge, and where the edge goes among its unit's.
type UnitAnalysis = StateT Declared (G.Analysis Root (Section, Edge FilePath))

-- | Where an action's edge goes among its unit's, which is not where the
-- action is made: a Configure unit's script comes first, and its action
-- is made after the components', which say what else it wrote.
data Section = Configuring | Building | Registering | Testing
    deriving (Eq)

data Declared = Declared
    { declaredOutputs :: Map (Rooted Root) (G.Output Root)
    -- ^ Every output the unit declared, by its path.
    , declaredConfigure :: Maybe [G.Output Root]
    -- ^ For a Configure unit, the files the components read under the
    -- unit's directory that no other action writes, the latest first:
    -- the configure script wrote them (network's generated header,
    -- copied as an install-include), and its action binds them.
    , declaredBuilt :: [G.Artifact Root]
    -- ^ What the components' actions write and name, the latest first:
    -- what the registration waits for, and what building a unit that
    -- registers nothing means.
    , declaredLinked :: [G.Artifact Root]
    -- ^ What the components link, the latest first.
    , declaredData :: [G.Artifact Root]
    -- ^ The data files the components copy into the unit's directory,
    -- the latest first.
    , declaredHeaders :: [G.Artifact Root]
    -- ^ The headers they install there, the latest first.
    , declaredLibraries :: [G.Artifact Root]
    -- ^ The libraries they archive and link, the latest first.
    }

-- | What an analysis names a path against.
data Scope = Scope
    { scopeRoots :: Roots
    , scopeProvided :: Set.Set (Rooted Root)
    -- ^ The files other analyses provide.
    , scopeUnitDir :: Maybe FilePath
    -- ^ The unit's directory, where a Configure unit's script writes.
    }

unitScope :: Context -> Scope
unitScope Context{ctxRoots, ctxProvided, ctxUnitDir} =
    Scope{scopeRoots = ctxRoots, scopeProvided = ctxProvided, scopeUnitDir = Just ctxUnitDir}

-- | Run a unit's analysis: what it returns, and its edges with their
-- sections, in the order its actions were made, or every error the
-- constructor found, which is latti's bug.
runUnitAnalysis :: Context -> Bool -> UnitAnalysis a -> IO (a, [(Section, Edge FilePath)])
runUnitAnalysis Context{ctxUnit, ctxRoots, ctxElsewhere} =
    runAnalysisOf (prettyShow (packageId ctxUnit)) ctxRoots (`Set.member` ctxElsewhere)

-- | Run an analysis over the roots, given which of them hold the outputs
-- of other analyses, and whether it is a Configure unit's.
runAnalysisOf :: String -> Roots -> (Root -> Bool) -> Bool -> UnitAnalysis a -> IO (a, [(Section, Edge FilePath)])
runAnalysisOf what roots elsewhere configure analysis =
    case G.runAnalysis layout elsewhere (pathText . resolve layout) (evalStateT analysis initial) of
        Left errors -> die' (unlines (("the action graph of " ++ what ++ " is wrong:") : map (("  " ++) . G.renderAnalysisError layout) errors))
        Right (a, nodes) -> return (a, map edgeOf nodes)
  where
    initial =
        Declared
            { declaredOutputs = Map.empty
            , declaredConfigure = if configure then Just [] else Nothing
            , declaredBuilt = []
            , declaredLinked = []
            , declaredData = []
            , declaredHeaders = []
            , declaredLibraries = []
            }
    layout = rootPath roots
    -- A path is spelled once for each artifact, and an edge that names
    -- the artifact holds that spelling.
    edgeOf G.Node{nodePayload = (section, e), ..} =
        ( section
        , e
            { edgeOutputs = nodeOutputs
            , edgeImplicitOutputs = nodeImplicitOutputs
            , edgeInputs = nodeInputs
            , edgeImplicitInputs = nodeImplicitInputs
            , edgeOrderOnly = nodeOrderOnly
            , edgeDyndep = nodeDyndep
            }
        )

-- | Declare an output at each path.
declarePaths :: [Rooted Root] -> UnitAnalysis [G.Output Root]
declarePaths paths = for paths $ \path -> do
    o <- lift (G.declare path)
    modify' (\d -> d{declaredOutputs = Map.insert path o (declaredOutputs d)})
    return o

-- | The artifact at a path a step names: the output declared there, what
-- another analysis provides there, a file the configure script wrote, or
-- a source.
artifactIn :: Scope -> Rooted Root -> UnitAnalysis (G.Artifact Root)
artifactIn Scope{scopeRoots, scopeProvided, scopeUnitDir} path = do
    d <- get
    case Map.lookup path (declaredOutputs d) of
        Just o -> return (G.output o)
        Nothing
            | Set.member path scopeProvided -> lift (G.provided path)
            | Just wrote <- declaredConfigure d
            , Just dir <- scopeUnitDir
            , pathText (resolve (rootPath scopeRoots) path) `isUnder` dir -> do
                o <- lift (G.declare path)
                put d{declaredOutputs = Map.insert path o (declaredOutputs d), declaredConfigure = Just (o : wrote)}
                return (G.output o)
            | otherwise -> lift (G.source path)

artifactAt :: Context -> Rooted Root -> UnitAnalysis (G.Artifact Root)
artifactAt = artifactIn . unitScope

-- | What the edges of a unit read of the units it depends on, each an
-- artifact made once.
data Dependencies = Dependencies
    { dependencyRecords :: [G.Artifact Root]
    -- ^ The records of the units of its closure.
    , dependencyHeaders :: [G.Artifact Root]
    -- ^ The headers they install.
    , dependencyLibraries :: [G.Artifact Root]
    -- ^ What a link reads of them ('registeredLibraries').
    , dependencyStamps :: [G.Artifact Root]
    -- ^ Their stamps.
    , dependencyTools :: [G.Artifact Root]
    -- ^ The executables it runs, with their data files.
    }

-- | All of it: what an edge reads that cannot say what it reads of the
-- unit's dependencies, a configure script or a Setup phase.
dependenciesWhole :: Dependencies -> [G.Artifact Root]
dependenciesWhole Dependencies{dependencyRecords, dependencyStamps, dependencyTools} =
    concat (zipWith (\record stamp -> [record, stamp]) dependencyRecords dependencyStamps) ++ dependencyTools

dependencyArtifacts :: Context -> UnitAnalysis Dependencies
dependencyArtifacts ctx@Context{ctxClosure, ctxTools} = do
    records <- mapM (lift . G.provided . registeredRecord) ctxClosure
    headers <- mapM (lift . G.provided) (concatMap registeredHeaders ctxClosure)
    libraries <- mapM (lift . G.provided) (concatMap registeredLibraries ctxClosure)
    stamps <- mapM (lift . G.provided . registeredStamp) ctxClosure
    tools <- for ctxTools $ \dependency -> case dependency of
        Provides path -> lift (G.provided path)
        Installs path -> lift (G.undeclared path)
        Outside path -> artifactAt ctx path
    return Dependencies{dependencyRecords = records, dependencyHeaders = headers, dependencyLibraries = libraries, dependencyStamps = stamps, dependencyTools = tools}

-- | The file that says the unit's sources are unpacked, when they come
-- from a repository: what its edges come after.
unpackedArtifact :: Context -> UnitAnalysis [G.Artifact Root]
unpackedArtifact ctx@Context{ctxUnpacked} = mapM (artifactAt ctx . rootAt ctx) (maybeToList ctxUnpacked)

-- | What an action reads: a path as the code that makes the action names
-- it, or an artifact in hand, another unit's among them.
data Input = At FilePath | Is (G.Artifact Root)

-- | An action written as an edge, with its paths as the code that makes
-- it names them. The edge's outputs are declared here and the action
-- binds them; its inputs are those given, a path an artifact by
-- 'artifactIn'. Gives the artifacts of its outputs, named and not.
actionIn :: Scope -> Section -> Edge FilePath -> [Input] -> [Input] -> [Input] -> UnitAnalysis ([G.Artifact Root], [G.Artifact Root])
actionIn scope@Scope{scopeRoots} section e explicit implicit orderOnly = do
    outputs <- declarePaths (map root (edgeOutputs e))
    implicitOutputs <- declarePaths (map root (edgeImplicitOutputs e))
    inputs <- mapM input explicit
    implicitInputs <- mapM input implicit
    orderOnlyInputs <- mapM input orderOnly
    lift $
        G.checkedAction
            (map root (argInputs args))
            (map root (argOutputs args))
            G.noInputs{G.explicitInputs = inputs, G.implicitInputs = implicitInputs, G.orderOnlyInputs = orderOnlyInputs}
            (G.Outputs outputs implicitOutputs)
            (section, e)
    return (map G.output outputs, map G.output implicitOutputs)
  where
    root = rootIn scopeRoots
    input i = case i of
        At path -> artifactIn scope (root path)
        Is artifact -> return artifact
    args = concat [runArguments ++ fromMaybe [] runResponseFile | Exec Run{runArguments, runResponseFile} <- edgeCommands e]

-- | An action written as an edge whose inputs are all paths.
actionOf :: Scope -> Section -> Edge FilePath -> UnitAnalysis ([G.Artifact Root], [G.Artifact Root])
actionOf scope section e = actionIn scope section e (map At (edgeInputs e)) (map At (edgeImplicitInputs e)) (map At (edgeOrderOnly e))

-- | The nodes of one component's actions. Each action is a node, and the
-- edges between them are artifacts: a compile reads the sources the
-- inventory found, the preprocessed modules, the generated modules and
-- the dependencies' dbs; an extra source's compile comes after the
-- modules', whose stub headers it may include; a link reads every
-- object. Every step's outputs are declared before any action is made,
-- so that an action may read an output whose action comes later; a path
-- a step names is an artifact by 'artifactAt'.
--
-- A workspace unit's compiles also say what they read (DESIGN.md §11),
-- through what its steps hold ("Latti.Analysis.Component"):
-- the discovery node gives them the modules' sources and CPP includes
-- through a dyndep file; each compile dumps its interfaces, whose usages
-- name what Template Haskell read; a C or C++ source's compile writes
-- the C compiler's dependency file.
--
-- What the actions read of the unit's dependencies, and what they come
-- after, are given (DESIGN.md §8, "What a dependent reads of a unit").
-- The closure node reads the records of the closure's units and the
-- headers they install, and a GHC action whose command passes the
-- closure's file reads the node's two outputs in their place. The
-- module graph reads no more of them, so it is written before any of
-- them is built, unless its command names a compiler plugin, which GHC
-- loads before it reads a module. A link reads the units' libraries,
-- and the other actions that run a program their stamps. All of them
-- read the unit's tools.
componentNodes :: Context -> Dependencies -> [G.Artifact Root] -> LocalBuildInfo -> TargetInfo -> ComponentSources -> [Action FilePath] -> UnitAnalysis ()
componentNodes ctx@Context{ctxRoot, ctxUnit, ctxUnitDir, ctxPlatform, ctxSourceDir} Dependencies{dependencyRecords, dependencyHeaders, dependencyLibraries, dependencyStamps, dependencyTools} orderOnly lbi target ComponentSources{sourcesFound} actions = do
    -- Every output, declared.
    declared <- for steps $ \step -> (,) step <$> declarePaths (map cabalPath (actionOutputs step))
    let outputsOf p = [G.output o | (step, os) <- declared, p step, o <- os]
        autogenOutputs = outputsOf (\s -> case s of Autogen{} -> True; _ -> False)
        preprocessOutputs = outputsOf (\s -> case s of Preprocess{} -> True; CopyFile{copyFileTo} | isBootCopy copyFileTo -> True; _ -> False)
        compileOutputs = outputsOf (\s -> case s of Compile{} -> True; _ -> False)
        extraOutputs = outputsOf (\s -> case s of CompileExtra{} -> True; _ -> False)
    found <- mapM (art . getSymbolicPath) sourcesFound
    let compileInputs = ordNub (found ++ preprocessOutputs ++ autogenOutputs)
        ins = G.noInputs
        dyndepOf = case [o | (Depend{}, o : _) <- declared] of
            o : _ -> Just (G.output o)
            [] -> Nothing
        -- What a GHC action reads to know the units of the closure.
        closureOutputs = outputsOf (\s -> case s of Closure{} -> True; _ -> False)
        closureFiles = [cabalPath closureFile | Closure{closureFile} <- steps]
        closureInputs = dependencyRecords ++ dependencyHeaders
        closureOf command
            | any (`elem` closureFiles) (map cabalPath (argInputs command)) = closureOutputs
            | otherwise = closureInputs
        whole = dependencyStamps ++ dependencyTools
        -- A plugin named on the command line is code of a unit of the
        -- closure, or of none: the units are read whole.
        pluginCode command
            | namesCompilerPlugin command = dependencyStamps
            | otherwise = []

    for_ declared $ \(step, os) -> case step of
        -- Not among what the unit's build writes for its dependents.
        Closure{closureFile, closureStamp, closureArguments} ->
            lift $
                G.action
                    ins{G.explicitInputs = closureInputs}
                    (G.Outputs os [])
                    ( Building
                    , edge "closure" ("closure: " ++ what) [] [] [ResponseFile (r closureFile) ctxSourceDir (map (fmap r) closureArguments), Stamp (r closureStamp)]
                    )
        Depend{dependCommand, dependReads, dependMakefile, dependJson, dependDyndep, dependDepfile, dependTargets} -> do
            plugin <- mapM art dependReads
            let dyndep =
                    MakefileDyndep
                        { dyndepMakefile = r dependMakefile
                        , dyndepDirectory = ctxSourceDir
                        , dyndepTargets = map r dependTargets
                        , dyndepTo = r dependDyndep
                        , dyndepDepfile = r dependDepfile
                        }
            node
                (edge "depend" (maybe "ghc -M: " (const "module graph: ") dependJson ++ what) [] [] ([RemoveFile (r dependMakefile)] ++ [RemoveFile (r json) | Just json <- [dependJson]] ++ [Exec (ghcRun ctx progdb (map (fmap r) dependCommand)), dyndep]))
                    { edgeDiscovered = [Depfile (r dependDepfile) ctxRoot]
                    }
                ins{G.explicitInputs = compileInputs, G.implicitInputs = closureOf dependCommand ++ pluginCode dependCommand ++ dependencyTools ++ plugin, G.orderOnlyInputs = orderOnly}
                (G.Outputs (take 1 os) (drop 1 os))
        Autogen{autogenFiles} ->
            sequence_
                [ node (edge "write" ("write " ++ autogenFileName file ++ ": " ++ what) [] [] [Write (r path) contents]) ins (G.Outputs [o] [])
                | ((file, path, contents), o) <- zip autogenFiles os
                ]
        Preprocess{ppPreprocessor, ppSource, ppOptionalOutputs, ppInvocation} -> do
            source <- art ppSource
            let optional = map r ppOptionalOutputs
            node
                (edge "preprocess" (preprocessorName ppPreprocessor ++ " " ++ shortName ppSource ++ ": " ++ what) [] [] (map RemoveFile optional ++ [Exec (invocationRun ctx ppInvocation)] ++ map Touch optional))
                    { edgeReadsSourceTree = True
                    }
                ins{G.explicitInputs = [source], G.implicitInputs = autogenOutputs ++ whole, G.orderOnlyInputs = orderOnly}
                (G.Outputs os [])
        CopyFile{copyFileFrom, copyFileTo} -> do
            from <- art copyFileFrom
            node
                (edge "copy" ("copy " ++ shortName copyFileFrom ++ ": " ++ what) [] [] [Copy (r copyFileFrom) (r copyFileTo)])
                ins{G.explicitInputs = [from], G.orderOnlyInputs = orderOnly}
                (G.Outputs os [])
            -- A data file, where the unit's executables look for it,
            -- or a header, where a dependent's CPP does.
            when (r copyFileTo `isUnder` (ctxUnitDir </> "data")) $
                modify' (\d -> d{declaredData = reverse (map G.output os) ++ declaredData d})
            when (r copyFileTo `isUnder` (ctxUnitDir </> "include")) $
                modify' (\d -> d{declaredHeaders = reverse (map G.output os) ++ declaredHeaders d})
        Compile{compileWays, compileCommand, compileDumps} ->
            node
                ( edge "ghc" ("ghc " ++ unwords (map wayName compileWays) ++ ": " ++ what) [] [] [Exec (ghcRun ctx progdb (map (fmap r) compileCommand))]
                )
                    { edgeDiscovered = [InterfaceDumps{dumpsMakefile = r dumpMakefile, dumpsDirectory = r dumpDirectory, dumpsRunDirectory = ctxSourceDir} | Just Dumps{dumpMakefile, dumpDirectory} <- [compileDumps]]
                    }
                ins{G.explicitInputs = compileInputs, G.implicitInputs = closureOf compileCommand ++ whole ++ maybeToList dyndepOf, G.orderOnlyInputs = orderOnly, G.dyndepInput = dyndepOf}
                (G.Outputs os [])
        CopyDirectory{copyFrom, copyTo} ->
            node
                (edge "copy" ("copy " ++ shortName copyFrom ++ ": " ++ what) [] [] [CopyTree (r copyFrom) (r copyTo)])
                ins{G.implicitInputs = compileOutputs}
                (G.Outputs os [])
        CompileExtra{extraSource, extraWay, extraCommand, extraDepfile, extraReadsTree} -> do
            source <- art extraSource
            node
                (edge "ghc" ("ghc " ++ wayName extraWay ++ " " ++ shortName extraSource ++ ": " ++ what) [] [] [Exec (ghcRun ctx progdb (map (fmap r) extraCommand))])
                    { edgeDiscovered = [Depfile (r depfile) ctxSourceDir | Just depfile <- [extraDepfile]]
                    , edgeReadsSourceTree = extraReadsTree
                    }
                ins
                    { G.explicitInputs = [source]
                    , G.implicitInputs = autogenOutputs ++ compileOutputs ++ closureOf extraCommand ++ whole
                    , G.orderOnlyInputs = orderOnly
                    }
                (G.Outputs os [])
        Archive{archiveTarget, archiveObjects, archiveStrip} -> do
            objects <- mapM art archiveObjects
            node
                (stripped archiveStrip True (r archiveTarget) (edge "ar" ("ar " ++ takeFileName (r archiveTarget) ++ ": " ++ what) [] [] (RemoveFile (r archiveTarget) : arCommands ctx progdb (r archiveTarget) (map r archiveObjects))))
                ins{G.explicitInputs = objects}
                (G.Outputs os [])
            library os
        CombineObjects{combineTarget, combineObjects} -> do
            objects <- mapM art combineObjects
            node
                (edge "ld" ("ld -r " ++ takeFileName (r combineTarget) ++ ": " ++ what) [] [] [Exec (ldRun ctx progdb (r combineTarget) (map r combineObjects))])
                ins{G.explicitInputs = objects}
                (G.Outputs os [])
            library os
        Link{linkWay, linkCommand, linkInputs, linkOutput, linkReadsTree, linkStrip} -> do
            inputs <- mapM art linkInputs
            node
                ( stripped linkStrip False (r linkOutput) $
                    (edge "ghc" ("link " ++ wayName linkWay ++ " " ++ takeFileName (r linkOutput) ++ ": " ++ what) [] [] [Exec (ghcRun ctx progdb (map (fmap r) linkCommand))])
                        { edgeReadsSourceTree = linkReadsTree
                        }
                )
                ins
                    { G.explicitInputs = inputs
                    , G.implicitInputs = ordNub (compileOutputs ++ extraOutputs ++ compileInputs) ++ closureOf linkCommand ++ dependencyLibraries ++ dependencyTools
                    , G.orderOnlyInputs = orderOnly
                    }
                (G.Outputs os [])
            modify' (\d -> d{declaredLinked = reverse (map G.output os) ++ declaredLinked d})
            -- A foreign library's is renamed, and is no file afterwards.
            unless (r linkOutput `elem` [r renameFrom | Rename{renameFrom} <- steps]) (library os)
        Rename{renameFrom, renameTo} -> do
            from <- art renameFrom
            node
                (edge "move" ("rename " ++ shortName renameFrom ++ ": " ++ what) [] [] [Move (r renameFrom) (r renameTo)])
                ins{G.explicitInputs = [from]}
                (G.Outputs os [])
            library os
  where
    progdb = withPrograms lbi
    cname = showComponentName (componentLocalName (targetCLBI target))
    what = prettyShow (packageId ctxUnit) ++ " " ++ cname
    -- The steps, their paths as Cabal's code names them: relative to
    -- the package directory, or absolute. A path is rooted where the
    -- constructor is given it, as an output or an artifact
    -- ('cabalPath'), and made absolute where a command or a file system
    -- step holds it ('r').
    steps = map actionStep actions
    cabalPath = rootStepPath ctx
    r = stepFilePath ctx
    isBootCopy p = ".hs-boot" `isSuffixOfPath` r p
    isSuffixOfPath suffix p = reverse suffix `isPrefixOf` reverse p

    -- An action, whose commands' input and output files must be among
    -- its inputs and outputs.
    node :: Edge FilePath -> G.Inputs Root -> G.Outputs Root -> UnitAnalysis ()
    node e i o@(G.Outputs named _) = do
        modify' (\d -> d{declaredBuilt = reverse (map G.output named) ++ declaredBuilt d})
        lift (G.checkedAction (map cabalPath (argInputs args)) (map cabalPath (argOutputs args)) i o (Building, e))
      where
        args = concat [runArguments ++ fromMaybe [] runResponseFile | Exec Run{runArguments, runResponseFile} <- edgeCommands e]

    art = artifactAt ctx . cabalPath

    -- What a dependent's link reads of the unit.
    library :: [G.Output Root] -> UnitAnalysis ()
    library os = modify' (\d -> d{declaredLibraries = reverse (map G.output os) ++ declaredLibraries d})

    -- @strip@ over the step's output, in place, as the edge's last
    -- command, when the step asks for it and the platform strips such a
    -- file (a library when @lib@).
    stripped wanted lib out e
        | wanted
        , Just args <- stripArguments ctxPlatform progdb lib =
            e{edgeCommands = edgeCommands e ++ [Exec (stripRun ctx progdb args out)]}
        | otherwise = e

    -- A path in a description: a source's below the package's sources,
    -- or its file name, since a description is in the export and the
    -- export holds no absolute path.
    shortName :: FilePath -> String
    shortName p = case cabalPath p of
        Rooted Sources{} rel -> pathText (renderRelPath rel)
        _ -> takeFileName (r p)
    wayName w = case w of
        StaticWay -> "static"
        DynWay -> "dynamic"
        ProfWay -> "profiled"
        ProfDynWay -> "profiled-dynamic"
    preprocessorName pp = case pp of
        Hsc2hs -> "hsc2hs"
        C2hs -> "c2hs"
        Alex -> "alex"
        Happy -> "happy"
        Cpphs -> "cpp"

-- | A GHC invocation, through a response file when the compiler reads
-- one, with the RTS options outside it as Cabal passes them. The
-- command's paths are absolute and normalised, as every path of the
-- graph is here; the caller makes them so.
--
-- The unit's own arguments for GHC come last, after the command's
-- options, as Cabal's 'programInvocation' puts them: a dependency's @-w@
-- (DESIGN.md §12) among them. The planner's @-hide-all-packages@ is left
-- out: it is there for a Setup that runs GHC itself, and the command's
-- options already say it.
ghcRun :: Context -> ProgramDb -> [Arg FilePath] -> Run FilePath
ghcRun ctx@Context{ctxSourceDir, ctxCompiler} progdb command =
    Run
        { runDirectory = ctxSourceDir
        , runProgram = tool ctx ghc
        , runArguments = if responseFiles then rtsArgs ++ files else args
        , runResponseFile = if responseFiles then Just otherArgs else Nothing
        , runEnvironment = []
        , runAbsolute = False
        }
  where
    ghc = programOf ghcProgram progdb
    unitArgs = map textArg (filter (/= "-hide-all-packages") (programOverrideArgs ghc))
    args = command ++ unitArgs
    (rtsArgs, rest) = splitRTSArgsBy argText args
    -- A response file the command names, the closure's, stays on the
    -- command line, before the file of the other arguments: it holds
    -- the package db stack, which the arguments after it add to.
    (files, otherArgs) = partition namesResponseFile rest
    namesResponseFile a = case pieces a of
        [Cmd.Text "@", Cmd.Input _] -> True
        _ -> False
    responseFiles = ghcReadsResponseFiles ctxCompiler

-- | A preprocessor's invocation as a run in the source directory. The
-- data directories of the plan's units are in its environment: a
-- preprocessor the plan builds finds its data files through them,
-- since the export's @Paths_<pkg>@ names directories relative to the
-- root (DESIGN.md §13).
invocationRun :: Context -> Invocation -> Run FilePath
invocationRun ctx@Context{ctxSourceDir, ctxDataDirs} Invocation{invocationProgram, invocationArgs, invocationResponseFile} =
    Run
        { runDirectory = ctxSourceDir
        , runProgram = tool ctx invocationProgram
        , runArguments = map textArg invocationArgs
        , runResponseFile = fmap (map textArg . snd) invocationResponseFile
        , runEnvironment = ctxDataDirs
        , runAbsolute = False
        }

-- | The archive of a library's objects, as Cabal's
-- @Distribution.Simple.Program.Ar@ spells it in one call: through a response file when @ar@ reads one.
-- The archive is written afresh: the edge removes the old one first.
arCommands :: Context -> ProgramDb -> FilePath -> [FilePath] -> [Command FilePath]
arCommands ctx@Context{ctxSourceDir, ctxPlatform = Platform _ os, ctxCompiler} progdb target objects =
    [ Exec
        Run
            { runDirectory = ctxSourceDir
            , runProgram = tool ctx (programOf arProgram progdb)
            , runArguments = map textArg simpleArgs ++ [textArg "-c", outputArg target] ++ (if responseFiles then [] else map inputArg objects)
            , runResponseFile = if responseFiles then Just (map inputArg objects) else Nothing
            , runEnvironment = []
            , runAbsolute = False
            }
    ]
  where
    simpleArgs = case os of
        OSX -> ["-r", "-s"]
        _
            | arDashLSupported ctxCompiler -> ["-qL"]
            | otherwise -> ["-r"]
    responseFiles = arResponseFilesSupported ctxCompiler

-- | @ld -r@ over the objects, as 'Distribution.Simple.Program.Ld'.
ldRun :: Context -> ProgramDb -> FilePath -> [FilePath] -> Run FilePath
ldRun ctx@Context{ctxSourceDir, ctxCompiler} progdb target objects =
    Run
        { runDirectory = ctxSourceDir
        , runProgram = tool ctx (programOf ldProgram progdb)
        , runArguments = [textArg "-r", textArg "-o", outputArg target] ++ (if responseFiles then [] else map inputArg objects)
        , runResponseFile = if responseFiles then Just (map inputArg objects) else Nothing
        , runEnvironment = []
        , runAbsolute = False
        }
  where
    responseFiles = arResponseFilesSupported ctxCompiler

-- | @strip@ over a file, in place.
stripRun :: Context -> ProgramDb -> [String] -> FilePath -> Run FilePath
stripRun ctx@Context{ctxSourceDir} progdb args target =
    Run
        { runDirectory = ctxSourceDir
        , runProgram = tool ctx (programOf stripProgram progdb)
        , runArguments = map textArg args ++ [pathArg target]
        , runResponseFile = Nothing
        , runEnvironment = []
        , runAbsolute = False
        }

-- | The arguments @strip@ takes for an executable, or for a library on
-- the platforms where libraries are stripped at all
-- ('Distribution.Simple.Program.Strip').
stripArguments :: Platform -> ProgramDb -> Bool -> Maybe [String]
stripArguments (Platform _ os) progdb isLib
    | Nothing <- lookupProgram stripProgram progdb = Nothing
    | not isLib = Just (case os of OSX -> ["-x"]; _ -> [])
    | os `elem` [OSX, IOS, AIX, Solaris, OpenBSD, Windows] = Nothing
    | otherwise = Just ["--strip-unneeded"]

-- | The configured program, which the unit's programs have.
programOf :: Distribution.Simple.Program.Program -> ProgramDb -> ConfiguredProgram
programOf prog progdb =
    fromMaybe (error ("the unit's programs lack " ++ programName prog)) (lookupProgram prog progdb)

-- | A configured program as the graph names it: by its path when the
-- plan builds it, as a tool of the machine otherwise.
tool :: Context -> ConfiguredProgram -> Program FilePath
tool Context{ctxRoot} prog
    | path `isUnder` ctxRoot = Path path
    | otherwise = Tool (programId prog) path
  where
    path = programPath prog

-- | The registration of a unit's records into its db (DESIGN.md §8,
-- "What a dependent reads of a unit"): each record written
-- @${pkgroot}@-relative, then the cache, which is the record as a
-- dependent reads it. It reads nothing the unit's build writes, so the
-- unit is known before it is built. Gives the cache.
registration :: Context -> FilePath -> [InstalledPackageInfo] -> UnitAnalysis (G.Artifact Root)
registration ctx@Context{ctxUnit, ctxUnitDir} db records = do
    written <- for confs $ \(conf, ipi) ->
        fst
            <$> actionOf
                scope
                Registering
                (edge "write" ("write " ++ takeFileName conf ++ ": " ++ what) [conf] [] [Write conf (toUTF8LBS (showInstalledPackageInfo (relocatableRecord ctxUnitDir ipi)))])
    theOutput
        <$> actionIn
            scope
            Registering
            (edge "ghc-pkg" ("register " ++ what) [db </> "package.cache"] [] [Exec (recacheRun ctx db)])
            (map Is (concat written))
            []
            []
  where
    scope = unitScope ctx
    what = prettyShow (packageId ctxUnit)
    confs = [(db </> prettyShow (IPI.installedUnitId ipi) <.> "conf", ipi) | ipi <- records]

-- | The stamp of a unit that registers (DESIGN.md §8): a file that
-- changes whenever what the unit's build wrote does, after its links
-- and its installs. It is what a dependent reads that cannot say which
-- of the unit's files it reads. The unit's record does not do: it is
-- the same when only the library's objects or interfaces changed, and
-- so is the cache @ghc-pkg recache@ writes.
unitStamp :: Context -> [G.Artifact Root] -> UnitAnalysis (G.Artifact Root)
unitStamp ctx@Context{ctxUnit} built =
    theOutput
        <$> actionIn
            (unitScope ctx)
            Registering
            (edge "stamp" ("built " ++ prettyShow (packageId ctxUnit)) [stamp] [] [Stamp stamp])
            (map Is built)
            []
            []
  where
    stamp = unitStampFile ctx

unitStampFile :: Context -> FilePath
unitStampFile Context{ctxUnitDir} = ctxUnitDir </> "unit.stamp"

-- | The one named output of an action that has one.
theOutput :: ([G.Artifact Root], [G.Artifact Root]) -> G.Artifact Root
theOutput (outputs, _) = case outputs of
    [o] -> o
    _ -> error "theOutput: the edge does not have one output"

-- | What a dependent reads of a unit that registers into the db, from
-- the artifacts of its record, the headers it installs, what a link
-- reads of it and its stamp.
unitRegistered :: Context -> FilePath -> G.Artifact Root -> [G.Artifact Root] -> [G.Artifact Root] -> G.Artifact Root -> Registered
unitRegistered ctx db record headers libraries stamp =
    foldr seq () installed `seq`
        foldr seq () linked `seq`
            Registered
                { registeredDb = rootAt ctx db
                , registeredRecord = G.artifactPath record
                , registeredHeaders = installed
                , registeredLibraries = linked
                , registeredStamp = G.artifactPath stamp
                }
  where
    installed = map G.artifactPath headers
    linked = map G.artifactPath libraries

-- | The compiler's @ghc-pkg@, configured with the environment's programs.
ghcPkgOf :: Context -> ConfiguredProgram
ghcPkgOf Context{ctxUnit} =
    ConfiguredProgram
        { programId = "ghc-pkg"
        , programVersion = Nothing
        , programDefaultArgs = []
        , programOverrideArgs = []
        , programOverrideEnv = []
        , programProperties = Map.empty
        , programLocation = UserSpecified (fromMaybe "ghc-pkg" (Map.lookup "ghc-pkg" (unitProgramPaths ctxUnit)))
        , programMonitorFiles = []
        }

-- | A test suite's run, in the console: the executable with its
-- arguments and environment, then a stamp. Its output goes to the
-- terminal, and no log is written.
testRunEdge :: Context -> TestRun -> Edge FilePath
testRunEdge Context{ctxUnit, ctxSourceDir} TestRun{..} =
    (edge "test" ("test " ++ name ++ ": " ++ prettyShow (packageId ctxUnit)) [stamp] [testRunExecutable] [Exec run, Touch stamp])
        { edgePool = Just ConsolePool
        }
  where
    name = unUnqualComponentName testRunName
    stamp = testRunLogDir </> name <.> "ok"
    (program, arguments) = case testRunWrapper of
        Just wrapper -> (Path wrapper, testRunExecutable : testRunArguments)
        Nothing -> (Path testRunExecutable, testRunArguments)
    run =
        Run
            { runDirectory = ctxSourceDir
            , runProgram = program
            , runArguments = map textArg arguments
            , runResponseFile = Nothing
            , runEnvironment =
                [("PATH", EnvPrependPath testRunPath) | not (null testRunPath)]
                    ++ [(var, EnvSet value) | (var, Just value) <- testRunEnvironment]
                    ++ [("HPCTIXFILE", EnvSet tix) | Just tix <- [testRunTixFile]]
            , runAbsolute = False
            }

--------------------------------------------------------------------------------
-- Setup-mode units

-- | The edges of a Custom or Hooks unit: the Setup executable's compile,
-- then one edge per phase, each an opaque run of the executable whose
-- output is a stamp, or the file the phase writes where it writes one
-- (DESIGN.md §3, §8).
setupGraph ::
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    Context ->
    UnitBuild ->
    IO (([Edge FilePath], [FilePath], [FilePath]), Provided)
setupGraph env _settings plan ctx@Context{ctxRoot, ctxUnit = unit, ctxUnitDir, ctxSourceDir, ctxCompiler, ctxPlatform, ctxRoots, ctxDbs} build@UnitBuild{..} = do
    let options = setupScriptOptions env plan unit build
        (buildType, cabalVersion, deps) = case unitSetup of
            SetupExecutable{setupBuildType, setupCabalVersion, setupPackages} -> (setupBuildType, setupCabalVersion, setupPackages)
            InLibrary -> error "setupGraph: the unit runs in-library"
        a = absolutePath ctx
        setupExe = a (setupProgFile options)
        setupScript = a (setupHs options)
        setupHooksFile = a (setupHooks options)
        macros = a (setupMacrosFile options)
        what = prettyShow (packageId unit)

    -- The script: the package's, or the one latti writes for Hooks.
    scriptEdges <- case buildType of
        Custom -> do
            useHs <- doesFileExist (ctxSourceDir </> "Setup.hs")
            if useHs
                then return [edge "copy" ("copy Setup.hs: " ++ what) [setupScript] [ctxSourceDir </> "Setup.hs"] [Copy (ctxSourceDir </> "Setup.hs") setupScript]]
                else do
                    let lhs = ctxSourceDir </> "Setup.lhs"
                    contents <- readFile lhs
                    unlitted <- either return dieWithException (unlit lhs contents)
                    return [(edge "write" ("unlit Setup.lhs: " ++ what) [setupScript] [lhs] [Write setupScript (toUTF8LBS unlitted)])]
        Hooks ->
            return
                [ edge "write" ("write setup.hs: " ++ what) [setupScript] [] [Write setupScript hooksSetupScript]
                , edge "copy" ("copy SetupHooks.hs: " ++ what) [setupHooksFile] [ctxSourceDir </> "SetupHooks.hs"] [Copy (ctxSourceDir </> "SetupHooks.hs") setupHooksFile]
                ]
        _ -> error "setupGraph: no Setup executable for this build type"
    -- The dbs of the setup dependencies that the plan builds, by what
    -- their units provide.
    setupDbs <- for [db | SpecificPackageDB db <- usePackageDB options, db `isUnder` ctxRoot] $ \db ->
        case Map.lookup (rootIn ctxRoots db) ctxDbs of
            Just Registered{registeredRecord, registeredStamp} -> return [registeredRecord, registeredStamp]
            Nothing -> die' ("the package db " ++ db ++ " is under the project, and no unit of the plan registers into it")
    let macrosEdge = edge "write" ("write setup_macros.h: " ++ what) [macros] [] [Write macros (toUTF8LBS (setupMacrosContents (packageId unit) deps))]
        compileEdge = edge "ghc" ("ghc setup: " ++ what) [setupExe] [] [Exec (ghcRun ctx (useProgramDb options) (map (fmap (normalise . (ctxSourceDir </>))) (ghcArgs ctxCompiler ctxPlatform (setupCompileOptions options buildType deps))))]

        setupRun cmd getCommon flags args =
            Run
                { runDirectory = ctxSourceDir
                , runProgram = Path setupExe
                , runArguments = map textArg (setupCommandArgs cmd getCommon flags args)
                , runResponseFile = Nothing
                , runEnvironment = setupEnvironment options
                , runAbsolute = True
                }
        cabalFile = ctxSourceDir </> prettyShow (packageName unit) <.> "cabal"
        setupConfig = a (unitDistDir Path.</> makeRelativePathEx "setup-config")
        buildStamp = ctxUnitDir </> "build.stamp"
        scope = unitScope ctx
        -- A Setup reads the package as it likes, and so does the compile
        -- of the script.
        readsTree e = e{edgeReadsSourceTree = edgeRule e `elem` ["setup", "ghc"]}
        action section e = actionIn scope section (readsTree e)

    (provides, sectioned) <- runUnitAnalysis ctx False $ do
        dependencies <- map Is . dependenciesWhole <$> dependencyArtifacts ctx
        unpacked <- map Is <$> unpackedArtifact ctx
        for_ scriptEdges (actionOf scope Building . readsTree)
        _ <- actionOf scope Building (readsTree macrosEdge)
        dbs <- mapM (lift . G.provided) (concat setupDbs)
        _ <- action Building compileEdge [At setupScript] (At macros : map Is dbs ++ [At setupHooksFile | buildType == Hooks]) unpacked
        case unitConfigure of
            SetupConfigure flags args ->
                void $
                    action
                        Building
                        (edge "setup" ("setup configure: " ++ what) [setupConfig] [] [Exec (setupRun (Cabal.configureCommand defaultProgramDb) Cabal.configCommonFlags (filterConfigureFlags flags cabalVersion) args)])
                        [At setupExe, At cabalFile]
                        dependencies
                        unpacked
            _ -> return ()
        for_ unitBuildStep $ \BuildStep{buildFlags, buildArgs} ->
            action
                Building
                (edge "setup" ("setup build: " ++ what) [buildStamp] [] [Exec (setupRun (Cabal.buildCommand defaultProgramDb) Cabal.buildCommonFlags (filterBuildFlags buildFlags cabalVersion) buildArgs), Touch buildStamp])
                [At setupConfig]
                (At setupExe : dependencies)
                []
        -- The record is the one the Setup's register phase writes
        -- (DESIGN.md §8), after its build, and the cache is made over
        -- it. The stamp is of the record, the one file of the unit's
        -- that an action declares.
        db <- for unitRegister $ \RegisterStep{registerCommonFlags, registerDB} -> do
            let conf = registerDB </> prettyShow (installedUnitId unit) <.> "conf"
                flags = filterRegisterFlags (setupHsRegisterFlags (unitConfigured unit) registerCommonFlags conf) cabalVersion
            (record, _) <-
                action
                    Registering
                    (edge "setup" ("setup register: " ++ what) [conf] [] [Exec (setupRun Cabal.registerCommand Cabal.registerCommonFlags flags [])])
                    [At buildStamp]
                    [At setupExe]
                    []
            cache <-
                theOutput
                    <$> action
                        Registering
                        (edge "ghc-pkg" ("register " ++ what) [registerDB </> "package.cache"] [] [Exec (recacheRun ctx registerDB)])
                        (map Is record)
                        []
                        []
            stamp <- unitStamp ctx record
            return (unitRegistered ctx registerDB cache [] [stamp] stamp)
        for_ unitTest $ \TestStep{testFlags, testArgs} ->
            let stamp = ctxUnitDir </> "test.stamp"
             in action
                    Testing
                    (edge "setup" ("setup test: " ++ what) [stamp] [] [Exec (setupRun Cabal.testCommand Cabal.testCommonFlags (filterTestFlags testFlags cabalVersion) testArgs), Touch stamp]){edgePool = Just ConsolePool}
                    [At buildStamp]
                    [At setupExe]
                    []
        return $! unitProvides ctxUnitDir db [] [] True
    let section s = [e | (s', e) <- sectioned, s' == s]
    return
        (
            ( map snd sectioned
            , unitOutputs (section Registering) [buildStamp | isJust unitBuildStep]
            , concatMap edgeOutputs (section Testing)
            )
        , provides
        )

-- | @ghc-pkg recache@ over a db.
recacheRun :: Context -> FilePath -> Run FilePath
recacheRun ctx@Context{ctxRoot} db =
    Run
        { runDirectory = ctxRoot
        , runProgram = Tool "ghc-pkg" (programPath (ghcPkgOf ctx))
        , runArguments = [textArg "recache", textArg "--package-db=" <> pathArg db]
        , runResponseFile = Nothing
        , runEnvironment = []
        , runAbsolute = False
        }

--------------------------------------------------------------------------------
-- Sources

-- | The fetch and unpack edges of every package the plan takes from a
-- repository, one set per package (DESIGN.md §13): the tarball and the
-- revision's @.cabal@ file are downloaded, each checked against the hash
-- the plan pins inside its download edge; the tarball is extracted with
-- its own @.cabal@ left out and the revision's written in its place.
-- The unpack edge declares as its outputs every file under the source
-- directory that the package's units read, so that their edges may name
-- them; the @.cabal@ file is the stamp the units wait for.
--
-- Each package's edges are an analysis of their own, made after its
-- units': what the unpack edge writes is what those said they read.
sourceEdges :: Roots -> FilePath -> [UnitGraph FilePath] -> IO [Edge FilePath]
sourceEdges roots dist unitGraphs =
    fmap concat . sequence $
        [ map snd . snd
            <$> runAnalysisOf
                ("the sources of " ++ prettyShow pkgid)
                roots
                (const False)
                False
                (mapM_ (actionOf scope Building) (packageEdges pkgid g (concatMap unitGraphEdges graphs)))
        | (pkgid, graphs@(g : _)) <- Map.toList byPackage
        ]
  where
    scope = Scope{scopeRoots = roots, scopeProvided = Set.empty, scopeUnitDir = Nothing}
    byPackage =
        Map.fromListWith
            (flip (++))
            [ (packageId (unitGraphUnit g), [g])
            | g <- unitGraphs
            , TarballSource{} <- [unitSource (unitGraphBuild g)]
            ]
    fetchDir = dist </> "fetch"

    packageEdges pkgid UnitGraph{unitGraphUnit = unit, unitGraphBuild = UnitBuild{unitSource, unitWorkDir}} edges =
        fetchEdges ++ [unpackEdge]
      where
        srcDir = getSymbolicPath unitWorkDir
        name = prettyShow (packageName pkgid)
        what = prettyShow pkgid
        cabalFile = srcDir </> name <.> "cabal"
        tarball = fetchDir </> prettyShow pkgid <.> "tar.gz"
        revisionFile = fetchDir </> prettyShow pkgid <.> "cabal"
        (location, sourceHash) = case unitSource of
            TarballSource{sourceLocation, sourceHash = h} -> (sourceLocation, h)
            LocalSource -> error "sourceEdges: a local package"
        override = unitCabalFile (unitConfigured unit)
        revision = fromMaybe (0 :: Int) (readMaybe =<< lookup "x-revision" (PD.customFieldsPD (unitDescription (unitConfigured unit))))

        (fetchEdges, cabalInputs) = case location of
            RepoTarballPackage repo _ ->
                let urlOf = repoUrl repo
                 in ( [ (edge "fetch" ("fetch " ++ what) [tarball] [] [Fetch (urlOf (prettyShow pkgid <.> "tar.gz")) (fmap showHashValue sourceHash) tarball]){edgePool = Just FetchPool}
                      ]
                        ++ [ (edge "fetch" ("fetch " ++ what ++ " revision " ++ show revision) [revisionFile] [] [Fetch (urlOf ("revision" ++ "/" ++ show revision <.> "cabal")) (Just (showHashValue (hashValue text))) revisionFile]){edgePool = Just FetchPool}
                           | Just text <- [override]
                           ]
                    , [revisionFile | Just _ <- [override]]
                    )
            LocalUnpackedPackage _ -> error "sourceEdges: a local package"
        repoUrl repo file = case repo of
            RepoSecure{repoRemote} -> dropWhileEnd (== '/') (uriToString id (remoteRepoURI repoRemote) "") ++ "/package/" ++ prettyShow pkgid ++ "/" ++ file
            RepoLocalNoIndex{repoLocalDir} -> "file://" ++ repoLocalDir ++ "/" ++ file

        -- What the units read under the source directory that nothing
        -- writes: the unpack writes it.
        written = Set.fromList (concat [edgeOutputs e ++ edgeImplicitOutputs e | e <- edges])
        sources =
            ordNub
                [ f
                | e <- edges
                , f <- edgeInputs e ++ edgeImplicitInputs e ++ edgeOrderOnly e
                , f `isUnder` srcDir
                , f /= cabalFile
                , not (f `Set.member` written)
                ]
        unpackEdge =
            (edge "unpack" ("unpack " ++ what) [cabalFile] (tarball : cabalInputs) commands)
                { edgeImplicitOutputs = sources
                }
        commands =
            [ RemoveTree srcDir
            , Unpack{unpackTarball = tarball, unpackInto = takeDirectory srcDir, unpackExclude = fmap (const (prettyShow pkgid ++ "/" ++ name <.> "cabal")) override}
            ]
                ++ [Copy revisionFile cabalFile | Just _ <- [override]]

--------------------------------------------------------------------------------
-- Paths

-- | A package-relative path of the unit, absolute.
absolutePath :: Context -> SymbolicPath Pkg to -> FilePath
absolutePath Context{ctxWorkDir} p = normalise (interpretSymbolicPath (Just ctxWorkDir) p)

-- | Whether a path is the directory or under it, as written: a path package
-- outside the project, @root/../sibling/pkg@, counts as under the root,
-- so the export names it from the root (@../sibling/pkg@)
-- rather than by an absolute path of this machine.
isUnder :: FilePath -> FilePath -> Bool
isUnder path dir = splitDirectories (normalise dir) `isPrefixOf` splitDirectories (normalise path)

-- | The path from one directory to a file, with @..@ where the file is
-- not under it; the file itself when the two share no root.
relativePath :: FilePath -> FilePath -> FilePath
relativePath from to
    | null common = to
    | null ups && null downs = "."
    | otherwise = joinPath (ups ++ downs)
  where
    fromParts = pathComponents from
    toParts = pathComponents to
    common = commonPrefix fromParts toParts
    ups = map (const "..") (drop (length common) fromParts)
    downs = drop (length common) toParts
    commonPrefix (x : xs) (y : ys) | x == y = x : commonPrefix xs ys
    commonPrefix _ _ = []

-- | A path's components, with each @..@ taken back against the component
-- before it, as @cd@ does, since 'normalise' keeps them. A path package
-- outside the project is @root/../sibling/pkg@ here, and without
-- this 'relativePath' would count three directories from it up to
-- @root/.latti@ rather than two. A leading @..@, and one at the top of
-- an absolute path, stays.
pathComponents :: FilePath -> [FilePath]
pathComponents = reverse . foldl step [] . splitDirectories . normalise
  where
    step (prev : rest) ".."
        | prev /= "..", not (isAbsolute prev) = rest
    step acc part = part : acc

-- | A path in a command run in a directory, as both the build and the
-- export spell it: from the directory when it is under the project root,
-- which then moves with the checkout; as it is, absolute, otherwise.
spellPath :: FilePath -> FilePath -> FilePath -> String
spellPath root dir path
    | path `isUnder` root = relativePath dir path
    | otherwise = path

-- | A path under the root, relative to it; others as they are.
relativeToRoot :: FilePath -> FilePath -> FilePath
relativeToRoot root path
    | path `isUnder` root = relativePath root path
    | otherwise = path

