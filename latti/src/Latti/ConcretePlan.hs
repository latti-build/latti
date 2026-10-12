{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE TypeFamilies #-}

-- | The concrete install plan: the elaborated plan with everything the
-- build has to know about this machine attached to it.
--
-- The elaborated plan ('ElaboratedInstallPlan') says what to build: each
-- unit's package, configuration, dependencies and identity, for one
-- compiler and platform. It is cached, locked and compared, and nothing in
-- it says where anything is. Where things are is the 'BuildEnvironment':
-- the configured programs, the store, the project's build directory and
-- the package dbs. 'concretise' joins the two once, after the plan is
-- pruned to the targets: every unit gets its install directories, its
-- package db stack, the parameters of its build directory and the paths of
-- the build tools it depends on, as a 'ConcreteUnit'. The dry run, the
-- build and @plan.json@ read the concrete plan; the planner never sees it,
-- and the environment is never serialised.
--
-- This is cargo's split between a @Unit@ and its @CompilationFiles@, and
-- the target-graph half of DESIGN.md §8: the plan is static and pure, and a
-- path is a function of a unit and the environment.
module Latti.ConcretePlan (
    -- * The build environment
    BuildEnvironment (..),
    buildEnvironment,

    -- * The concrete plan
    ConcreteInstallPlan,
    ConcretePlanPackage,
    ConcreteReadyPackage,
    ConcreteUnit (..),
    concretise,
    elaboratedPlanPackage,
    unitBuildDirectory,
    dataDirsEnvironment,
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
import qualified Distribution.Simple.InstallDirs as InstallDirs
import Distribution.Simple.Program (ProgramDb, programId, programPath)
import Distribution.Simple.Program.Db (configuredPrograms)
import Distribution.System (OS (..), buildOS)
import Distribution.Types.ComponentName (componentNameString)
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.Graph (IsNode (..))
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.Path (getSymbolicPath)

import qualified Data.Map as Map
import Data.Map.Strict (Map)
import Data.Maybe (mapMaybe)
import System.FilePath ((</>))

--------------------------------------------------------------------------------
-- The build environment

-- | Where a plan is executed: everything the build needs that is a fact
-- about this machine and this checkout rather than about the plan. Built
-- once per run, after planning, and never cached: a plan cache that held
-- it would be invalidated by a moved store or a reinstalled compiler, and
-- a lock could leak paths.
data BuildEnvironment = BuildEnvironment
    { envShared :: ElaboratedSharedConfig
    -- ^ The compiler and platform the plan is for. The environment is
    -- built for one plan.
    , envPrograms :: ProgramDb
    -- ^ All known programs configured once for the project: the compiler
    -- (ghc, ghc-pkg) with its tools (hsc2hs, haddock, hpc, runghc) and
    -- the toolchain programs (ar, ld, strip). Only the
    -- 'configuredPrograms' are used.
    , envDistDirLayout :: DistDirLayout
    -- ^ The project's build directory and what is under it.
    , envStoreDirLayout :: StoreDirLayout
    -- ^ The store.
    , envInstallDirTemplates :: InstallDirs.InstallDirTemplates
    -- ^ The install directory templates of inplace units: the compiler's
    -- user defaults overridden by the project's @install-dirs@ settings.
    -- Store units ignore them; see 'storePackageInstallDirs'.
    , envStorePackageDBs :: PackageDBStackCWD
    -- ^ The package dbs every unit builds against: the global db, the
    -- project's extra dbs, and the store db.
    , envInplacePackageDB :: PackageDBCWD
    -- ^ The project's own package db, where inplace units register.
    }

buildEnvironment ::
    ElaboratedSharedConfig ->
    ProgramDb ->
    DistDirLayout ->
    StoreDirLayout ->
    InstallDirs.InstallDirTemplates ->
    -- | The extra package dbs the project configuration asks for.
    [Maybe PackageDBCWD] ->
    BuildEnvironment
buildEnvironment shared progdb distDirLayout storeDirLayout templates projectPackageDBs =
    BuildEnvironment
        { envShared = shared
        , envPrograms = progdb
        , envDistDirLayout = distDirLayout
        , envStoreDirLayout = storeDirLayout
        , envInstallDirTemplates = templates
        , envStorePackageDBs = storePackageDBStack storeDirLayout compiler projectPackageDBs
        , envInplacePackageDB = distPackageDB distDirLayout (compilerId compiler)
        }
  where
    compiler = pkgConfigCompiler shared

--------------------------------------------------------------------------------
-- The concrete plan

type ConcreteInstallPlan = GenericInstallPlan InstalledPackageInfo ConcreteUnit

type ConcretePlanPackage = GenericPlanPackage InstalledPackageInfo ConcreteUnit

type ConcreteReadyPackage = GenericReadyPackage ConcreteUnit

-- | A unit of the plan with its place in the build environment: what the
-- builder needs that the plan deliberately does not store. Each field is a
-- function of the unit, the plan and the environment, computed once by
-- 'concretise'.
data ConcreteUnit = ConcreteUnit
    { unitPlan :: ElaboratedConfiguredPackage
    -- ^ The unit as planned.
    , unitInstallDirs :: InstallDirs.InstallDirs FilePath
    -- ^ Where its files go once built: a store directory named by the unit
    -- id, or the project's install-dir templates for an inplace unit.
    , unitPackageDBStack :: PackageDBStackCWD
    -- ^ The dbs it is configured, built and registered with: the store dbs,
    -- plus the project's own db for an inplace unit.
    , unitDistDirParams :: DistDirParams
    -- ^ What names its directories under the project's build directory.
    , unitProgramPaths :: Map String FilePath
    -- ^ The program paths its configure is given: the compiler's configured
    -- programs, and the project configuration's for this package where
    -- the compiler has no say.
    , unitExeDependencyPaths :: [FilePath]
    -- ^ The directories of the executables it depends on, in the order of
    -- its dependencies; they go on the PATH of every phase of its build.
    , unitInplaceDependencyBuildCacheFiles :: [FilePath]
    -- ^ The build cache files of its inplace dependencies. They change when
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

-- | Attach the environment to every unit of a plan. The graph is the same;
-- only the nodes change.
concretise :: BuildEnvironment -> ElaboratedInstallPlan -> ConcreteInstallPlan
concretise env plan =
    InstallPlan.new (InstallPlan.planIndepGoals plan) $
        Graph.fromDistinctList
            [ concretePlanPackage node
            | node <- InstallPlan.toList plan
            ]
  where
    concretePlanPackage :: ElaboratedPlanPackage -> ConcretePlanPackage
    concretePlanPackage (PreExisting ipkg) = PreExisting ipkg
    concretePlanPackage (Configured elab) = Configured (concreteUnit env plan elab)
    concretePlanPackage (Installed elab) = Installed (concreteUnit env plan elab)

concreteUnit :: BuildEnvironment -> ElaboratedInstallPlan -> ElaboratedConfiguredPackage -> ConcreteUnit
concreteUnit env@BuildEnvironment{envShared, envPrograms, envDistDirLayout} plan elab =
    ConcreteUnit
        { unitPlan = elab
        , unitInstallDirs = installDirs env elab
        , unitPackageDBStack = packageDBStack env elab
        , unitDistDirParams = distDirParams envShared elab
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
            , path <- planPackageExePaths env dep
            ]
        , unitInplaceDependencyBuildCacheFiles =
            [ distPackageCacheFile envDistDirLayout (distDirParams envShared dep) "build"
            | node <- InstallPlan.directDeps plan (nodeKey elab)
            , dep <- InstallPlan.foldPlanPackage (const []) pure node
            , isInplaceBuildStyle (elabBuildStyle dep)
            ]
        }

-- | The plan package without its environment.
elaboratedPlanPackage :: ConcretePlanPackage -> ElaboratedPlanPackage
elaboratedPlanPackage (PreExisting ipkg) = PreExisting ipkg
elaboratedPlanPackage (Configured unit) = Configured (unitPlan unit)
elaboratedPlanPackage (Installed unit) = Installed (unitPlan unit)

-- | The build directory of an inplace unit.
unitBuildDirectory :: BuildEnvironment -> ConcreteUnit -> FilePath
unitBuildDirectory BuildEnvironment{envDistDirLayout} = distBuildDirectory envDistDirLayout . unitDistDirParams

-- | The directories where the executables of a plan package end up: the
-- store's bin directory, or for an inplace unit one directory per
-- executable under its build directory. Pre-existing packages contribute
-- nothing; their executables are assumed to be on the PATH already.
planPackageExePaths :: BuildEnvironment -> ElaboratedPlanPackage -> [FilePath]
planPackageExePaths env =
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
         in binDirectoryFor env elab <$> executables

-- | The directory that holds one executable of a unit. For an inplace
-- unit the install dirs are meaningless; the executable is where Cabal's
-- build puts it, under the unit's build directory.
binDirectoryFor :: BuildEnvironment -> ElaboratedConfiguredPackage -> FilePath -> FilePath
binDirectoryFor env@BuildEnvironment{envShared, envDistDirLayout} elab exe =
    case elabBuildStyle elab of
        BuildAndInstall -> InstallDirs.bindir (installDirs env elab)
        BuildInplaceOnly{} ->
            distBuildDirectory envDistDirLayout (distDirParams envShared elab) </> "build" </> exe

-- | Where a unit's files go once built: a store directory named by the unit
-- id, or the project's install-dir templates for an inplace unit.
installDirs :: BuildEnvironment -> ElaboratedConfiguredPackage -> InstallDirs.InstallDirs FilePath
installDirs BuildEnvironment{envShared, envStoreDirLayout, envInstallDirTemplates} elab
    | isInplaceBuildStyle (elabBuildStyle elab) =
        -- use the ordinary default install dirs
        ( InstallDirs.absoluteInstallDirs
            (elabPkgSourceId elab)
            (elabUnitId elab)
            (compilerInfo compiler)
            InstallDirs.NoCopyDest
            (pkgConfigPlatform envShared)
            envInstallDirTemplates
        )
            { -- absoluteInstallDirs sets these as 'undefined' but we have
              -- to use them as "Setup.hs configure" args
              InstallDirs.libsubdir = ""
            , InstallDirs.libexecsubdir = ""
            , InstallDirs.datasubdir = ""
            }
    | otherwise =
        -- use special simplified install dirs
        storePackageInstallDirs envStoreDirLayout compiler (elabUnitId elab)
  where
    compiler = pkgConfigCompiler envShared

-- | The install directories of a unit in the store: a directory named by
-- the unit id, with a fixed layout underneath.
storePackageInstallDirs ::
    StoreDirLayout ->
    Compiler ->
    UnitId ->
    InstallDirs.InstallDirs FilePath
storePackageInstallDirs
    StoreDirLayout
        { storePackageDirectory
        , storeDirectory
        }
    compiler
    unitid =
        InstallDirs.InstallDirs
            { InstallDirs.prefix = prefix
            , InstallDirs.bindir = bindir
            , InstallDirs.libdir = libdir
            , InstallDirs.libsubdir = ""
            , -- Note: on macOS, we place libraries into
              --       @store/lib@ to work around the load
              --       command size limit of macOSs mach-o linker.
              --       See also @PackageHash.hashedInstalledPackageIdVeryShort@
              InstallDirs.dynlibdir =
                if buildOS == OSX then store </> "lib" else libdir
            , InstallDirs.bytecodelibdir = libdir
            , InstallDirs.flibdir = libdir
            , InstallDirs.libexecdir = prefix </> "libexec"
            , InstallDirs.libexecsubdir = ""
            , InstallDirs.includedir = libdir </> "include"
            , InstallDirs.datadir = datadir
            , InstallDirs.datasubdir = ""
            , InstallDirs.docdir = docdir
            , InstallDirs.mandir = datadir </> "man"
            , InstallDirs.htmldir = htmldir
            , InstallDirs.haddockdir = htmldir
            , InstallDirs.sysconfdir = prefix </> "etc"
            }
      where
        store = storeDirectory compiler
        prefix = storePackageDirectory compiler unitid
        bindir = prefix </> "bin"
        libdir = prefix </> "lib"
        datadir = prefix </> "share"
        docdir = datadir </> "doc"
        htmldir = docdir </> "html"

-- | The package db stack a unit is configured, built and registered with.
-- A store unit sees the store dbs; an inplace unit sees those plus the
-- project's own db.
packageDBStack :: BuildEnvironment -> ElaboratedConfiguredPackage -> PackageDBStackCWD
packageDBStack BuildEnvironment{envStorePackageDBs, envInplacePackageDB} elab
    | isInplaceBuildStyle (elabBuildStyle elab) = envStorePackageDBs ++ [envInplacePackageDB]
    | otherwise = envStorePackageDBs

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

-- | The environment that makes the data files of the plan's inplace units
-- findable: one @<pkg>_datadir@ variable per inplace unit, pointing into
-- its source directory. Store units need none; their data directory was
-- baked in when they were built.
dataDirsEnvironment :: BuildEnvironment -> ConcreteInstallPlan -> [(String, Maybe FilePath)]
dataDirsEnvironment BuildEnvironment{envDistDirLayout} =
    mapMaybe (InstallPlan.foldPlanPackage (const Nothing) (dataDirEnvVar . unitPlan))
        . InstallPlan.toList
  where
    dataDirEnvVar :: ElaboratedConfiguredPackage -> Maybe (String, Maybe FilePath)
    dataDirEnvVar elab =
        case elabBuildStyle elab of
            BuildAndInstall -> Nothing
            BuildInplaceOnly{} ->
                Just
                    ( pkgPathEnvVar (elabPkgDescription elab) "datadir"
                    , Just dataDirPath
                    )
      where
        srcPath (LocalUnpackedPackage path) = path
        srcPath (RepoTarballPackage _repo _packageId) = unpackedPath
        unpackedPath = distUnpackedSrcDirectory envDistDirLayout (elabPkgSourceId elab)
        rawDataDir = getSymbolicPath $ PD.dataDir (elabPkgDescription elab)
        pkgDir = srcPath (elabPkgSourceLocation elab)
        -- rawDataDir may be absolute, in which case (</>) drops its first
        -- argument.
        dataDirPath
            | null rawDataDir = pkgDir
            | otherwise = pkgDir </> rawDataDir
