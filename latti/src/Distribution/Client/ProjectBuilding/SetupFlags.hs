{-# LANGUAGE DataKinds #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | The flags and arguments of each Setup phase of a unit, rendered from
-- its concrete plan node: what @Setup configure@, @build@, @copy@,
-- @register@ and @test@ are told. The in-library and the external Setup
-- paths take the same flags; the external path filters them for the Cabal
-- version it talks to ("Distribution.Client.SetupCompat").
--
-- cabal-install has these in "Distribution.Client.ProjectPlanning", among
-- the planner; here they read the unit's place in the build environment
-- ('ConcreteUnit'), which the planner does not know.
module Distribution.Client.ProjectBuilding.SetupFlags (
    setupHsCommonFlags,
    setupHsConfigureFlags,
    setupHsConfigureArgs,
    setupHsBuildFlags,
    setupHsBuildArgs,
    setupHsTestFlags,
    setupHsTestArgs,
    setupHsRegisterFlags,
) where

import Distribution.Verbosity (VerbosityLevel (..))
import Distribution.Pretty (prettyShow)

import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..))
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..))
import qualified Distribution.Client.InstallPlan as InstallPlan
import Latti.ConcretePlan
import Latti.Unit (Profile (..), TestSettings (..), Unit, UnitOf (..))
import qualified Latti.Unit as Unit

import Distribution.Package
import qualified Distribution.Simple.InstallDirs as InstallDirs
import Distribution.Simple.Compiler (compilerFlavor, libraryVisibilitySupported)
import Distribution.Simple.Flag (Flag, maybeToFlag, toFlag, pattern Flag)
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Solver.Types.OptionalStanza
import Distribution.Types.ComponentName
import Distribution.Types.GivenComponent
import Distribution.Types.LibraryName
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.PackageVersionConstraint (thisPackageVersionConstraint)
import Distribution.Utils.NubList (toNubList)
import Distribution.Utils.Path
import Distribution.Version (mkVersion)

import qualified Data.Map as Map
import Data.Maybe (mapMaybe)

setupHsCommonFlags ::
    -- | How chatty the tools are: latti's @-vv@ (DESIGN.md §13).
    VerbosityLevel ->
    Maybe (SymbolicPath CWD (Dir Pkg)) ->
    SymbolicPath Pkg (Dir Dist) ->
    [String] ->
    Bool ->
    Cabal.CommonSetupFlags
setupHsCommonFlags toolLevel mbWorkDir builddir targets keepTempFiles =
    Cabal.CommonSetupFlags
        { setupDistPref = toFlag builddir
        , setupVerbosity = toFlag toolLevel
        , setupCabalFilePath = mempty
        , setupWorkingDir = maybeToFlag mbWorkDir
        , setupTargets = targets
        , setupKeepTempFiles = toFlag keepTempFiles
        }

setupHsConfigureFlags ::
    Monad m =>
    -- | How to transform a path which is relative to cabal-install cwd to one which
    -- is relative to the route of the package about to be compiled. The simplest way
    -- to do this is to convert the potentially relative path into an absolute path.
    (FilePath -> m (SymbolicPath Pkg (Dir PkgDB))) ->
    BuildEnvironment ->
    ConcreteInstallPlan ->
    ConcreteUnit ->
    Cabal.CommonSetupFlags ->
    m Cabal.ConfigFlags
setupHsConfigureFlags
    mkSymbolicPath
    BuildEnvironment{envShared = ElaboratedSharedConfig{pkgConfigCompiler}}
    plan
    unit@ConcreteUnit{unitConfigured = elab@Unit{unitProfile = Profile{..}}}
    configCommonFlags = do
        -- explicitly clear, then our package db stack
        -- TODO: [required eventually] have to do this differently for older Cabal versions
        configPackageDBs <-
            (traverse . traverse . traverse)
                mkSymbolicPath
                (Nothing : map Just (unitPackageDBStack unit))
        return Cabal.ConfigFlags{..}
      where
        Cabal.ConfigFlags
            { configVanillaLib
            , configSharedLib
            , configStaticLib
            , configBytecodeLib
            , configDynExe
            , configFullyStaticExe
            , configGHCiLib
            , -- configProfExe -- overridden
            configProfLib
            , configProfShared
            , -- , configProf -- overridden
            configProfDetail
            , configProfLibDetail
            , configCoverage
            , configLibCoverage
            , configRelocatable
            , configOptimization
            , configSplitSections
            , configSplitObjs
            , configStripExes
            , configStripLibs
            , configDebugInfo
            } = LBC.buildOptionsConfigFlags profileBuildOptions
        configProfExe = mempty
        configProf = toFlag $ LBC.withProfExe profileBuildOptions

        configInstantiateWith = Map.toList (Unit.backpackInstantiation (unitBackpack elab))

        configDeterministic = mempty -- doesn't matter, configIPID/configCID overridese
        configIPID = case unitScope elab of
            Unit.WholePackage _ -> toFlag (prettyShow (unitComponentId elab))
            Unit.OneComponent _ -> mempty
        configCID = case unitScope elab of
            Unit.WholePackage _ -> mempty
            Unit.OneComponent _ -> toFlag (unitComponentId elab)

        configProgramPaths = Map.toList (unitProgramPaths unit)
        configProgramArgs = Map.toList profileProgramArgs
        configProgramPathExtra = toNubList profileProgramPathExtra
        configHcFlavor = toFlag (compilerFlavor pkgConfigCompiler)
        configHcPath = mempty -- we use configProgramPaths instead
        configHcPkg = mempty -- we use configProgramPaths instead
        configDumpBuildInfo = toFlag profileDumpBuildInfo

        configConfigurationsFlags = unitFlags elab
        configConfigureArgs = profileConfigureArgs
        configExtraLibDirs = fmap makeSymbolicPath profileExtraLibDirs
        configExtraLibDirsStatic = fmap makeSymbolicPath profileExtraLibDirsStatic
        configExtraFrameworkDirs = fmap makeSymbolicPath profileExtraFrameworkDirs
        configExtraIncludeDirs = fmap makeSymbolicPath profileExtraIncludeDirs
        configProgPrefix = maybe (Flag (InstallDirs.toPathTemplate "")) toFlag profileProgPrefix
        configProgSuffix = maybe (Flag (InstallDirs.toPathTemplate "")) toFlag profileProgSuffix

        configInstallDirs =
            fmap
                (toFlag . InstallDirs.toPathTemplate)
                (unitInstallDirs unit)

        -- we only use configDependencies, unless we're talking to an old Cabal
        -- in which case we use configConstraints
        -- NB: This does NOT use InstallPlan.depends, which includes executable
        -- dependencies which should NOT be fed in here (also you don't have
        -- enough info anyway)
        --
        configDependencies = map cidToGivenComponent (unitLibraries elab)

        -- Promised dependencies exist for the multi-repl, which latti does
        -- not have: every dependency is built before its dependents.
        configPromisedDependencies = []

        configConstraints =
            case unitScope elab of
                Unit.WholePackage _ ->
                    [ thisPackageVersionConstraint srcid
                    | ConfiguredId srcid _ _uid <- unitLibraries elab
                    ]
                Unit.OneComponent _ -> []

        configTests = case unitScope elab of
            Unit.WholePackage parts -> toFlag (TestStanzas `optStanzaSetMember` Unit.partStanzas parts)
            Unit.OneComponent _ -> mempty
        configBenchmarks = case unitScope elab of
            Unit.WholePackage parts -> toFlag (BenchStanzas `optStanzaSetMember` Unit.partStanzas parts)
            Unit.OneComponent _ -> mempty

        configExactConfiguration = toFlag True
        configFlagError = mempty -- TODO: [research required] appears not to be implemented
        configScratchDir = mempty -- never use
        configUserInstall = mempty -- don't rely on defaults
        configPrograms_ = mempty -- never use, shouldn't exist
        configUseResponseFiles = mempty
        configAllowDependingOnPrivateLibs = Flag $ not $ libraryVisibilitySupported pkgConfigCompiler
        configIgnoreBuildTools = mempty

        cidToGivenComponent :: ConfiguredId -> GivenComponent
        cidToGivenComponent (ConfiguredId srcid mb_cn cid) = GivenComponent (packageName srcid) ln cid
          where
            ln = case mb_cn of
                Just (CLibName lname) -> lname
                Just _ -> error "non-library dependency"
                Nothing -> LMainLibName

        configCoverageFor = determineCoverageFor elab plan

setupHsConfigureArgs ::
    Unit ->
    [String]
setupHsConfigureArgs unit = case unitScope unit of
    Unit.WholePackage _ -> []
    Unit.OneComponent cname -> [Unit.showTarget (packageId unit) cname]

setupHsBuildFlags ::
    Cabal.CommonSetupFlags ->
    Cabal.BuildFlags
setupHsBuildFlags common =
    Cabal.BuildFlags
        { buildCommonFlags = common
        , buildProgramPaths = mempty -- unused, set at configure time
        , buildProgramArgs = mempty -- unused, set at configure time
        , buildNumJobs = mempty -- TODO: [nice to have] sometimes want to use toFlag (Just numBuildJobs),
        , -- latti parallelises over packages, not within a Setup build: no
          -- GHC job semaphore is shared with the Setup script.
          buildUseSemaphore = mempty
        }

setupHsBuildArgs :: Unit -> [String]
setupHsBuildArgs unit = case unitScope unit of
    Unit.WholePackage _
        -- Fix for #3335, don't pass build arguments if it's not supported
        | unitCabalVersion unit >= mkVersion [1, 17] ->
            map (Unit.showTarget (packageId unit)) (Unit.buildTargets (unitTargets unit))
        | otherwise -> []
    Unit.OneComponent _ -> []

setupHsTestFlags ::
    Unit ->
    Cabal.CommonSetupFlags ->
    Cabal.TestFlags
setupHsTestFlags Unit{unitProfile = Profile{profileTests = TestSettings{..}}} common =
    Cabal.TestFlags
        { testCommonFlags = common
        , testMachineLog = maybeToFlag testsMachineLog
        , testHumanLog = maybeToFlag testsHumanLog
        , testShowDetails = maybe (Flag Cabal.Always) toFlag testsShowDetails
        , testKeepTix = toFlag testsKeepTix
        , testWrapper = maybeToFlag testsWrapper
        , testFailWhenNoTestSuites = toFlag testsFailWhenNone
        , testOptions = testsOptions
        }

setupHsTestArgs :: Unit -> [String]
-- TODO: Does the issue #3335 affects test as well
setupHsTestArgs unit =
    [prettyShow n | CTestName n <- Unit.testTargets (unitTargets unit)]


setupHsRegisterFlags ::
    Unit ->
    Cabal.CommonSetupFlags ->
    FilePath ->
    Cabal.RegisterFlags
setupHsRegisterFlags
    _elab
    common
    pkgConfFile =
        Cabal.RegisterFlags
            { registerCommonFlags = common
            , regPackageDB = mempty -- misfeature
            , regGenScript = mempty -- never use
            , regGenPkgConf = toFlag (Just (makeSymbolicPath pkgConfFile))
            , regInPlace = toFlag True
            , regPrintId = mempty -- never use
            }

--------------------------------------------------------------------------------
-- Configure --coverage-for flags

-- The list of non-pre-existing libraries without module holes, i.e. the
-- main library and sub-libraries components of all the local packages in
-- the project that are dependencies of the components being built and that do
-- not require instantiations or are instantiations.
determineCoverageFor ::
    -- | The package or component being configured
    Unit ->
    ConcreteInstallPlan ->
    Flag [UnitId]
determineCoverageFor configuredPkg plan =
    Flag
        $ mapMaybe
            ( \case
                InstallPlan.Installed unit
                    | shouldCoverPkg (unitConfigured unit) -> Just $ installedUnitId unit
                InstallPlan.Configured unit
                    | shouldCoverPkg (unitConfigured unit) -> Just $ installedUnitId unit
                _ -> Nothing
            )
        $ InstallPlan.toList plan
  where
    libDeps = unitLibraries configuredPkg
    shouldCoverPkg unit =
        unitWorkspace unit
            && not (Unit.backpackOpen (unitBackpack unit))
            -- TODO(#9493): We can only cover libraries in the same package
            -- as the testsuite
            && packageId configuredPkg == packageId unit
            -- Libraries only! We don't cover testsuite modules, so we never need
            -- the paths to their mix dirs. Furthermore, we do not install testsuites...
            && (case Unit.unitMainComponent unit of CLibName{} -> True; CNotLibName{} -> False)
            -- We only want coverage for libraries which are dependencies of the given one
            && packageId unit `elem` map confSrcId libDeps
