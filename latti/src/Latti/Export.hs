{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveFunctor #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | The action graph of a whole plan, as data (DESIGN.md §8, §13; PLAN.md,
-- action graph step 7): every unit's edges, from the fetch of its tarball
-- to the run of its test suites, with their inputs and outputs as files
-- and their commands as programs with arguments. "Latti.Export.Ninja"
-- renders it as a Ninja build and "Latti.Export.Json" as JSON; @latti plan@
-- ("Latti.Plan") computes it.
--
-- The graph is what @latti build@ would do, taken apart. The unit
-- records come from "Latti.Analysis"; the component actions from
-- "Latti.Analysis.Component" over the inventory of the unpacked sources;
-- the Setup phases of a Custom or Hooks unit are one edge each, with a
-- stamp for an output where the phase has none to declare. What the
-- build does in-process that the graph has to say in files: a unit's
-- registration is the write of its @${pkgroot}@-relative records into
-- its own db and a @ghc-pkg recache@ over it; the generated modules and
-- headers are written at export time and copied into place; a
-- dependency edge between units is the dependent's compile reading the
-- dependency's @package.cache@. Every path is absolute here; the
-- renderers make them relative to the project root.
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
    resolveGraph,

    -- * Computing it
    planGraph,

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
import Distribution.Client.ProjectPlanning.Types
import Distribution.Client.SetupCompat (filterBuildFlags, filterConfigureFlags, filterRegisterFlags, filterTestFlags)
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.Repo (RemoteRepo (..), Repo (..))
import Distribution.Client.Utils (readMaybe)
import Latti.Action
import Latti.Analysis
import qualified Latti.Analysis.Graph as G
import Latti.Analysis.Component (componentActions)
import Latti.Analysis.Sources (ComponentSources (..), buildTargetDirOf, inventory)
import Latti.Cmd (Arg, argInputs, argOutputs, argText, inputArg, outputArg, pathArg, textArg)
import Latti.ConcretePlan
import Latti.Invocation (EnvValue (..))
import Latti.Logger (Logger)
import Latti.Path (Rooted (..), relPath, resolve)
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
import Distribution.Simple.ConfigureScript (ConfigureInvocation (..), configureScriptInvocation)
import Distribution.Simple.Flag (flagToList, fromFlag, pattern Flag, pattern NoFlag)
import Distribution.Simple.LocalBuildInfo
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.PreProcess (Preprocessor (..))
import Distribution.Simple.PreProcess.Unlit (unlit)
import Distribution.Simple.Program hiding (Program)
import qualified Distribution.Simple.Program
import Distribution.Simple.Program.Db (configuredPrograms)
import Distribution.Simple.Program.GHC (GhcDynLinkMode (..), GhcMode (..), GhcOptions (..), ghcArgs, splitRTSArgsBy)
import Distribution.Simple.Register (relocatableRecord)
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Simple.Utils (dieWithException, die', findHookedPackageDesc, ordNub, toUTF8LBS)
import Distribution.System (OS (..), Platform (..))
import Distribution.Types.BuildType (BuildType (..))
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.ParStrat (ParStratX (..))
import Distribution.Types.TargetInfo (TargetInfo (..))
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.LogProgress (runLogProgress)
import Distribution.Utils.NubList (fromNubListR)
import Distribution.Utils.Path hiding ((<.>), (</>))
import qualified Distribution.Utils.Path as Path
import Distribution.Version (mkVersion)
import Network.URI (uriToString)

import Control.Monad (foldM, guard)
import Control.Monad.State.Strict (StateT, evalStateT, get, gets, modify', put)
import Control.Monad.Trans.Class (lift)
import Data.Foldable (for_)
import qualified Data.ByteString.Lazy as LBS
import Data.List (dropWhileEnd, isPrefixOf)
import Data.Map (Map)
import qualified Data.Map as Map
import Data.Maybe (fromMaybe, isJust, mapMaybe, maybeToList)
import qualified Data.Set as Set
import Data.Traversable (for)
import System.Directory (doesFileExist)
import System.FilePath (dropTrailingPathSeparator, isAbsolute, joinPath, normalise, splitDirectories, takeDirectory, takeExtension, takeFileName, (<.>), (</>))
import System.IO (stderr)
import Text.PrettyPrint (render)

--------------------------------------------------------------------------------
-- The graph

-- | The action graph of a plan, its paths of type @p@: rooted
-- ('Rooted' 'Root') as 'planGraph' makes it and the Ninja export renders
-- it, absolute ('FilePath') as 'resolveGraph' gives it to the build and
-- the JSON export.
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
    deriving (Functor)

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
    deriving (Functor)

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
    -- adds to this edge's inputs: the objects of the candidate sources
    -- that were written ('Dyndep'), or the sources and CPP includes of a
    -- component's modules ('MakefileDyndep').
    , edgeDiscovered :: [Discovered p]
    -- ^ Where the edge says, once it ran, what it read that it could
    -- not name before (DESIGN.md §11, 2026-10-22).
    , edgeReadsSourceTree :: Bool
    -- ^ The edge reads files of its unit's sources that it neither
    -- names nor discovers, so the build takes a workspace unit's whole
    -- source tree as its input: preprocessing, a configure script, the
    -- Setup phases, an extra source that is neither C nor C++, a link
    -- with a library directory inside the package.
    }
    deriving (Functor)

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
    deriving (Functor)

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
    | -- | Which of the candidate sources were written, as the dyndep
      -- file that adds their objects to the edges that would read them:
      -- for each edge's output, the candidate sources and the objects
      -- to add for them.
      Dyndep
        { discoverEdges :: [(p, [(p, p)])]
        , discoverTo :: p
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
    deriving (Functor)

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
    deriving (Functor)

-- | What runs: a tool of the machine, named for the variable that stands
-- for it in the export, with the path latti found it at; or a file the
-- graph builds, or the user names, by its path.
data Program p
    = Tool String FilePath
    | Path p
    deriving (Functor)

--------------------------------------------------------------------------------
-- Roots

-- | Where a path of the graph is rooted (DESIGN.md §8, rooted paths): the
-- project, its build directory, a unit's directory below that, a
-- package's sources, or, for a file of the machine (a tool, the
-- compiler's installation), the whole path. The edges are still made
-- from absolute paths, and 'planGraph' roots each by the deepest root it
-- lies under, at that one place, until the analysis makes them rooted
-- (PLAN.md, "Before M0: the graph constructor", step 3).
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
    , rootsByDirectory :: Map [FilePath] Root
    -- ^ By the directory's segments.
    }

-- | The roots at these directories. Where two share a directory (a
-- package at the project root), the earlier is the directory's root. A
-- directory is kept normalised and without a trailing separator, which
-- 'normalise' leaves on @dir/.@.
rootsFrom :: [(Root, FilePath)] -> Roots
rootsFrom dirs =
    Roots
        { rootsLayout = Map.fromList [(root, directory dir) | (root, dir) <- dirs]
        , rootsByDirectory = Map.fromListWith (\_ earlier -> earlier) [(splitDirectories (directory dir), root) | (root, dir) <- dirs]
        }
  where
    directory = dropTrailingPathSeparator . normalise

-- | Each root and its directory.
rootDirectories :: Roots -> [(Root, FilePath)]
rootDirectories = Map.toList . rootsLayout

-- | Where a root is.
rootLayout :: Roots -> Root -> FilePath
rootLayout Roots{rootsLayout} root = case root of
    Unrooted path -> path
    _ -> fromMaybe (error ("rootLayout: no directory for " ++ show root)) (Map.lookup root rootsLayout)

-- | Where the graph's roots are.
graphLayout :: Graph p -> Root -> FilePath
graphLayout = rootLayout . graphRoots

-- | An absolute path under the deepest root it lies under, without
-- climbing; the whole path, 'Unrooted', under none.
rootIn :: Roots -> FilePath -> Rooted Root
rootIn Roots{rootsByDirectory} path =
    case [Rooted root rel | n <- [length parts, length parts - 1 .. 1], Just root <- [Map.lookup (take n parts) rootsByDirectory], Right rel <- [relPath (joinPath (drop n parts))]] of
        rooted : _ -> rooted
        [] -> Rooted (Unrooted path) mempty
  where
    parts = splitDirectories (normalise path)

-- | The graph with its paths absolute: for the build and the JSON export.
resolveGraph :: Graph (Rooted Root) -> Graph FilePath
resolveGraph g = fmap (resolve (graphLayout g)) g

--------------------------------------------------------------------------------
-- Computing it

-- | The graph of a concrete plan, given the record of every unit in it.
-- The sources of every unit must be in place: the inventory of each
-- component reads them.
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
    IO (Graph (Rooted Root))
planGraph logger root dist env settings plan builds = do
    let provs = providers env plan
        units =
            [ (unit, build)
            | InstallPlan.Configured unit <- InstallPlan.reverseTopologicalOrder plan
            , Just build <- [Map.lookup (installedUnitId unit) builds]
            ]
        plugin = dependencyPlugin dist env
        -- A unit's directory is below the build directory, and a
        -- package's sources may be the project root, or below it.
        roots =
            rootsFrom $
                [(UnitDir (installedUnitId unit), unitBuildDirectory unit) | (unit, _) <- units]
                    ++ [(Sources (packageId unit), getSymbolicPath (unitWorkDir build)) | (unit, build) <- units]
                    ++ [(BuildDir, dist), (Project, root)]
    -- Dependencies first: a unit's edges wait for what its dependencies'
    -- edges write.
    unitGraphs <-
        foldM
            ( \done (unit, build) -> do
                g <- unitGraph logger root roots env settings plan provs plugin (Map.fromList [(installedUnitId (unitGraphUnit d), d) | d <- done]) unit build
                return (done ++ [g])
            )
            []
            units
    -- The plugin's edges, when an edge runs it: a plan of dependencies
    -- alone has no discovery edge.
    let helpers = case plugin of
            Just Plugin{pluginReads, pluginEdges}
                | or [any (`elem` pluginReads) (edgeImplicitInputs e) | g <- unitGraphs, e <- unitGraphEdges g] -> pluginEdges
            _ -> []
    return . fmap (rootIn roots) $
        Graph
            { graphRoot = root
            , graphRoots = roots
            , graphDistDirectory = dist
            , graphPlatform = pkgConfigPlatform (envShared env)
            , graphCompilerId = compilerId (pkgConfigCompiler (envShared env))
            , graphCompilerLibDir = fromMaybe "" (Map.lookup "LibDir" (compilerProperties (pkgConfigCompiler (envShared env))))
            , graphPrograms = [(programId prog, programPath prog) | prog <- configuredPrograms (envPrograms env)]
            , graphSources = sourceEdges dist unitGraphs
            , graphHelpers = helpers
            , graphUnits = unitGraphs
            }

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
    -- compiles discover what they read (DESIGN.md §11, 2026-10-22). A
    -- tarball's sources are pinned by its hash in the lock.
    , ctxPlatform :: Platform
    , ctxCompiler :: Compiler
    , ctxImplicit :: [FilePath]
    -- ^ What every edge of the unit that runs a program reads: the
    -- @package.cache@ of each db of its dependencies that the plan
    -- builds, and the executables it depends on with their data files.
    , ctxOrderOnly :: [FilePath]
    -- ^ What must be in place first: the unpacked sources.
    , ctxDataDirs :: [(String, EnvValue)]
    -- ^ The @<pkg>_datadir@ variables of the plan's units with data
    -- files, for the programs the plan builds.
    , ctxPlugin :: Maybe Plugin
    -- ^ The dependency plugin, when the compiler can run it: what a
    -- workspace component's discovery edge runs in place of @ghc -M@.
    , ctxRoots :: Roots
    }

-- | A unit's edges.
unitGraph ::
    Logger ->
    FilePath ->
    Roots ->
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    Providers ->
    Maybe Plugin ->
    -- | The graphs of the units before this one, by unit id.
    Map UnitId (UnitGraph FilePath) ->
    ConcreteUnit ->
    UnitBuild ->
    IO (UnitGraph FilePath)
unitGraph logger root roots env settings plan provs plugin done unit build@UnitBuild{..} = do
    let -- A build tool the plan builds: its executable, and the data
        -- files its unit copies, which the tool reads through its
        -- @<pkg>_datadir@ variable.
        exeDependencyFiles =
            [exe | (_, exe, _) <- unitExeDependencies plan unit]
                ++ concat
                    [ [ out
                      | dep <- Map.elems done
                      , dir `isUnder` unitBuildDirectory (unitGraphUnit dep)
                      , e <- unitGraphEdges dep
                      , edgeRule e == "copy"
                      , out <- edgeOutputs e
                      , out `isUnder` (unitBuildDirectory (unitGraphUnit dep) </> "data")
                      ]
                    | dir <- unitExeDependencyPaths unit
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
                , ctxImplicit =
                    concat
                        [ [db </> "package.cache", dbStamp db]
                        | SpecificPackageDB db <- unitPackageDBStack unit
                        , db `isUnder` root
                        ]
                        ++ exeDependencyFiles
                , ctxOrderOnly = maybeToList (unpackedStamp unit build)
                , ctxDataDirs = [(var, EnvSet dir) | (var, Just dir) <- dataDirsEnvironment plan]
                , ctxPlugin = plugin
                , ctxRoots = roots
                }
    (edges, outputs, tests) <- case unitSetup of
        InLibrary -> inLibraryGraph logger env settings plan provs ctx build
        SetupExecutable{} -> setupGraph env settings plan ctx build
    return
        UnitGraph
            { unitGraphUnit = unit
            , unitGraphBuild = build
            , unitGraphEdges = edges
            , unitGraphOutputs = outputs
            , unitGraphTests = tests
            }

-- | The file whose existence says a tarball unit's sources are unpacked:
-- the package's @.cabal@ file, written last by the unpack edge.
unpackedStamp :: ConcreteUnit -> UnitBuild -> Maybe FilePath
unpackedStamp unit UnitBuild{unitSource, unitWorkDir} = case unitSource of
    LocalSource -> Nothing
    TarballSource{} -> Just (getSymbolicPath unitWorkDir </> prettyShow (packageName unit) <.> "cabal")

--------------------------------------------------------------------------------
-- The dependency plugin

-- | The dependency plugin as a build makes it (DESIGN.md §10,
-- 2026-10-26): from the source latti carries ("Latti.Plugin"), compiled
-- against the compiler's boot packages into a shared library, and
-- registered in a package db of its own, which a discovery edge names.
data Plugin = Plugin
    { pluginDB :: FilePath
    , pluginReads :: [FilePath]
    -- ^ What a discovery edge reads of it: the db's cache, and the
    -- library, which may change when the record does not.
    , pluginEdges :: [Edge FilePath]
    }

-- | The plugin, under the project's build directory, when the compiler
-- can run it ('pluginSupported') and the boot packages it imports are
-- installed, the dependencies of the compiler's own @ghc@ package.
-- Otherwise a discovery edge runs @ghc -M@.
dependencyPlugin :: FilePath -> BuildEnvironment -> Maybe Plugin
dependencyPlugin dist BuildEnvironment{envShared, envPrograms, envInstalled} = do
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
        Plugin
            { pluginDB = db
            , pluginReads = [cache, library]
            , pluginEdges =
                [ edge "write" ("write " ++ what) [source] [] [Write source pluginSource]
                , (edge "ghc" ("ghc dyn: " ++ what) [library, interface] [source] [Exec compile])
                    { edgeImplicitOutputs = [object]
                    }
                , edge "write" ("write " ++ takeFileName conf ++ ": " ++ what) [conf] [] [Write conf (toUTF8LBS record)]
                , (edge "ghc-pkg" ("register " ++ what) [cache] [conf] [Exec recache])
                    { edgeImplicitInputs = [library, interface]
                    }
                ]
            }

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
    IO ([Edge FilePath], [FilePath], [FilePath])
inLibraryGraph
    logger
    env
    BuildTimeSettings{buildSettingToolVerbosity, buildSettingKeepTempFiles}
    plan
    provs
    ctx@Context{ctxRoot, ctxUnit = unit, ctxUnitDir, ctxWorkDir, ctxImplicit, ctxOrderOnly}
    UnitBuild{unitDistDir, unitConfigure, unitBuildStep, unitRegister, unitTest} = do
        -- The programs: the build tools the plan builds are promised at
        -- their paths, built or not.
        progdb <- unitProgramDb logger env unit (unitExeDependencies plan unit)
        index <- either (die' . render) return (dependencyIndex provs plan unit)
        lbi0 <-
            runLogProgress logger $
                localBuildInfo logger buildSettingToolVerbosity env plan index unit ctxWorkDir unitDistDir progdb buildSettingKeepTempFiles

        -- A Configure unit's script runs now, as the build would run it,
        -- so that what its .buildinfo adds is in the actions; the export
        -- runs it again before the compiles. Its edge is made after the
        -- components', which say what else it wrote.
        (lbi, configureEdge, configureStamp) <- case unitConfigure of
            ConfigureScript -> do
                lbi <- InLibrary.configureAction logger (detached stderr) False lbi0
                ConfigureInvocation{..} <-
                    configureScriptInvocation logger (configFlags lbi0) (flagAssignment lbi0) (withPrograms lbi0) (hostPlatform lbi0)
                buildinfo <- findHookedPackageDesc (Just ctxWorkDir) (buildDir lbi0)
                let stamp = ctxUnitDir </> "configure.stamp"
                    e =
                        (edge "configure" ("configure " ++ prettyShow (packageId unit)) [stamp] [configureScript] [])
                            { edgeImplicitOutputs = map (interpretSymbolicPath (Just ctxWorkDir)) (maybeToList buildinfo)
                            , edgeImplicitInputs = ctxImplicit
                            , edgeOrderOnly = ctxOrderOnly
                            , edgeReadsSourceTree = True
                            , edgeCommands =
                                [ Exec
                                    Run
                                        { runDirectory = configureDirectory
                                        , runProgram = Tool "sh" (programPath configureShell)
                                        , runArguments = map textArg (configureScript : configureArguments)
                                        , runResponseFile = Nothing
                                        , runEnvironment = configureEnvironment
                                        , runAbsolute = True
                                        }
                                , Touch stamp
                                ]
                            }
                return (lbi, Just e, [stamp])
            _ -> return (lbi0, Nothing, [])
        let ctx' = ctx{ctxOrderOnly = ctxOrderOnly ++ configureStamp}

        -- The export's @Paths_<pkg>@ names its directories relative to
        -- the project root, where the export runs: a committed export
        -- holds no absolute path (DESIGN.md §13). The build's bakes them
        -- absolute (§17); @<pkg>_datadir@ overrides both.
        let lbiExport = withInstallDirTemplates (fmap (toPathTemplate . relativeToRoot ctxRoot . fromPathTemplate)) lbi

        -- The components, in build order.
        components <- case unitBuildStep of
            Nothing -> return []
            Just BuildStep{buildFlags} -> do
                targets <- InLibrary.componentTargets logger buildFlags lbi
                let distPref = fromFlag (Cabal.buildDistPref buildFlags)
                    numJobs = Cabal.toFlag $ case Cabal.buildNumJobs buildFlags of
                        Flag n -> NumJobs n
                        NoFlag -> Serial
                for (zip (True : repeat False) targets) $ \(first, target) -> do
                    sources <- inventory logger lbi target
                    actions <-
                        either dieWithException return $
                            componentActions numJobs distPref first target lbiExport sources
                    return (target, sources, actions)

        -- The analysis: the configure script's known outputs, the
        -- components' nodes, and the configure action last, once the
        -- components have said what they read under the unit's directory
        -- that no other action writes, which the script wrote (network's
        -- generated header, copied as an install-include), so that a tree
        -- where it has not run has a rule for them. Its edge goes first.
        edges <- runUnitAnalysis ctx' (isJust configureEdge) $ do
            known <- declarePaths ctx' (concat [edgeOutputs e ++ edgeImplicitOutputs e | Just e <- [configureEdge]])
            for_ components $ \(target, sources, actions) -> componentNodes ctx' lbi target sources actions
            for_ configureEdge $ \e -> do
                wrote <- gets (reverse . fromMaybe [] . declaredConfigure)
                let art = artifactAt ctx' Set.empty
                    (stamps, buildinfo) = splitAt (length (edgeOutputs e)) known
                inputs <- mapM art (edgeInputs e)
                implicit <- mapM art (edgeImplicitInputs e)
                orderOnly <- mapM art (edgeOrderOnly e)
                lift $
                    G.action
                        G.noInputs{G.explicitInputs = inputs, G.implicitInputs = implicit, G.orderOnlyInputs = orderOnly}
                        (G.Outputs stamps (buildinfo ++ wrote))
                        e
        let (configureEdges, buildEdges) = case configureEdge of
                Just _ -> (drop (length edges - 1) edges, take (length edges - 1) edges)
                Nothing -> ([], edges)
            buildOutputs = concatMap edgeOutputs buildEdges

        -- The registration: the records, @${pkgroot}@-relative, into the
        -- unit's db, then the cache.
        let registerEdges = case unitRegister of
                Nothing -> []
                Just RegisterStep{registerDB} ->
                    registrationEdges ctx registerDB buildOutputs (unitRecords ctxWorkDir lbi)

        -- The test runs.
        let testEdges = maybe [] (map (testRunEdge ctx) . testRuns) unitTest

        return
            ( configureEdges ++ buildEdges ++ registerEdges ++ testEdges
            , unitOutputs registerEdges buildOutputs
            , concatMap edgeOutputs testEdges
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
unitLayout = rootLayout . ctxRoots

-- | A path the inherited code names, rooted where it enters.
rootAt :: Context -> FilePath -> Rooted Root
rootAt = rootIn . ctxRoots

-- | A unit's analysis: the constructor, with what the unit declared so
-- far by path, since the inherited steps name what they read by path.
type UnitAnalysis = StateT Declared (G.Analysis Root (Edge FilePath))

data Declared = Declared
    { declaredOutputs :: Map FilePath (G.Output Root)
    -- ^ Every output the unit declared, by its path.
    , declaredConfigure :: Maybe [G.Output Root]
    -- ^ For a Configure unit, the files the components read under the
    -- unit's directory that no other action writes, the latest first:
    -- the configure script wrote them (network's generated header,
    -- copied as an install-include), and its action binds them.
    }

-- | Run a unit's analysis: its edges, in the order its actions were
-- made, or every error the constructor found, which is latti's bug.
runUnitAnalysis :: Context -> Bool -> UnitAnalysis () -> IO [Edge FilePath]
runUnitAnalysis ctx configure analysis =
    case G.runAnalysis layout (evalStateT analysis Declared{declaredOutputs = Map.empty, declaredConfigure = if configure then Just [] else Nothing}) of
        Left errors -> die' (unlines (("the action graph of " ++ prettyShow (packageId (ctxUnit ctx)) ++ " is wrong:") : map (("  " ++) . G.renderAnalysisError layout) errors))
        Right ((), nodes) -> return (map edgeOf nodes)
  where
    layout = unitLayout ctx
    edgeOf G.Node{..} =
        nodePayload
            { edgeOutputs = map resolved nodeOutputs
            , edgeImplicitOutputs = map resolved nodeImplicitOutputs
            , edgeInputs = map resolved nodeInputs
            , edgeImplicitInputs = map resolved nodeImplicitInputs
            , edgeOrderOnly = map resolved nodeOrderOnly
            , edgeDyndep = fmap resolved nodeDyndep
            }
    resolved = resolve layout

-- | Declare an output at each path.
declarePaths :: Context -> [FilePath] -> UnitAnalysis [G.Output Root]
declarePaths ctx paths = for paths $ \path -> do
    o <- lift (G.declare (rootAt ctx path))
    modify' (\d -> d{declaredOutputs = Map.insert (normalise path) o (declaredOutputs d)})
    return o

-- | The artifact at a path an inherited step names: the output declared
-- there, one of the candidates, a file the configure script wrote, or a
-- source.
artifactAt :: Context -> Set.Set FilePath -> FilePath -> UnitAnalysis (G.Artifact Root)
artifactAt ctx candidates path = do
    d <- get
    case Map.lookup key (declaredOutputs d) of
        Just o -> return (G.output o)
        Nothing
            | key `Set.member` candidates -> lift (G.candidate rooted)
            | Just wrote <- declaredConfigure d
            , path `isUnder` ctxUnitDir ctx -> do
                o <- lift (G.declare rooted)
                put d{declaredOutputs = Map.insert key o (declaredOutputs d), declaredConfigure = Just (o : wrote)}
                return (G.output o)
            | otherwise -> lift (G.source rooted)
  where
    key = normalise path
    rooted = rootAt ctx path

-- | The nodes of one component's actions. Each action is a node, and the
-- edges between them are artifacts: a compile reads the sources the
-- inventory found, the preprocessed modules, the generated modules and
-- the dependencies' dbs; an extra source's compile comes after the
-- modules', whose stub headers it may include; a link reads every
-- object; a candidate object reaches an archive or a link through the
-- dyndep file the 'Discover' node writes. Every step's outputs are
-- declared before any action is made, so that an action may read an
-- output whose action comes later; a path a step names is an artifact
-- by 'artifactAt'.
--
-- A workspace unit's compiles also say what they read (DESIGN.md §11,
-- 2026-10-22): a discovery edge runs the dependency plugin, or @ghc -M@
-- with a compiler the plugin is not for, before them and gives them the
-- modules' sources and CPP includes through a dyndep file; each
-- compile dumps its interfaces, whose usages name what Template Haskell
-- read; a C or C++ source's compile writes the C compiler's dependency
-- file.
componentNodes :: Context -> LocalBuildInfo -> TargetInfo -> ComponentSources -> [Action] -> UnitAnalysis ()
componentNodes ctx@Context{ctxRoot, ctxUnit, ctxImplicit, ctxOrderOnly, ctxPlatform, ctxLocal, ctxSourceDir, ctxPlugin} lbi target ComponentSources{sourcesFound} actions = do
    -- Every output, declared: the steps', then the discovery edge's.
    declared <- for steps $ \step -> (,) step <$> declarePaths ctx (map af (actionOutputs step))
    discoveryOutputs <- case discovery of
        Just _ -> do
            dyndepOutputs <- declarePaths ctx [dyndepFile]
            implicitOutputs <- declarePaths ctx (makefile : [moduleJson | Just _ <- [ctxPlugin]])
            return (Just (dyndepOutputs, implicitOutputs))
        Nothing -> return Nothing
    let outputsOf p = [G.output o | (step, os) <- declared, p step, o <- os]
        autogenOutputs = outputsOf (\s -> case s of Autogen{} -> True; _ -> False)
        preprocessOutputs = outputsOf (\s -> case s of Preprocess{} -> True; CopyFile{copyFileTo} | isBootCopy copyFileTo -> True; _ -> False)
        compileOutputs = outputsOf (\s -> case s of Compile{} -> True; _ -> False)
        extraOutputs = outputsOf (\s -> case s of CompileExtra{extraCandidate = Nothing} -> True; _ -> False)
    found <- mapM (art . a) sourcesFound
    implicit <- mapM art ctxImplicit
    orderOnly <- mapM art ctxOrderOnly
    let compileInputs = ordNub (found ++ preprocessOutputs ++ autogenOutputs)
        ins = G.noInputs
        dyndepOf = case discoveryOutputs of
            Just (o : _, _) -> Just (G.output o)
            _ -> Nothing

    -- The module graph, from the dependency plugin, or @ghc -M@, with the
    -- flags of the first compile, for a workspace unit: the makefile (and
    -- the plugin's JSON), and the dyndep file that gives every compile
    -- edge of the component its modules' sources and CPP includes. The
    -- two write the same makefile.
    case (discovery, discoveryOutputs) of
        (Just opts, Just (dyndepOutputs, implicitOutputs)) -> do
            plugin <- mapM art (maybe [] pluginReads ctxPlugin)
            let dyndep =
                    MakefileDyndep
                        { dyndepMakefile = makefile
                        , dyndepDirectory = ctxSourceDir
                        , dyndepTargets = map fst compiles
                        , dyndepTo = dyndepFile
                        , dyndepDepfile = dyndepFile <.> "d"
                        }
            node
                (edge "depend" (maybe "ghc -M: " (const "module graph: ") ctxPlugin ++ what) [] [] ([RemoveFile makefile] ++ [RemoveFile moduleJson | Just _ <- [ctxPlugin]] ++ [Exec (ghcRun ctx progdb (dependOptions opts) dependArgs), dyndep]))
                    { edgeDiscovered = [Depfile (dyndepFile <.> "d") ctxRoot]
                    }
                ins{G.explicitInputs = compileInputs, G.implicitInputs = implicit ++ plugin, G.orderOnlyInputs = orderOnly}
                (G.Outputs dyndepOutputs implicitOutputs)
        _ -> return ()

    -- The autogen edges, one per file.
    sequence_
        [ node (edge "write" ("write " ++ autogenFileName file ++ ": " ++ what) [] [] [Write path contents]) ins (G.Outputs [o] [])
        | (Autogen{autogenDir, autogenFiles}, os) <- declared
        , ((file, contents), o) <- zip (Map.assocs autogenFiles) os
        , let path = a autogenDir </> autogenFileName file
        ]

    for_ declared $ \(step, os) -> case step of
        Autogen{} -> return ()
        Preprocess{ppPreprocessor, ppSource, ppInvocation} -> do
            source <- art (a ppSource)
            node
                (edge "preprocess" (preprocessorName ppPreprocessor ++ " " ++ shortName ppSource ++ ": " ++ what) [] [] [Exec (invocationRun ctx ppInvocation)])
                    { edgeReadsSourceTree = True
                    }
                ins{G.explicitInputs = [source], G.implicitInputs = autogenOutputs ++ implicit, G.orderOnlyInputs = orderOnly}
                (G.Outputs os [])
        CopyFile{copyFileFrom, copyFileTo} -> do
            from <- art (a copyFileFrom)
            node
                (edge "copy" ("copy " ++ shortName copyFileFrom ++ ": " ++ what) [] [] [Copy (a copyFileFrom) (a copyFileTo)])
                ins{G.explicitInputs = [from], G.orderOnlyInputs = orderOnly}
                (G.Outputs os [])
        Discover{discoverOutput} ->
            node
                (edge "discover" ("discover the C sources written: " ++ what) [] [] [Dyndep candidateEdges (a discoverOutput)])
                ins{G.orderOnlyInputs = preprocessOutputs}
                (G.Outputs os [])
        Compile{compileWays, compileOptions} ->
            node
                ( edge "ghc" ("ghc " ++ unwords (map wayName compileWays) ++ ": " ++ what) [] [] [Exec (ghcRun ctx progdb compileOptions dumpArgs)]
                )
                    { edgeDiscovered = [InterfaceDumps{dumpsMakefile = makefile, dumpsDirectory = dumpDir, dumpsRunDirectory = ctxSourceDir} | Just _ <- [discovery]]
                    }
                ins{G.explicitInputs = compileInputs, G.implicitInputs = implicit ++ maybeToList dyndepOf, G.orderOnlyInputs = orderOnly, G.dyndepInput = dyndepOf}
                (G.Outputs os [])
        CopyDirectory{copyFrom, copyTo} ->
            node
                (edge "copy" ("copy " ++ shortName copyFrom ++ ": " ++ what) [] [] [CopyTree (a copyFrom) (a copyTo)])
                ins{G.implicitInputs = compileOutputs}
                (G.Outputs os [])
        CompileExtra{extraSource, extraWay, extraCandidate, extraOptions} -> do
            source <- art (a extraSource)
            let (options, discovered) = case map af (actionOutputs step) of
                    obj : _ -> extraDepfile obj extraSource extraOptions
                    [] -> (extraOptions, id)
            node
                (discovered (edge "ghc" ("ghc " ++ wayName extraWay ++ " " ++ shortName extraSource ++ ": " ++ what) [] [] [Exec (ghcRun ctx progdb options [])]))
                ins
                    { G.explicitInputs = [source]
                    , G.implicitInputs = autogenOutputs ++ compileOutputs ++ implicit
                    , G.orderOnlyInputs = orderOnly ++ [o | Just _ <- [extraCandidate], o <- preprocessOutputs]
                    }
                (G.Outputs os [])
        Archive{archiveTarget, archiveObjects, archiveCandidates, archiveStrip} -> do
            objects <- mapM (art . a) archiveObjects
            discovered <- candidatesArtifact archiveCandidates
            node
                (stripped archiveStrip True [a archiveTarget] (edge "ar" ("ar " ++ takeFileName (getSymbolicPath archiveTarget) ++ ": " ++ what) [] [] (RemoveFile (a archiveTarget) : arCommands ctx progdb (a archiveTarget) (map a archiveObjects))))
                ins{G.explicitInputs = objects, G.implicitInputs = maybeToList discovered, G.dyndepInput = discovered}
                (G.Outputs os [])
        CombineObjects{combineTarget, combineObjects, combineCandidates} -> do
            objects <- mapM (art . a) combineObjects
            discovered <- candidatesArtifact combineCandidates
            node
                (edge "ld" ("ld -r " ++ takeFileName (getSymbolicPath combineTarget) ++ ": " ++ what) [] [] [Exec (ldRun ctx progdb (a combineTarget) (map a combineObjects))])
                ins{G.explicitInputs = objects, G.implicitInputs = maybeToList discovered, G.dyndepInput = discovered}
                (G.Outputs os [])
        Link{linkWay, linkOptions, linkCandidates, linkStrip} -> do
            inputs <- mapM (art . a) (fromNubListR (ghcOptInputFiles linkOptions))
            discovered <- candidatesArtifact linkCandidates
            node
                ( stripped linkStrip False (take 1 (map af (actionOutputs step))) $
                    (edge "ghc" ("link " ++ wayName linkWay ++ " " ++ concatMap (takeFileName . getSymbolicPath) (flagToList (ghcOptOutputFile linkOptions)) ++ ": " ++ what) [] [] [Exec (ghcRun ctx progdb linkOptions [])])
                        { edgeReadsSourceTree = linkReadsTree linkOptions
                        }
                )
                ins
                    { G.explicitInputs = inputs
                    , G.implicitInputs = ordNub (compileOutputs ++ extraOutputs ++ compileInputs) ++ implicit ++ maybeToList discovered
                    , G.orderOnlyInputs = orderOnly
                    , G.dyndepInput = discovered
                    }
                (G.Outputs os [])
        Rename{renameFrom, renameTo} -> do
            from <- art (a renameFrom)
            node
                (edge "move" ("rename " ++ shortName renameFrom ++ ": " ++ what) [] [] [Move (a renameFrom) (a renameTo)])
                ins{G.explicitInputs = [from]}
                (G.Outputs os [])
  where
    progdb = withPrograms lbi
    cname = showComponentName (componentLocalName (targetCLBI target))
    what = prettyShow (packageId ctxUnit) ++ " " ++ cname
    steps = map actionStep actions
    a = absolutePath ctx

    af :: FilePath -> FilePath
    af f = a (makeSymbolicPath f :: SymbolicPath Pkg File)
    isBootCopy p = ".hs-boot" `isSuffixOfPath` getSymbolicPath p
    isSuffixOfPath suffix p = reverse suffix `isPrefixOf` reverse p

    -- An action, whose commands' input and output files must be among
    -- its inputs and outputs.
    node e i o = lift (G.checkedAction (argInputs args) (argOutputs args) i o e)
      where
        args = concat [runArguments ++ fromMaybe [] runResponseFile | Exec Run{runArguments, runResponseFile} <- edgeCommands e]

    art = artifactAt ctx candidateSources

    -- @strip@ over the step's output, in place, as the edge's last
    -- command, when the step asks for it and the platform strips such a
    -- file (a library when @lib@).
    stripped wanted lib outs e
        | wanted
        , out : _ <- outs
        , Just args <- stripArguments ctxPlatform progdb lib =
            e{edgeCommands = edgeCommands e ++ [Exec (stripRun ctx progdb args out)]}
        | otherwise = e

    -- The C sources @c2hs@ may write, which no action declares, and the
    -- 'Discover' output an archive or link reads to learn which it did.
    candidateSources = Set.fromList [normalise src | (_, cands) <- candidateEdges, (src, _) <- cands]
    candidatesArtifact mcs = case mcs of
        Nothing -> return Nothing
        Just Candidates{candidatesDiscovered} -> Just <$> art (a candidatesDiscovered)

    -- The module graph's files, in the component's build directory.
    componentDir = a (buildTargetDirOf lbi (targetCLBI target))
    makefile = componentDir </> "modules.make"
    moduleJson = componentDir </> "modules.json"
    dyndepFile = componentDir </> "modules.dyndep"
    compiles = [(af out, opts) | step@Compile{compileOptions = opts} <- steps, out : _ <- [actionOutputs step]]
    discovery = case compiles of
        (_, opts) : _ | ctxLocal -> Just opts
        _ -> Nothing
    -- The plugin is loaded in the compiler's way, which it is built in:
    -- dynamic, in place of the compile's way, since @-dynamic@ after
    -- @-static -dynamic-too@ only gets a warning, and before them GHC
    -- looks for the plugin's static interface. The plugin's own session
    -- has no way, as @ghc -M@'s has none.
    dependOptions opts = case ctxPlugin of
        Nothing -> opts{ghcOptMode = Flag GhcModeDepAnalysis}
        Just _ -> opts{ghcOptMode = NoFlag, ghcOptDynLinkMode = Flag GhcDynamicOnly}
    dependArgs =
        concat
            [ [textArg "-package-db", pathArg pluginDB, textArg "-plugin-package", textArg pluginPackage, textArg "--frontend", textArg pluginModule, textArg "-ffrontend-opt", outputArg moduleJson]
            | Just Plugin{pluginDB} <- [ctxPlugin]
            ]
            ++ [textArg "-include-cpp-deps", textArg "-dep-makefile", outputArg makefile]

    -- The interface dumps, under the component's build directory. GHC
    -- names a dump after the module's source path, so a source path that
    -- climbs out of the package (@..@) would climb out of the dump
    -- directory: it is padded by as many components as any of them
    -- climbs, the export's build directory, relative to the package,
    -- among them.
    dumpDir = componentDir </> "dump-hi" </> joinPath (replicate climb "_")
    climb =
        maximum . (0 :) $
            leadingUps (relativePath ctxSourceDir ctxRoot)
                : [leadingUps (getSymbolicPath dir) | (_, opts) <- take 1 compiles, dir <- fromNubListR (ghcOptSourcePath opts), not (isAbsolute (getSymbolicPath dir))]
    leadingUps = length . takeWhile (== "..") . splitDirectories . normalise
    dumpArgs = [arg | Just _ <- [discovery], arg <- [textArg "-ddump-hi", textArg "-ddump-to-file", textArg "-dumpdir", pathArg dumpDir]]
    -- A workspace unit's C or C++ source writes the C compiler's
    -- dependency file beside its object; any other extra source reads
    -- what it reads.
    extraDepfile :: FilePath -> SymbolicPath Pkg File -> GhcOptions -> (GhcOptions, Edge FilePath -> Edge FilePath)
    extraDepfile obj src opts
        | not ctxLocal = (opts, id)
        | ext `elem` [".c"] = (opts{ghcOptCcOptions = ghcOptCcOptions opts ++ depFlags}, discovered)
        | ext `elem` [".cpp", ".cc", ".cxx", ".c++", ".C"] = (opts{ghcOptCxxOptions = ghcOptCxxOptions opts ++ depFlags}, discovered)
        | otherwise = (opts, \e -> e{edgeReadsSourceTree = True})
      where
        ext = takeExtension (getSymbolicPath src)
        depfile = obj <.> "d"
        -- The target is the object: GHC has the C compiler write to a
        -- temporary name, and Ninja wants the depfile to name the edge's
        -- output.
        depFlags = ["-MD", "-MF", depfile, "-MT", obj]
        discovered e = e{edgeDiscovered = [Depfile depfile ctxSourceDir]}

    -- A link reads a library in a directory of the package that nothing
    -- names.
    linkReadsTree opts = any (not . isAbsolute . getSymbolicPath) (fromNubListR (ghcOptLinkLibPath opts))

    -- The candidate objects an archive or link may gain, by its output.
    candidateEdges =
        [ (a (actionTarget step), [(a src, a obj) | (src, obj) <- candidateObjects cs])
        | step <- steps
        , Just cs <- [stepCandidates step]
        ]
    stepCandidates s = case s of
        Archive{archiveCandidates} -> archiveCandidates
        CombineObjects{combineCandidates} -> combineCandidates
        Link{linkCandidates} -> linkCandidates
        _ -> Nothing
    actionTarget s = case s of
        Archive{archiveTarget} -> archiveTarget
        CombineObjects{combineTarget} -> combineTarget
        Link{linkOptions} -> case ghcOptOutputFile linkOptions of
            Flag out -> out
            NoFlag -> error "componentNodes: a link without an output"
        _ -> error "componentNodes: not a target"

    -- A path in a description: as the package spells it, or its file
    -- name when it is absolute, since a description is in the export and
    -- the export holds no absolute path.
    shortName :: SymbolicPath Pkg to -> String
    shortName p
        | isAbsolute (getSymbolicPath p) = takeFileName (getSymbolicPath p)
        | otherwise = getSymbolicPath p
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
-- one, with the RTS options outside it as Cabal passes them. The options
-- record's paths are relative to the package directory, where GHC runs;
-- the arguments' are absolute, as every path of the graph is here. The
-- extra arguments go last, where the options record's own extras go.
ghcRun :: Context -> ProgramDb -> GhcOptions -> [Arg FilePath] -> Run FilePath
ghcRun ctx@Context{ctxSourceDir, ctxCompiler, ctxPlatform} progdb opts extra =
    Run
        { runDirectory = ctxSourceDir
        , runProgram = tool ctx (programOf ghcProgram progdb)
        , runArguments = if responseFiles then rtsArgs else args
        , runResponseFile = if responseFiles then Just otherArgs else Nothing
        , runEnvironment = []
        , runAbsolute = False
        }
  where
    args = map (fmap (normalise . (ctxSourceDir </>))) (ghcArgs ctxCompiler ctxPlatform opts) ++ extra
    (rtsArgs, otherArgs) = splitRTSArgsBy argText args
    responseFiles = case compilerCompatVersion GHC ctxCompiler of
        Just version -> version >= mkVersion [9, 4]
        Nothing -> False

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

-- | The archive of a library's objects, as 'Distribution.Simple.Program.Ar'
-- spells it in one call: through a response file when @ar@ reads one.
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

-- | The registration of a unit's records into its db: each record
-- written @${pkgroot}@-relative, then the cache, which is what a
-- dependent's compile reads. The cache waits for the unit's build.
registrationEdges :: Context -> FilePath -> [FilePath] -> [InstalledPackageInfo] -> [Edge FilePath]
registrationEdges ctx@Context{ctxUnit, ctxUnitDir, ctxRoot} db buildOutputs records =
    [ edge "write" ("write " ++ takeFileName conf ++ ": " ++ what) [conf] [] [Write conf (toUTF8LBS (showInstalledPackageInfo (relocatableRecord ctxUnitDir ipi)))]
    | (conf, ipi) <- confs
    ]
        ++ [ (edge "ghc-pkg" ("register " ++ what) [db </> "package.cache", dbStamp db] (map fst confs) [Exec recache, Stamp (dbStamp db)])
                { edgeImplicitInputs = buildOutputs
                }
           ]
  where
    what = prettyShow (packageId ctxUnit)
    confs = [(db </> prettyShow (IPI.installedUnitId ipi) <.> "conf", ipi) | ipi <- records]
    recache =
        Run
            { runDirectory = ctxRoot
            , runProgram = Tool "ghc-pkg" (programPath (ghcPkgOf ctx))
            , runArguments = [textArg "recache", textArg "--package-db=" <> pathArg db]
            , runResponseFile = Nothing
            , runEnvironment = []
            , runAbsolute = False
            }

-- | What a dependent reads of a unit's db besides its @package.cache@:
-- a stamp the registration writes, which changes whenever what it
-- registers does. The records are the same when only the library's
-- objects or interfaces changed, and so is the cache @ghc-pkg recache@
-- writes, which would cut a dependent's link and compiles off from a
-- library they read through it.
dbStamp :: FilePath -> FilePath
dbStamp db = db <.> "stamp"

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
-- terminal; the log the build writes is not kept.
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
    IO ([Edge FilePath], [FilePath], [FilePath])
setupGraph env _settings plan ctx@Context{ctxRoot, ctxUnit = unit, ctxUnitDir, ctxSourceDir, ctxImplicit, ctxOrderOnly} build@UnitBuild{..} = do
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
    let macrosEdge = edge "write" ("write setup_macros.h: " ++ what) [macros] [] [Write macros (toUTF8LBS (setupMacrosContents (packageId unit) deps))]
        setupDbCaches = concat [[db </> "package.cache", dbStamp db] | SpecificPackageDB db <- usePackageDB options, db `isUnder` ctxRoot]
        compileEdge =
            (edge "ghc" ("ghc setup: " ++ what) [setupExe] [setupScript] [Exec (ghcRun ctx (useProgramDb options) (setupCompileOptions options buildType deps) [])])
                { edgeImplicitInputs = macros : setupDbCaches ++ [setupHooksFile | buildType == Hooks]
                , edgeOrderOnly = ctxOrderOnly
                }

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

        configureEdge = case unitConfigure of
            SetupConfigure flags args ->
                [ (edge "setup" ("setup configure: " ++ what) [setupConfig] [setupExe, cabalFile] [Exec (setupRun (Cabal.configureCommand defaultProgramDb) Cabal.configCommonFlags (filterConfigureFlags flags cabalVersion) args)])
                    { edgeImplicitInputs = ctxImplicit
                    , edgeOrderOnly = ctxOrderOnly
                    }
                ]
            _ -> []
        buildEdge =
            [ (edge "setup" ("setup build: " ++ what) [buildStamp] [setupConfig] [Exec (setupRun (Cabal.buildCommand defaultProgramDb) Cabal.buildCommonFlags (filterBuildFlags buildFlags cabalVersion) buildArgs), Touch buildStamp])
                { edgeImplicitInputs = setupExe : ctxImplicit
                }
            | Just BuildStep{buildFlags, buildArgs} <- [unitBuildStep]
            ]
        registerEdges = case unitRegister of
            Nothing -> []
            Just RegisterStep{registerCommonFlags, registerDB} ->
                let conf = registerDB </> prettyShow (installedUnitId unit) <.> "conf"
                    flags = filterRegisterFlags (setupHsRegisterFlags (unitPlan unit) registerCommonFlags conf) cabalVersion
                 in [ (edge "setup" ("setup register: " ++ what) [conf] [buildStamp] [Exec (setupRun Cabal.registerCommand Cabal.registerCommonFlags flags [])])
                        { edgeImplicitInputs = [setupExe]
                        }
                    , edge "ghc-pkg" ("register " ++ what) [registerDB </> "package.cache", dbStamp registerDB] [conf] [Exec (recacheRun ctx registerDB), Stamp (dbStamp registerDB)]
                    ]
        testEdges =
            [ (edge "setup" ("setup test: " ++ what) [stamp] [buildStamp] [Exec (setupRun Cabal.testCommand Cabal.testCommonFlags (filterTestFlags testFlags cabalVersion) testArgs), Touch stamp])
                { edgePool = Just ConsolePool
                , edgeImplicitInputs = [setupExe]
                }
            | Just TestStep{testFlags, testArgs} <- [unitTest]
            , let stamp = ctxUnitDir </> "test.stamp"
            ]
    -- A Setup reads the package as it likes, and so does the compile of
    -- the script.
    let readsTree e = e{edgeReadsSourceTree = edgeRule e `elem` ["setup", "ghc"]}
    return
        ( map readsTree (scriptEdges ++ [macrosEdge, compileEdge] ++ configureEdge ++ buildEdge ++ registerEdges ++ testEdges)
        , unitOutputs registerEdges (map (const buildStamp) buildEdge)
        , concatMap edgeOutputs testEdges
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
sourceEdges :: FilePath -> [UnitGraph FilePath] -> [Edge FilePath]
sourceEdges dist unitGraphs =
    concat
        [ packageEdges pkgid g (concatMap unitGraphEdges graphs)
        | (pkgid, graphs@(g : _)) <- Map.toList byPackage
        ]
  where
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
        override = elabPkgDescriptionOverride (unitPlan unit)
        revision = fromMaybe (0 :: Int) (readMaybe =<< lookup "x-revision" (PD.customFieldsPD (elabPkgDescription (unitPlan unit))))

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
-- outside the project, @root/../pubgrub-hs/pubgrub@, counts as under the
-- root, so the export names it from the root (@../pubgrub-hs/pubgrub@)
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
-- outside the project is @root/../pubgrub-hs/pubgrub@ here, and without
-- this 'relativePath' would count three directories from it up to
-- @root/dist-latti@ rather than two. A leading @..@, and one at the top of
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

