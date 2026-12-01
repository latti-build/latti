{-# LANGUAGE DataKinds #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | The analysis of a unit: what its dependents may know about it, and
-- what its own build phases need to know, both as functions of the
-- concrete plan and the build environment. Nothing here runs a program
-- or reads a file; DESIGN.md §8, "Analysis yields a provider; there is
-- no configure step".
--
-- A unit's 'Provider' is the registration records of its libraries, the
-- content of the ghc-pkg entries it will register, computed before it is
-- built: for a unit the plan builds, from its node and its install
-- directories; for a pre-existing unit, the record the planner read from
-- the package db before solving. A dependent cannot tell the two apart.
-- The one field that is not known before the build, the ABI hash, is
-- left empty, and nothing reads it: GHC takes ABI hashes from interface
-- files.
--
-- A unit's 'LocalBuildInfo' is what its actions, its registration and its
-- test runs are computed from ("Latti.Export",
-- "Latti.Analysis.Component"). cabal-install obtains it by
-- flattening the plan node into @Setup configure@ flags and having Cabal
-- parse them back, re-deriving the dependencies, the component graph and
-- the install directories against an index read from @ghc-pkg@. Here it
-- is a projection, 'localBuildInfo': the plan node, the unit's place on
-- this machine, and the providers of its dependencies, assembled into the
-- record. The component graph is built by Cabal's Backpack
-- configure ('configureComponentLocalBuildInfos'), which is the planner's
-- own linking code applied once more; it is pure.
--
-- The providers of a plan are computed lazily, each from those of its
-- dependencies, so forcing one unit's analysis forces exactly what it
-- depends on.
module Latti.Provider (
    -- * Providers
    Provider (..),
    Providers,
    providers,
    dependencyIndex,

    -- * The projection
    localBuildInfo,
    unitBuildOptions,
    unitDistDirectory,
    unitRecords,
) where

import Distribution.Verbosity (VerbosityLevel (..))
import Distribution.Client.InstallPlan (GenericPlanPackage (..))
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectBuilding.SetupFlags (setupHsCommonFlags, setupHsConfigureArgs, setupHsConfigureFlags)
import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..))
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..))
import Latti.ConcretePlan
import Latti.Unit (Unit (..))
import qualified Latti.Unit as Unit

import Distribution.Backpack.Configure (configureComponentLocalBuildInfos)
import Latti.ComponentGraph (packageComponentGraph, renderComponentCycle)
import Distribution.Backpack.PreExistingComponent (ipiToPreExistingComponent)
import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.Package
import Distribution.PackageDescription
import Distribution.Pretty (pretty, prettyShow)
import Distribution.Simple.Compiler
import Distribution.Simple.Configure (
    addExtraIncludeLibDirsFromConfigFlags,
    adjustBuildOptions,
    buildOptionsAdjustmentWarnings,
    unsupportedForeignLibs,
 )
import Distribution.Simple.Errors (CabalException (..), exceptionMessage)
import Distribution.Simple.Flag (Flag, toFlag)
import qualified Distribution.Simple.InstallDirs as InstallDirs
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.Program.Db (ProgramDb)
import Distribution.Simple.Register (unitInstalledPackageInfo)
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Simple.Utils (ordNub)
import Distribution.Solver.Types.OptionalStanza
import Distribution.System (OS (..), Platform (..))
import Distribution.Types.ComponentRequestedSpec
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Utils.Graph (IsNode (..))
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.LogProgress
import Distribution.Utils.Path
import Latti.Logger (Logger, nullLogger)

import Control.Monad (unless, when)
import Data.Foldable (traverse_)
import Data.Functor.Identity (runIdentity)
import Data.Map (Map)
import qualified Data.Text as T
import qualified Data.Map as Map
import Data.Maybe (mapMaybe)
import Data.Traversable (for)
import System.FilePath (makeRelative, normalise)
import Text.PrettyPrint (Doc, nest, text, ($$), (<+>))

--------------------------------------------------------------------------------
-- Providers

-- | What the dependents of a unit may know about it: the registration
-- record of each library it registers. A unit without a library has none.
newtype Provider = Provider
    { providerRecords :: [InstalledPackageInfo]
    }

-- | The provider of every unit of a plan, or why it could not be analysed.
type Providers = Map UnitId (Either Doc Provider)

-- | Analyse a plan. The map is lazy in its values: a unit's provider is
-- computed when first needed, from the providers of its dependencies.
providers :: BuildEnvironment -> ConcreteInstallPlan -> Providers
providers env plan = provs
  where
    provs =
        Map.fromList
            [ (nodeKey node, provider node)
            | node <- InstallPlan.toList plan
            ]

    provider :: ConcretePlanPackage -> Either Doc Provider
    provider (PreExisting ipi) = Right (Provider [ipi])
    provider (Configured unit) = unitProvider unit
    provider (Installed unit) = unitProvider unit

    unitProvider :: ConcreteUnit -> Either Doc Provider
    unitProvider unit = do
        index <- dependencyIndex provs plan unit
        -- The records do not depend on the programs or the logger;
        -- the environment's programs stand in.
        lbi <-
            snd . runLogProgressPure $
                localBuildInfo nullLogger Normal env plan index unit srcdir builddir (envPrograms env) False
        return (Provider (unitRecords srcdir lbi))
      where
        (srcdir, builddir) = analysisDirectories unit

-- | The directories 'localBuildInfo' is given: the unit's source
-- directory and its build directory relative to it, which is how the
-- build phases refer to it.
analysisDirectories :: ConcreteUnit -> (SymbolicPath CWD (Dir Pkg), SymbolicPath Pkg (Dir Dist))
analysisDirectories unit = (makeSymbolicPath (unitSourceDirectory unit), unitDistDirectory unit)

-- | A unit's build directory relative to its source directory.
unitDistDirectory :: ConcreteUnit -> SymbolicPath Pkg (Dir Dist)
unitDistDirectory unit =
    makeSymbolicPath (makeRelative (normalise (unitSourceDirectory unit)) (unitBuildDirectory unit))

-- | The registration records of a unit's libraries, from its
-- 'LocalBuildInfo': 'unitInstalledPackageInfo' for each, with absolute
-- paths. The register phase writes them (relocated) into the unit's db;
-- the index a dependent is compiled against holds them as they are.
unitRecords ::
    SymbolicPath CWD (Dir Pkg) ->
    LocalBuildInfo ->
    [InstalledPackageInfo]
unitRecords srcdir lbi =
    [ unitInstalledPackageInfo (AbsolutePath (makeSymbolicPath (getSymbolicPath srcdir))) pkg lib lbi clbi
    | clbi@LibComponentLocalBuildInfo{} <- Graph.toList (componentGraph lbi)
    , CLib lib <- [getComponent pkg (componentLocalName clbi)]
    ]
  where
    pkg = localPkgDescr lbi

-- | The installed package index a unit is configured against: the records
-- of every unit in the dependency closure of its plan node, and nothing
-- else. cabal-install reads the whole package db stack from @ghc-pkg@
-- here, then lets Cabal cut it down to this closure.
dependencyIndex :: Providers -> ConcreteInstallPlan -> ConcreteUnit -> Either Doc InstalledPackageIndex
dependencyIndex provs plan unit =
    PackageIndex.fromList . concat
        <$> traverse recordsOf (InstallPlan.dependencyClosure plan (nodeNeighbors unit))
  where
    recordsOf :: ConcretePlanPackage -> Either Doc [InstalledPackageInfo]
    recordsOf node =
        case Map.lookup (nodeKey node) provs of
            Just (Right p) -> Right (providerRecords p)
            Just (Left err) ->
                Left $
                    text "The dependency"
                        <+> pretty (nodeKey node)
                        <+> text "of"
                        <+> pretty (nodeKey unit)
                        <+> text "could not be analysed:"
                        $$ nest 2 err
            Nothing ->
                Left $
                    text "The dependency"
                        <+> pretty (nodeKey node)
                        <+> text "of"
                        <+> pretty (nodeKey unit)
                        <+> text "is not in the plan."

--------------------------------------------------------------------------------
-- The projection

-- | A unit's 'LocalBuildInfo', from its plan node and its place on this
-- machine. It takes what Cabal's @configure@ took from the command line
-- and from the machine: the directories the build runs in, the programs
-- the unit builds with (found by the builder, see
-- 'Distribution.Client.ProjectBuilding.UnpackedPackage'), and whether to
-- keep temporary files. Everything else is the plan's. It fails, in
-- 'LogProgress', where Cabal's configure would have: a dependency that
-- is not in the index, a language, extension or foreign library the
-- compiler does not support, a component graph that does not link.
localBuildInfo ::
    Logger ->
    -- | How chatty the tools are, for the configure flags on the record.
    VerbosityLevel ->
    BuildEnvironment ->
    ConcreteInstallPlan ->
    -- | The unit's dependency closure, 'dependencyIndex'.
    InstalledPackageIndex ->
    ConcreteUnit ->
    -- | The directory the unit is built in.
    SymbolicPath CWD (Dir Pkg) ->
    -- | Its build directory, relative to that.
    SymbolicPath Pkg (Dir Dist) ->
    -- | Its programs.
    ProgramDb ->
    -- | Keep temporary files.
    Bool ->
    LogProgress LocalBuildInfo
localBuildInfo
    logger
    toolLevel
    env@BuildEnvironment
        { envShared =
            ElaboratedSharedConfig
                { pkgConfigCompiler = compiler
                , pkgConfigPlatform = platform
                }
        , envPkgConfigBuildInfo
        }
    plan
    index
    unit@ConcreteUnit{unitConfigured = elab, unitInstallDirs, unitPackageDBStack}
    srcdir
    builddir
    progdb
    keepTempFiles = do
        -- The description, with the project configuration's extra include
        -- and library directories and what pkg-config says about the
        -- components' pkgconfig-depends.
        pkgDescr <-
            withPkgConfigBuildInfo envPkgConfigBuildInfo $
                addExtraIncludeLibDirsFromConfigFlags (unitDescription elab) configFlags

        -- The build options, less what the compiler cannot do.
        let buildOptions = unitBuildOptions env progdb unit
        traverse_
            (warnProgress . text)
            (buildOptionsAdjustmentWarnings compiler (Unit.profileBuildOptions (unitProfile elab)) buildOptions)

        checkPackage compiler platform pkgDescr enabledSpec buildOptions

        -- The library dependencies, as the records their units provide.
        externalDeps <- for (unitLibraries elab) $ \(ConfiguredId srcid _ cid) ->
            case PackageIndex.lookupComponentId index cid of
                Just ipi -> return (ipiToPreExistingComponent ipi)
                Nothing ->
                    dieProgress $
                        text "The dependency"
                            <+> pretty srcid
                            <+> text "of"
                            <+> pretty (packageId elab)
                            <+> text "has no registration record for"
                            <+> pretty cid

        -- The component graph: Cabal's Backpack configure, which the
        -- planner ran to find the unit's identity, run once more to
        -- produce the per-component build information the build phases
        -- consume. The identity it computes is forced to the planner's
        -- through the ipid and cid flags, as cabal-install forced it
        -- through the command line.
        components <-
            either
                (dieProgress . text . T.unpack . renderComponentCycle (packageId elab))
                return
                (packageComponentGraph enabledSpec (unitModel elab))
        (clbis, packageDependsIndex) <-
            configureComponentLocalBuildInfos
                logger
                (unitModel elab)
                useExternalInternalDeps
                components
                False -- deterministic: the ids are given
                ipidFlag
                cidFlag
                pkgDescr
                (externalDeps, [])
                (unitFlags elab)
                (Map.toList (Unit.backpackInstantiation (unitBackpack elab)))
                index
                compiler

        let pbd =
                LBC.PackageBuildDescr
                    { LBC.configFlags = configFlags
                    , LBC.flagAssignment = unitFlags elab
                    , LBC.componentEnabledSpec = enabledSpec
                    , LBC.compiler = compiler
                    , LBC.hostPlatform = platform
                    , LBC.pkgDescrFile = Nothing
                    , LBC.localPkgDescr = pkgDescr
                    , LBC.installDirTemplates = fmap InstallDirs.toPathTemplate unitInstallDirs
                    , LBC.withPackageDB = map (fmap makeSymbolicPath) unitPackageDBStack
                    , -- For a whole-package unit, coverage of its test suites
                      -- includes its libraries; a per-component unit is told
                      -- which libraries through the coverage-for flag.
                      LBC.extraCoverageFor =
                        case enabledSpec of
                            ComponentRequestedSpec{} ->
                                [componentUnitId clbi | clbi@LibComponentLocalBuildInfo{} <- clbis]
                            OneComponentRequestedSpec{} -> []
                    }
            cbd =
                LBC.ComponentBuildDescr
                    { LBC.componentGraph = Graph.fromDistinctList clbis
                    , LBC.componentNameMap =
                        foldl'
                            (\m clbi -> Map.insertWith (++) (componentLocalName clbi) [clbi] m)
                            Map.empty
                            clbis
                    , LBC.promisedPkgs = Map.empty
                    , LBC.installedPkgs = packageDependsIndex
                    }
            lbc =
                LBC.LocalBuildConfig
                    { LBC.extraConfigArgs = configureArgs
                    , LBC.withPrograms = progdb
                    , LBC.withBuildOptions = buildOptions
                    }
        return
            NewLocalBuildInfo
                { localBuildDescr =
                    LBC.LocalBuildDescr
                        { LBC.packageBuildDescr = pbd
                        , LBC.componentBuildDescr = cbd
                        }
                , localBuildConfig = lbc
                }
      where
        -- The build phases read some of their settings from the configure
        -- flags Cabal keeps on the record, so the record carries them:
        -- the same flags a Setup executable would be given.
        configFlags :: Cabal.ConfigFlags
        configFlags =
            runIdentity $
                setupHsConfigureFlags
                    (pure . makeSymbolicPath)
                    env
                    plan
                    unit
                    (setupHsCommonFlags toolLevel (Just srcdir) builddir configureArgs keepTempFiles)

        configureArgs :: [String]
        configureArgs = setupHsConfigureArgs elab

        enabledSpec :: ComponentRequestedSpec
        enabledSpec =
            case unitScope elab of
                Unit.OneComponent cname -> OneComponentRequestedSpec cname
                Unit.WholePackage parts ->
                    ComponentRequestedSpec
                        { testsRequested = TestStanzas `optStanzaSetMember` Unit.partStanzas parts
                        , benchmarksRequested = BenchStanzas `optStanzaSetMember` Unit.partStanzas parts
                        }

        useExternalInternalDeps :: Bool
        useExternalInternalDeps =
            case enabledSpec of
                OneComponentRequestedSpec{} -> True
                ComponentRequestedSpec{} -> False

        ipidFlag :: Flag String
        cidFlag :: Flag ComponentId
        (ipidFlag, cidFlag) =
            case unitScope elab of
                Unit.WholePackage _ -> (toFlag (prettyShow (unitComponentId elab)), mempty)
                Unit.OneComponent _ -> (mempty, toFlag (unitComponentId elab))

-- | A unit's build options: the plan's, less what the compiler cannot
-- do with these programs.
unitBuildOptions :: BuildEnvironment -> ProgramDb -> ConcreteUnit -> LBC.BuildOptions
unitBuildOptions env progdb unit =
    adjustBuildOptions (pkgConfigCompiler (envShared env)) progdb (Unit.profileBuildOptions (unitProfile (unitConfigured unit)))

-- | Add what pkg-config said about each component's @pkgconfig-depends@
-- to its build info, as Cabal's configure does by running pkg-config
-- there. Cabal does not do this for foreign libraries; neither does this.
withPkgConfigBuildInfo :: Map [PkgconfigName] BuildInfo -> PackageDescription -> LogProgress PackageDescription
withPkgConfigBuildInfo table pkg = do
    lib' <- traverse (onBuildInfo libBuildInfo (\l bi -> l{libBuildInfo = bi})) (library pkg)
    libs' <- traverse (onBuildInfo libBuildInfo (\l bi -> l{libBuildInfo = bi})) (subLibraries pkg)
    exes' <- traverse (onBuildInfo buildInfo (\e bi -> e{buildInfo = bi})) (executables pkg)
    tests' <- traverse (onBuildInfo testBuildInfo (\t bi -> t{testBuildInfo = bi})) (testSuites pkg)
    benches' <- traverse (onBuildInfo benchmarkBuildInfo (\b bi -> b{benchmarkBuildInfo = bi})) (benchmarks pkg)
    return
        pkg
            { library = lib'
            , subLibraries = libs'
            , executables = exes'
            , testSuites = tests'
            , benchmarks = benches'
            }
  where
    onBuildInfo :: (a -> BuildInfo) -> (a -> BuildInfo -> a) -> a -> LogProgress a
    onBuildInfo get set comp = set comp <$> addPkgConfig (get comp)

    addPkgConfig :: BuildInfo -> LogProgress BuildInfo
    addPkgConfig bi
        | null key = return bi
        | Just extra <- Map.lookup key table = return (bi <> extra)
        | otherwise =
            dieProgress $
                text "pkg-config was not asked about"
                    <+> text (unwords (map prettyShow key))
                    <+> text "when the build environment was made."
      where
        key = pkgConfigKey bi

-- | What Cabal's configure checks after resolving the package, before
-- building its components: the compiler supports what the package uses.
checkPackage ::
    Compiler ->
    Platform ->
    PackageDescription ->
    ComponentRequestedSpec ->
    LBC.BuildOptions ->
    LogProgress ()
checkPackage comp platform@(Platform _ os) pkg enabled opts = do
    unless
        ( renamingPackageFlagsSupported comp
            || all
                (all (isDefaultIncludeRenaming . mixinIncludeRenaming) . mixins)
                (enabledBuildInfos pkg enabled)
        )
        $ failWith CompilerDoesn'tSupportThinning
    when
        ( any (not . null . reexportedModules) (allLibraries pkg)
            && not (reexportedModulesSupported comp)
        )
        $ failWith CompilerDoesn'tSupportReexports
    when
        ( any (not . null . signatures) (allLibraries pkg)
            && not (backpackSupported comp)
        )
        $ failWith CompilerDoesn'tSupportBackpack

    let langs = unsupportedLanguages comp (ordNub (mapMaybe defaultLanguage (enabledBuildInfos pkg enabled)))
    unless (null langs) $
        failWith (UnsupportedLanguages (packageId pkg) (compilerId comp) (map prettyShow langs))
    let exts = unsupportedExtensions comp (ordNub (concatMap allExtensions (enabledBuildInfos pkg enabled)))
    unless (null exts) $
        failWith (UnsupportedLanguageExtension (packageId pkg) (compilerId comp) (map prettyShow exts))
    let flibs = unsupportedForeignLibs comp platform [flib | CFLib flib <- enabledComponents pkg enabled]
    unless (null flibs) $
        failWith (CantFindForeignLibraries flibs)

    when (LBC.withDynExe opts && os == Windows) $
        failWith (NoOSSupport os "shared executables")
    when (LBC.relocatable opts) $
        dieProgress (text "Relocatable builds are not supported.")
  where
    failWith :: CabalException -> LogProgress a
    failWith = dieProgress . text . exceptionMessage
