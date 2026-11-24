{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE TypeFamilies #-}

-- | The concrete install plan: the plan's units with everything the
-- build has to know about this machine attached to them.
--
-- A unit ("Latti.Unit") says what to build: its package, configuration,
-- dependencies and identity, for one compiler and platform. Nothing in
-- it says where anything is. Where things are comes from two places. The
-- 'BuildEnvironment' is what this machine provides: the configured
-- programs, the package dbs, what @pkg-config@ says and the installed
-- packages. The 'DistDirLayout' is where the project configuration puts
-- the build products: its root and its build directory, @.latti@.
-- 'concretise' joins the three once, after the planner's plan is pruned
-- to the targets: every node becomes its unit ("Latti.Unit.Planned"),
-- with its directory and the layout inside it, its own package db and
-- the stack of its dependencies' dbs, its source directory and the paths
-- of the build tools it depends on, as a 'ConcreteUnit'. The dry run,
-- the build and @plan.json@ read the concrete plan, the environment, and
-- from the layout only the project root and the build directory, which
-- root the graph's paths and hold the traces. The planner never sees the
-- concrete plan, nothing after it sees the planner's node, and the
-- environment is never serialised.
--
-- There is one build style (latti/README.md): every unit,
-- workspace package or dependency, builds in a directory of its own under
-- the project's build directory, and its record points there. A
-- dependency's tarball is unpacked under the build directory and built
-- as a checkout is.
--
-- This is cargo's split between a @Unit@ and its @CompilationFiles@, and
-- the target-graph half of DESIGN.md §8: the plan is static and pure, and a
-- path is a function of a unit, the layout and the environment.
module Latti.ConcretePlan (
    -- * The build environment
    BuildEnvironment (..),
    buildEnvironment,
    pkgConfigKey,
    queryPkgConfig,

    -- * The concrete plan
    ConcreteInstallPlan,
    ConcretePlanPackage,
    ConcreteReadyPackage,
    ConcreteUnit (..),
    concretise,
    unitExecutable,
    unitExeDependencies,
    dataDirsEnvironment,
    registeredPackageDBs,
) where

import Distribution.Pretty (prettyShow)

import Distribution.Client.DistDirLayout
import Distribution.Client.InstallPlan (GenericInstallPlan, GenericPlanPackage (..))
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectPlanning.Types (ElaboratedInstallPlan, ElaboratedSharedConfig (..))
import Distribution.Client.Types.ConfiguredId (HasConfiguredId (..))
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.ReadyPackage (GenericReadyPackage)

import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Compiler
import Distribution.Simple.Configure (ccLdOptionsBuildInfo, interpretPackageDbFlags)
import qualified Distribution.Simple.InstallDirs as InstallDirs
import Distribution.Simple.Program (ProgramDb, getDbProgramOutput, pkgConfigProgram, programId, programPath, requireProgramVersion)
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import Distribution.Simple.Program.Db (configuredPrograms)
import Distribution.Simple.Utils (ordNub)
import Distribution.Types.ComponentName (ComponentName (..), componentNameString)
import Distribution.Types.PkgconfigDependency (PkgconfigDependency (..))
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.Graph (IsNode (..))
import qualified Distribution.Utils.Graph as Graph
import Latti.Logger (Logger, quieter)
import Latti.Unit (Unit (..))
import qualified Latti.Unit as Unit
import Latti.Unit.Planned (plannedUnit)
import Distribution.Version (Version, mkVersion, orLaterVersion)

import qualified Data.Map as Map
import Data.Map.Strict (Map)
import Data.Maybe (mapMaybe)
import System.Directory (exeExtension)
import System.FilePath ((<.>), (</>))

--------------------------------------------------------------------------------
-- The build environment

-- | Where a plan is executed: everything the build needs that is a fact
-- about this machine rather than about the plan or the project. Built
-- once per run, after planning, from the toolchain probes, and never
-- cached, locked or serialised: a lock that held it would leak this
-- machine's paths. The project's own build directory is not here:
-- it is project configuration, and 'concretise' lays each unit's
-- directories out from it.
data BuildEnvironment = BuildEnvironment
    { envShared :: ElaboratedSharedConfig
    -- ^ The compiler and platform the plan is for. The environment is
    -- built for one plan.
    , envPrograms :: ProgramDb
    -- ^ All known programs configured once for the project: the compiler
    -- (ghc, ghc-pkg) with its tools (hsc2hs, haddock, hpc, runghc) and
    -- the toolchain programs (ar, ld, strip). Only the
    -- 'configuredPrograms' are used.
    , envPackageDBs :: PackageDBStackCWD
    -- ^ The package dbs every unit builds against before those of its
    -- dependencies: the compiler's global db and the project's extra dbs.
    -- There is no store db and no project db: each unit registers into a
    -- db of its own, 'unitPackageDB' (DESIGN.md §9).
    , envTempDirectory :: FilePath
    -- ^ @.latti/tmp@. Set, and read by nothing.
    , envPkgConfigBuildInfo :: Map [PkgconfigName] PD.BuildInfo
    -- ^ What @pkg-config@ says about each set of packages a component of
    -- the plan names in @pkgconfig-depends@: the include and library
    -- directories, libraries and options its @--cflags@ and @--libs@
    -- give, as the build info they add to the component's. A fact about
    -- this machine, asked once per set ('queryPkgConfig'), keyed by
    -- 'pkgConfigKey'. Cabal's configure asked per package, at configure
    -- time; the unit's analysis reads the answer from here instead.
    , envInstalled :: InstalledPackageIndex
    -- ^ The packages of the compiler's global db and the project's extra
    -- dbs, as the toolchain probe found them: where the build finds the
    -- boot packages the dependency plugin is built against (DESIGN.md §10).
    }

buildEnvironment ::
    ElaboratedSharedConfig ->
    ProgramDb ->
    -- | The extra package dbs the project configuration asks for.
    [Maybe PackageDBCWD] ->
    -- | The scratch directory.
    FilePath ->
    -- | What pkg-config says, 'queryPkgConfig'.
    Map [PkgconfigName] PD.BuildInfo ->
    -- | The installed packages of the package dbs.
    InstalledPackageIndex ->
    BuildEnvironment
buildEnvironment shared progdb projectPackageDBs tmpdir pkgConfigBuildInfo installed =
    BuildEnvironment
        { envShared = shared
        , envPrograms = progdb
        , envPackageDBs = interpretPackageDbFlags False projectPackageDBs
        , envTempDirectory = tmpdir
        , envPkgConfigBuildInfo = pkgConfigBuildInfo
        , envInstalled = installed
        }

-- | The pkg-config packages a component depends on, as the key of
-- 'envPkgConfigBuildInfo': in the order they are named, without repeats,
-- which is how Cabal's configure asked pkg-config about them.
pkgConfigKey :: PD.BuildInfo -> [PkgconfigName]
pkgConfigKey bi = ordNub [name | PkgconfigDependency name _ <- PD.pkgconfigDepends bi]

-- | Ask @pkg-config@ about every set of packages the components of these
-- packages name, once per set. The versions were checked by the solver; this
-- asks only for the flags. Nothing is asked when no component has a
-- @pkgconfig-depends@, so a plan without one needs no pkg-config.
queryPkgConfig :: Logger -> ProgramDb -> [PD.PackageDescription] -> IO (Map [PkgconfigName] PD.BuildInfo)
queryPkgConfig logger progdb0 packages
    | null keys = return Map.empty
    | otherwise = do
        (_, _, progdb) <-
            requireProgramVersion
                (quieter logger)
                pkgConfigProgram
                (orLaterVersion (mkVersion [0, 9, 0]))
                progdb0
        let pkgconfig = getDbProgramOutput (quieter logger) pkgConfigProgram progdb
        Map.fromList <$> sequence
            [ do
                ccflags <- pkgconfig ("--cflags" : pkgs)
                ldflags <- pkgconfig ("--libs" : pkgs)
                ldflagsStatic <- pkgconfig ("--libs" : "--static" : pkgs)
                return (key, ccLdOptionsBuildInfo (words ccflags) (words ldflags) (words ldflagsStatic))
            | key <- keys
            , let pkgs = map prettyShow key
            ]
  where
    keys =
        ordNub
            [ key
            | pkg <- packages
            , bi <- PD.allBuildInfo pkg
            , let key = pkgConfigKey bi
            , not (null key)
            ]

--------------------------------------------------------------------------------
-- The concrete plan

type ConcreteInstallPlan = GenericInstallPlan InstalledPackageInfo ConcreteUnit

type ConcretePlanPackage = GenericPlanPackage InstalledPackageInfo ConcreteUnit

type ConcreteReadyPackage = GenericReadyPackage ConcreteUnit

-- | A unit of the plan with its place on this machine: what the builder
-- needs that the plan deliberately does not store. Each field is a
-- function of the unit, the plan, the layout and the environment, computed
-- once by 'concretise'.
data ConcreteUnit = ConcreteUnit
    { unitConfigured :: Unit
    -- ^ The unit, as configured.
    , unitInstallDirs :: InstallDirs.InstallDirs FilePath
    -- ^ The layout inside its directory, 'unitDirs': what @Paths_<pkg>@
    -- bakes in and what a Setup is configured with. Nothing is installed
    -- anywhere else.
    , unitPackageDB :: FilePath
    -- ^ The package db its libraries are registered into, a directory of
    -- its own holding its entries and nothing else (DESIGN.md §9), inside
    -- its directory. A unit without a library never writes it.
    , unitPackageDBStack :: PackageDBStackCWD
    -- ^ The dbs it is configured and built against: the environment's,
    -- then the own db of every unit in its dependency closure that
    -- registers a library. Its own db is not among them; the register
    -- phase writes that one.
    , unitBuildDirectory :: FilePath
    -- ^ Its directory under the project's build directory: the @dist@
    -- directory its build writes into, which holds its package db, its
    -- @include/@ and @data/@ (latti/README.md).
    , unitCacheDirectory :: FilePath
    -- ^ @cache/@ under its directory. Set, and read by nothing.
    , unitSourceDirectory :: FilePath
    -- ^ Where its sources are, or will be unpacked to: the directory of a
    -- workspace package at a path, or a directory under the project's build directory
    -- for a tarball.
    , unitProgramPaths :: Map String FilePath
    -- ^ The program paths its configure is given: the compiler's configured
    -- programs, and the project configuration's for this package where
    -- the compiler has no say.
    , unitExeDependencyPaths :: [FilePath]
    -- ^ The directories of the executables it depends on, in the order of
    -- its dependencies; they go on the PATH of every phase of its build.
    , unitDependencyBuildCacheFiles :: [FilePath]
    -- ^ The @cache/build@ file of each direct dependency, where
    -- cabal-install's build file monitor kept its state. Set, and read by
    -- nothing: the engine's traces decide what rebuilds.
    }

instance Package ConcreteUnit where
    packageId = packageId . unitConfigured

instance HasUnitId ConcreteUnit where
    installedUnitId = installedUnitId . unitConfigured

instance HasConfiguredId ConcreteUnit where
    configuredId = configuredId . unitConfigured

instance IsNode ConcreteUnit where
    type Key ConcreteUnit = UnitId
    nodeKey = nodeKey . unitConfigured
    nodeNeighbors = nodeNeighbors . unitConfigured

-- | The units of a plan, each with the layout and the environment
-- attached. The graph is the planner's; its nodes become units.
concretise :: DistDirLayout -> BuildEnvironment -> ElaboratedInstallPlan -> ConcreteInstallPlan
concretise layout env plan =
    InstallPlan.new $
        Graph.fromDistinctList
            [ concretePlanPackage node
            | node <- InstallPlan.toList units
            ]
  where
    units :: GenericInstallPlan InstalledPackageInfo Unit
    units = InstallPlan.new (Graph.fromDistinctList (map planned (InstallPlan.toList plan)))

    planned (PreExisting ipkg) = PreExisting ipkg
    planned (Configured elab) = Configured (plannedUnit elab)
    planned (Installed elab) = Installed (plannedUnit elab)

    concretePlanPackage (PreExisting ipkg) = PreExisting ipkg
    concretePlanPackage (Configured unit) = Configured (concreteUnit layout env units unit)
    concretePlanPackage (Installed unit) = Installed (concreteUnit layout env units unit)

concreteUnit ::
    DistDirLayout ->
    BuildEnvironment ->
    GenericInstallPlan InstalledPackageInfo Unit ->
    Unit ->
    ConcreteUnit
concreteUnit layout env@BuildEnvironment{envPrograms} plan unit =
    ConcreteUnit
        { unitConfigured = unit
        , unitInstallDirs = unitDirs (buildDirectory layout unit)
        , unitPackageDB = packageDB layout unit
        , unitPackageDBStack =
            envPackageDBs env
                ++ [ SpecificPackageDB db
                   | dep <- InstallPlan.dependencyClosure plan (nodeNeighbors unit)
                   , Just db <- [planPackageDB layout dep]
                   ]
        , unitBuildDirectory = buildDirectory layout unit
        , unitCacheDirectory = distPackageCacheDirectory layout (installedUnitId unit)
        , unitSourceDirectory = sourceDirectory layout unit
        , -- The compiler's programs were configured with the project's
          -- settings for them already, so where the two name the same
          -- program, the compiler's path wins.
          unitProgramPaths =
            Map.fromList
                [ (programId prog, programPath prog)
                | prog <- configuredPrograms envPrograms
                ]
                <> Unit.profileProgramPaths (unitProfile unit)
        , unitExeDependencyPaths =
            [ path
            | cid <- unitTools unit
            , Just dep <- [InstallPlan.lookup plan (newSimpleUnitId cid)]
            , path <- planPackageExePaths layout dep
            ]
        , unitDependencyBuildCacheFiles =
            [ distPackageCacheFile layout (installedUnitId dep) "build"
            | node <- InstallPlan.directDeps plan (nodeKey unit)
            , dep <- InstallPlan.foldPlanPackage (const []) pure node
            ]
        }

-- | A unit's directory under the project's build directory, named by
-- its unit id; see 'distBuildDirectory'.
buildDirectory :: DistDirLayout -> Unit -> FilePath
buildDirectory layout = distBuildDirectory layout . installedUnitId

-- | Where a unit's sources are, or will be unpacked to; see
-- 'unitSourceDirectory'.
sourceDirectory :: DistDirLayout -> Unit -> FilePath
sourceDirectory layout unit =
    case unitLocation unit of
        LocalUnpackedPackage path -> path
        RepoTarballPackage _repo pkgid -> distUnpackedSrcDirectory layout pkgid

-- | The directory a plan package's executables end up in, for a
-- dependent that uses them as build tools: the unit's @bin/@.
-- Pre-existing packages contribute nothing; their executables are
-- assumed to be on the PATH already.
planPackageExePaths :: DistDirLayout -> GenericPlanPackage InstalledPackageInfo Unit -> [FilePath]
planPackageExePaths layout =
    InstallPlan.foldPlanPackage (const []) $ \unit ->
        [ InstallDirs.bindir (unitDirs (buildDirectory layout unit))
        | not (null (unitExecutables unit))
        ]

-- | The executables a unit depends on, as built by the plan: each by
-- its name, where it will be, and the version of its package, for a
-- build tool's version check.
unitExeDependencies :: ConcreteInstallPlan -> ConcreteUnit -> [(String, FilePath, Version)]
unitExeDependencies plan ConcreteUnit{unitConfigured = unit} =
    [ (unUnqualComponentName name, unitExecutable dep (CExeName name), pkgVersion (packageId dep))
    | cid <- unitTools unit
    , Just node <- [InstallPlan.lookup plan (newSimpleUnitId cid)]
    , dep <- InstallPlan.foldPlanPackage (const []) pure node
    , name <- executableNames (unitConfigured dep)
    ]
  where
    executableNames u = case unitScope u of
        Unit.WholePackage _ -> unitExecutables u
        Unit.OneComponent cname -> case componentNameString cname of
            Just n -> [n]
            Nothing -> []

-- | Where an executable, test suite or benchmark of a unit is once
-- built: in the unit's @bin/@, where the link writes it and where a
-- Setup's copy installs an executable, with this machine's executable
-- extension. A Setup-mode unit's test suite or benchmark is never
-- installed, so it is run from where its Setup's build put it,
-- @build/<name>/<name>@: the one place latti reads inside a Setup's build
-- directory (DESIGN.md §3).
unitExecutable :: ConcreteUnit -> ComponentName -> FilePath
unitExecutable ConcreteUnit{unitConfigured, unitBuildDirectory, unitInstallDirs} component =
    case component of
        CTestName _ | setupMode -> setupBuilt
        CBenchName _ | setupMode -> setupBuilt
        _ -> InstallDirs.bindir unitInstallDirs </> name <.> exeExtension
  where
    name = maybe (prettyShow (packageName unitConfigured)) unUnqualComponentName (componentNameString component)
    setupMode = unitThroughSetup unitConfigured
    setupBuilt = unitBuildDirectory </> "build" </> name </> name <.> exeExtension

-- | The layout inside a unit's directory, as install directories: what
-- @Paths_<pkg>@ bakes in and a Setup is configured with. The build writes
-- under @build/@ and links executables, test suites and benchmarks into
-- @bin/@, the register writes into @package.db/@, the install-includes
-- copies into @include/@ and the data-files copies into @data/@
-- (latti/README.md); the others are named and never written.
unitDirs :: FilePath -> InstallDirs.InstallDirs FilePath
unitDirs dir =
    InstallDirs.InstallDirs
        { InstallDirs.prefix = dir
        , InstallDirs.bindir = dir </> "bin"
        , InstallDirs.libdir = build
        , InstallDirs.libsubdir = ""
        , InstallDirs.dynlibdir = build
        , InstallDirs.bytecodelibdir = build
        , InstallDirs.flibdir = build
        , InstallDirs.libexecdir = dir </> "libexec"
        , InstallDirs.libexecsubdir = ""
        , InstallDirs.includedir = dir </> "include"
        , InstallDirs.datadir = dir </> "data"
        , InstallDirs.datasubdir = ""
        , InstallDirs.docdir = doc
        , InstallDirs.mandir = doc </> "man"
        , InstallDirs.htmldir = doc </> "html"
        , InstallDirs.haddockdir = doc </> "html"
        , InstallDirs.sysconfdir = dir </> "etc"
        }
  where
    build = dir </> "build"
    doc = dir </> "doc"

-- | The package db a unit registers its libraries into, 'unitPackageDB':
-- @package.db@ under its directory. One directory per unit, so a register
-- has one writer and no two units share a @package.cache@ (DESIGN.md §9).
packageDB :: DistDirLayout -> Unit -> FilePath
packageDB layout unit = buildDirectory layout unit </> "package.db"

-- | The db a plan package registers into, when it registers a library:
-- what a dependent puts on its stack ('unitPackageDBStack'). A
-- pre-existing package is in the global db already.
planPackageDB :: DistDirLayout -> GenericPlanPackage InstalledPackageInfo Unit -> Maybe FilePath
planPackageDB layout =
    InstallPlan.foldPlanPackage (const Nothing) $ \unit ->
        if unitRegisters unit then Just (packageDB layout unit) else Nothing

-- | The dbs the units of a plan register into: those of every unit that
-- registers a library, in the plan's order. With the environment's dbs
-- in front, the stack that sees everything the plan built; what @latti
-- run@ puts in its environment file.
registeredPackageDBs :: ConcreteInstallPlan -> [PackageDBCWD]
registeredPackageDBs plan =
    [ SpecificPackageDB (unitPackageDB unit)
    | node <- InstallPlan.toList plan
    , unit <- InstallPlan.foldPlanPackage (const []) pure node
    , unitRegisters (unitConfigured unit)
    ]

-- | The environment that makes the data files of the plan's units
-- findable wherever the tree is: one @<pkg>_datadir@ variable per unit
-- with @data-files@, pointing at the unit's @data/@, where the build
-- copies them (latti/README.md). @Paths_<pkg>@ bakes the same directory
-- in; the variable is what makes a relocated tree work.
dataDirsEnvironment :: ConcreteInstallPlan -> [(String, Maybe FilePath)]
dataDirsEnvironment =
    mapMaybe (InstallPlan.foldPlanPackage (const Nothing) dataDirEnvVar)
        . InstallPlan.toList
  where
    dataDirEnvVar :: ConcreteUnit -> Maybe (String, Maybe FilePath)
    dataDirEnvVar ConcreteUnit{unitConfigured, unitInstallDirs}
        | null (unitDataFiles unitConfigured) = Nothing
        | otherwise = Just (variable, Just (InstallDirs.datadir unitInstallDirs))
      where
        -- The package's name with its hyphens as underscores: the format
        -- of the variable is part of what @Paths_\<pkg\>@ promises.
        variable = map (\c -> if c == '-' then '_' else c) (prettyShow (packageName unitConfigured)) ++ "_datadir"
