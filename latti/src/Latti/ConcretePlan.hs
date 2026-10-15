{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE TypeFamilies #-}

-- | The concrete install plan: the elaborated plan with everything the
-- build has to know about this machine attached to it.
--
-- The elaborated plan ('ElaboratedInstallPlan') says what to build: each
-- unit's package, configuration, dependencies and identity, for one
-- compiler and platform. It is cached, locked and compared, and nothing in
-- it says where anything is. Where things are comes from two places. The
-- 'BuildEnvironment' is what this machine provides: the configured
-- programs, the package dbs and a scratch directory. The 'DistDirLayout'
-- is where the project configuration puts the build products: its root
-- and @--builddir@. 'concretise' joins the three once, after the plan is
-- pruned to the targets: every unit gets its directory and the layout
-- inside it, its own package db and the stack of its dependencies' dbs,
-- its cache and source directories and the paths of the build tools it
-- depends on, as a 'ConcreteUnit'. The dry run, the build and @plan.json@
-- read the concrete plan and the environment, and nothing else: the
-- layout is consumed here, the planner never sees the concrete plan, and
-- the environment is never serialised.
--
-- There is one build style (DESIGN.md §17, 2026-10-15): every unit,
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
    elaboratedPlanPackage,
    unitExecutable,
    unitExeDependencies,
    dataDirsEnvironment,
    registeredPackageDBs,
) where

import Distribution.Pretty (prettyShow)

import Distribution.Client.DistDirLayout
import Distribution.Client.InstallPlan (GenericInstallPlan, GenericPlanPackage (..))
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectPlanning.Types
import Distribution.Client.Types.ConfiguredId (HasConfiguredId (..))
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.ReadyPackage (GenericReadyPackage)

import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Build.PathsModule (pkgPathEnvVar)
import Distribution.Simple.Compiler
import Distribution.Simple.Configure (ccLdOptionsBuildInfo, interpretPackageDbFlags)
import qualified Distribution.Simple.InstallDirs as InstallDirs
import Distribution.Simple.Program (ProgramDb, getDbProgramOutput, pkgConfigProgram, programId, programPath, requireProgramVersion)
import Distribution.Simple.Program.Db (configuredPrograms)
import Distribution.Simple.Utils (ordNub)
import Distribution.Types.ComponentName (componentNameString)
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.PkgconfigDependency (PkgconfigDependency (..))
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.Graph (IsNode (..))
import qualified Distribution.Utils.Graph as Graph
import Latti.Logger (Logger, quieter)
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
-- once per run, after planning, and never cached: a plan cache that held
-- it would be invalidated by a moved store or a reinstalled compiler, and
-- a lock could leak paths. The project's own build directory is not here:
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
    -- ^ Scratch space for the build: where a Setup's register output is
    -- read back from. Nothing in it outlives the build.
    , envPkgConfigBuildInfo :: Map [PkgconfigName] PD.BuildInfo
    -- ^ What @pkg-config@ says about each set of packages a component of
    -- the plan names in @pkgconfig-depends@: the include and library
    -- directories, libraries and options its @--cflags@ and @--libs@
    -- give, as the build info they add to the component's. A fact about
    -- this machine, asked once per set ('queryPkgConfig'), keyed by
    -- 'pkgConfigKey'. Cabal's configure asked per package, at configure
    -- time; the unit's analysis reads the answer from here instead.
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
    BuildEnvironment
buildEnvironment shared progdb projectPackageDBs tmpdir pkgConfigBuildInfo =
    BuildEnvironment
        { envShared = shared
        , envPrograms = progdb
        , envPackageDBs = interpretPackageDbFlags False projectPackageDBs
        , envTempDirectory = tmpdir
        , envPkgConfigBuildInfo = pkgConfigBuildInfo
        }

-- | The pkg-config packages a component depends on, as the key of
-- 'envPkgConfigBuildInfo': in the order they are named, without repeats,
-- which is how Cabal's configure asked pkg-config about them.
pkgConfigKey :: PD.BuildInfo -> [PkgconfigName]
pkgConfigKey bi = ordNub [name | PkgconfigDependency name _ <- PD.pkgconfigDepends bi]

-- | Ask @pkg-config@ about every set of packages the components of these
-- units name, once per set. The versions were checked by the solver; this
-- asks only for the flags. Nothing is asked when no component has a
-- @pkgconfig-depends@, so a plan without one needs no pkg-config.
queryPkgConfig :: Logger -> ProgramDb -> [ElaboratedConfiguredPackage] -> IO (Map [PkgconfigName] PD.BuildInfo)
queryPkgConfig logger progdb0 units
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
            | elab <- units
            , bi <- PD.allBuildInfo (elabPkgDescription elab)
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
    { unitPlan :: ElaboratedConfiguredPackage
    -- ^ The unit as planned.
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
    -- @include/@ and @data/@ (DESIGN.md §17).
    , unitCacheDirectory :: FilePath
    -- ^ Where its file monitors keep their state, under its directory.
    , unitSourceDirectory :: FilePath
    -- ^ Where its sources are, or will be unpacked to: the directory of a
    -- local package, or a directory under the project's build directory
    -- for a tarball.
    , unitProgramPaths :: Map String FilePath
    -- ^ The program paths its configure is given: the compiler's configured
    -- programs, and the project configuration's for this package where
    -- the compiler has no say.
    , unitExeDependencyPaths :: [FilePath]
    -- ^ The directories of the executables it depends on, in the order of
    -- its dependencies; they go on the PATH of every phase of its build.
    , unitDependencyBuildCacheFiles :: [FilePath]
    -- ^ The build cache files of its dependencies. They change when
    -- a dependency is rebuilt, and the build file monitor watches them, so
    -- the unit rebuilds after its dependencies do (cabal #4202). Their
    -- hashes end up in this unit's own build cache, so this tracks
    -- transitive dependencies. It is the sources of the dependencies that
    -- are tracked this way, not their build products, which is wrong for
    -- unchanging rebuilds.
    }

instance Package ConcreteUnit where
    packageId = packageId . unitPlan

instance HasUnitId ConcreteUnit where
    installedUnitId = installedUnitId . unitPlan

instance HasConfiguredId ConcreteUnit where
    configuredId = configuredId . unitPlan

instance IsNode ConcreteUnit where
    type Key ConcreteUnit = UnitId
    nodeKey = nodeKey . unitPlan
    nodeNeighbors = nodeNeighbors . unitPlan

-- | Attach the layout and the environment to every unit of a plan. The
-- graph is the same; only the nodes change.
concretise :: DistDirLayout -> BuildEnvironment -> ElaboratedInstallPlan -> ConcreteInstallPlan
concretise layout env plan =
    InstallPlan.new (InstallPlan.planIndepGoals plan) $
        Graph.fromDistinctList
            [ concretePlanPackage node
            | node <- InstallPlan.toList plan
            ]
  where
    concretePlanPackage :: ElaboratedPlanPackage -> ConcretePlanPackage
    concretePlanPackage (PreExisting ipkg) = PreExisting ipkg
    concretePlanPackage (Configured elab) = Configured (concreteUnit layout env plan elab)
    concretePlanPackage (Installed elab) = Installed (concreteUnit layout env plan elab)

concreteUnit ::
    DistDirLayout ->
    BuildEnvironment ->
    ElaboratedInstallPlan ->
    ElaboratedConfiguredPackage ->
    ConcreteUnit
concreteUnit layout env@BuildEnvironment{envShared, envPrograms} plan elab =
    ConcreteUnit
        { unitPlan = elab
        , unitInstallDirs = unitDirs (buildDirectory layout envShared elab)
        , unitPackageDB = packageDB layout env elab
        , unitPackageDBStack =
            envPackageDBs env
                ++ [ SpecificPackageDB db
                   | dep <- InstallPlan.dependencyClosure plan (nodeNeighbors elab)
                   , Just db <- [planPackageDB layout env dep]
                   ]
        , unitBuildDirectory = buildDirectory layout envShared elab
        , unitCacheDirectory = distPackageCacheDirectory layout (distDirParams envShared elab)
        , unitSourceDirectory = sourceDirectory layout elab
        , -- The compiler's programs were configured with the project's
          -- settings for them already, so where the two name the same
          -- program, the compiler's path wins.
          unitProgramPaths =
            Map.fromList
                [ (programId prog, programPath prog)
                | prog <- configuredPrograms envPrograms
                ]
                <> cfgProgramPaths (elabConfiguration elab)
        , unitExeDependencyPaths =
            [ path
            | cid <- elabExeDependencies elab
            , Just dep <- [InstallPlan.lookup plan (newSimpleUnitId cid)]
            , path <- planPackageExePaths layout env dep
            ]
        , unitDependencyBuildCacheFiles =
            [ distPackageCacheFile layout (distDirParams envShared dep) "build"
            | node <- InstallPlan.directDeps plan (nodeKey elab)
            , dep <- InstallPlan.foldPlanPackage (const []) pure node
            ]
        }

-- | The plan package without its environment.
elaboratedPlanPackage :: ConcretePlanPackage -> ElaboratedPlanPackage
elaboratedPlanPackage (PreExisting ipkg) = PreExisting ipkg
elaboratedPlanPackage (Configured unit) = Configured (unitPlan unit)
elaboratedPlanPackage (Installed unit) = Installed (unitPlan unit)

-- | A unit's build directory under the project's.
buildDirectory :: DistDirLayout -> ElaboratedSharedConfig -> ElaboratedConfiguredPackage -> FilePath
buildDirectory layout shared = distBuildDirectory layout . distDirParams shared

-- | Where a unit's sources are, or will be unpacked to; see
-- 'unitSourceDirectory'.
sourceDirectory :: DistDirLayout -> ElaboratedConfiguredPackage -> FilePath
sourceDirectory layout elab =
    case elabPkgSourceLocation elab of
        LocalUnpackedPackage path -> path
        RepoTarballPackage _repo pkgid -> distUnpackedSrcDirectory layout pkgid

-- | The directories where the executables of a plan package end up: one
-- directory per executable under its build directory. Pre-existing
-- packages contribute nothing; their executables are assumed to be on
-- the PATH already.
planPackageExePaths :: DistDirLayout -> BuildEnvironment -> ElaboratedPlanPackage -> [FilePath]
planPackageExePaths layout env =
    InstallPlan.foldPlanPackage (const []) $ \elab ->
        let executables :: [FilePath]
            executables =
                case elabPkgOrComp elab of
                    -- Monolithic mode: all exes of the package
                    ElabPackage _ ->
                        unUnqualComponentName . PD.exeName
                            <$> PD.executables (elabPkgDescription elab)
                    -- Per-component mode: just the selected exe
                    ElabComponent comp ->
                        case fmap componentNameString (compComponentName comp) of
                            Just (Just n) -> [prettyShow n]
                            _ -> [""]
         in binDirectoryFor layout env elab <$> executables

-- | The executables a unit depends on, as built by the plan: each by
-- its name, where it will be, and the version of its package, for a
-- build tool's version check.
unitExeDependencies :: ConcreteInstallPlan -> ConcreteUnit -> [(String, FilePath, Version)]
unitExeDependencies plan ConcreteUnit{unitPlan = elab} =
    [ (name, unitExecutable dep name, pkgVersion (packageId dep))
    | cid <- elabExeDependencies elab
    , Just node <- [InstallPlan.lookup plan (newSimpleUnitId cid)]
    , dep <- InstallPlan.foldPlanPackage (const []) pure node
    , name <- executableNames (unitPlan dep)
    ]
  where
    executableNames e = case elabPkgOrComp e of
        ElabPackage _ -> map (unUnqualComponentName . PD.exeName) (PD.executables (elabPkgDescription e))
        ElabComponent comp -> case fmap componentNameString (compComponentName comp) of
            Just (Just n) -> [prettyShow n]
            _ -> []

-- | Where an executable, test suite or benchmark of a unit is once
-- built, named without its directory: under the unit's build directory,
-- with this machine's executable extension.
unitExecutable :: ConcreteUnit -> String -> FilePath
unitExecutable ConcreteUnit{unitBuildDirectory} name =
    unitBuildDirectory </> "build" </> name </> name <.> exeExtension

-- | The directory that holds one executable of a unit: where the link
-- writes it, under the unit's build directory.
binDirectoryFor :: DistDirLayout -> BuildEnvironment -> ElaboratedConfiguredPackage -> FilePath -> FilePath
binDirectoryFor layout BuildEnvironment{envShared} elab exe =
    buildDirectory layout envShared elab </> "build" </> exe

-- | The layout inside a unit's directory, as install directories: what
-- @Paths_<pkg>@ bakes in and a Setup is configured with. The build writes
-- under @build/@, the register into @package.db/@, the install-includes
-- copies into @include/@ and the data-files copies into @data/@
-- (DESIGN.md §17, 2026-10-15); the others are named and never written.
unitDirs :: FilePath -> InstallDirs.InstallDirs FilePath
unitDirs dir =
    InstallDirs.InstallDirs
        { InstallDirs.prefix = dir
        , InstallDirs.bindir = build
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
packageDB :: DistDirLayout -> BuildEnvironment -> ElaboratedConfiguredPackage -> FilePath
packageDB layout BuildEnvironment{envShared} elab = buildDirectory layout envShared elab </> "package.db"

-- | The db a plan package registers into, when it registers a library:
-- what a dependent puts on its stack ('unitPackageDBStack'). A
-- pre-existing package is in the global db already.
planPackageDB :: DistDirLayout -> BuildEnvironment -> ElaboratedPlanPackage -> Maybe FilePath
planPackageDB layout env =
    InstallPlan.foldPlanPackage (const Nothing) $ \elab ->
        if elabRequiresRegistration elab then Just (packageDB layout env elab) else Nothing

-- | The dbs the units of a plan register into: those of every unit that
-- registers a library, in the plan's order. With the environment's dbs
-- in front, the stack that sees everything the plan built; what @latti
-- run@ puts in its environment file.
registeredPackageDBs :: ConcreteInstallPlan -> [PackageDBCWD]
registeredPackageDBs plan =
    [ SpecificPackageDB (unitPackageDB unit)
    | node <- InstallPlan.toList plan
    , unit <- InstallPlan.foldPlanPackage (const []) pure node
    , elabRequiresRegistration (unitPlan unit)
    ]

distDirParams :: ElaboratedSharedConfig -> ElaboratedConfiguredPackage -> DistDirParams
distDirParams shared elab =
    DistDirParams
        { distParamUnitId = installedUnitId elab
        , distParamComponentId = elabComponentId elab
        , distParamPackageId = elabPkgSourceId elab
        , distParamComponentName = case elabPkgOrComp elab of
            ElabComponent comp -> compComponentName comp
            ElabPackage _ -> Nothing
        , distParamCompilerId = compilerId (pkgConfigCompiler shared)
        , distParamPlatform = pkgConfigPlatform shared
        , distParamOptimization = LBC.withOptimization $ elabBuildOptions elab
        }

-- | The environment that makes the data files of the plan's units
-- findable wherever the tree is: one @<pkg>_datadir@ variable per unit
-- with @data-files@, pointing at the unit's @data/@, where the build
-- copies them (DESIGN.md §17). @Paths_<pkg>@ bakes the same directory
-- in; the variable is what makes a relocated tree work.
dataDirsEnvironment :: ConcreteInstallPlan -> [(String, Maybe FilePath)]
dataDirsEnvironment =
    mapMaybe (InstallPlan.foldPlanPackage (const Nothing) dataDirEnvVar)
        . InstallPlan.toList
  where
    dataDirEnvVar :: ConcreteUnit -> Maybe (String, Maybe FilePath)
    dataDirEnvVar ConcreteUnit{unitPlan = elab, unitInstallDirs}
        | null (PD.dataFiles pkg) = Nothing
        | otherwise = Just (pkgPathEnvVar pkg "datadir", Just (InstallDirs.datadir unitInstallDirs))
      where
        pkg = elabPkgDescription elab
