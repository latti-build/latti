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
-- From cabal-install's "Distribution.Client.ProjectPlanning", where these
-- lived among the planner; they read the unit's place in the build
-- environment ('ConcreteUnit'), which the planner does not know.
module Distribution.Client.ProjectBuilding.SetupFlags (
    setupHsCommonFlags,
    setupHsConfigureFlags,
    setupHsConfigureArgs,
    setupHsBuildFlags,
    setupHsBuildArgs,
    setupHsTestFlags,
    setupHsTestArgs,
    setupHsCopyFlags,
    setupHsRegisterFlags,
) where

import Distribution.Verbosity (VerbosityLevel (..))
import Distribution.Pretty (prettyShow)

import Distribution.Client.ProjectPlanning (elabPackageHashInputs)
import Distribution.Client.ProjectPlanning.Types
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..))
import Distribution.Client.PackageHash (hashedInstalledPackageId)
import qualified Distribution.Client.InstallPlan as InstallPlan
import Latti.ConcretePlan

import Distribution.Backpack.ModuleShape (ModuleShape (..))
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

import Control.Exception (assert)
import qualified Data.Map as Map
import Data.Maybe (fromMaybe, mapMaybe)
import qualified Data.Set as Set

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
    BuildEnvironment{envShared = sharedConfig@ElaboratedSharedConfig{pkgConfigCompiler}}
    plan
    unit@ConcreteUnit
        { unitPlan =
            elab@ElaboratedConfiguredPackage
                { elabPackage = SolvedPackage{..}
                , elabConfiguration = PackageConfiguration{..}
                , ..
                }
        }
    configCommonFlags = do
        -- explicitly clear, then our package db stack
        -- TODO: [required eventually] have to do this differently for older Cabal versions
        configPackageDBs <-
            (traverse . traverse . traverse)
                mkSymbolicPath
                (Nothing : map Just (unitPackageDBStack unit))
        return $
            sanityCheckElaboratedConfiguredPackage
                sharedConfig
                elab
                Cabal.ConfigFlags{..}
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
            } = LBC.buildOptionsConfigFlags cfgBuildOptions
        configProfExe = mempty
        configProf = toFlag $ LBC.withProfExe cfgBuildOptions

        configInstantiateWith = Map.toList elabInstantiatedWith

        configDeterministic = mempty -- doesn't matter, configIPID/configCID overridese
        configIPID = case elabPkgOrComp of
            ElabPackage _ -> toFlag (prettyShow elabComponentId)
            ElabComponent _ -> mempty
        configCID = case elabPkgOrComp of
            ElabPackage _ -> mempty
            ElabComponent _ -> toFlag elabComponentId

        configProgramPaths = Map.toList (unitProgramPaths unit)
        configProgramArgs = Map.toList cfgProgramArgs
        configProgramPathExtra = toNubList cfgProgramPathExtra
        configHcFlavor = toFlag (compilerFlavor pkgConfigCompiler)
        configHcPath = mempty -- we use configProgramPaths instead
        configHcPkg = mempty -- we use configProgramPaths instead
        configDumpBuildInfo = toFlag cfgDumpBuildInfo

        configConfigurationsFlags = solvedFlagAssignment
        configConfigureArgs = cfgConfigureScriptArgs
        configExtraLibDirs = fmap makeSymbolicPath cfgExtraLibDirs
        configExtraLibDirsStatic = fmap makeSymbolicPath cfgExtraLibDirsStatic
        configExtraFrameworkDirs = fmap makeSymbolicPath cfgExtraFrameworkDirs
        configExtraIncludeDirs = fmap makeSymbolicPath cfgExtraIncludeDirs
        configProgPrefix = maybe (Flag (InstallDirs.toPathTemplate "")) toFlag cfgProgPrefix
        configProgSuffix = maybe (Flag (InstallDirs.toPathTemplate "")) toFlag cfgProgSuffix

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
        configDependencies = map cidToGivenComponent (elabLibDependencies elab)

        -- Promised dependencies exist for the multi-repl, which latti does
        -- not have: every dependency is built before its dependents.
        configPromisedDependencies = []

        configConstraints =
            case elabPkgOrComp of
                ElabPackage _ ->
                    [ thisPackageVersionConstraint srcid
                    | ConfiguredId srcid _ _uid <- elabLibDependencies elab
                    ]
                ElabComponent _ -> []

        configTests = case elabPkgOrComp of
            ElabPackage _ -> toFlag (TestStanzas `optStanzaSetMember` elabStanzasEnabled elab)
            ElabComponent _ -> mempty
        configBenchmarks = case elabPkgOrComp of
            ElabPackage _ -> toFlag (BenchStanzas `optStanzaSetMember` elabStanzasEnabled elab)
            ElabComponent _ -> mempty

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
    ElaboratedConfiguredPackage ->
    [String]
setupHsConfigureArgs (ElaboratedConfiguredPackage{elabPkgOrComp = ElabPackage _}) = []
setupHsConfigureArgs elab@(ElaboratedConfiguredPackage{elabPkgOrComp = ElabComponent comp}) =
    [showComponentTarget (packageId elab) (ComponentTarget cname WholeComponent)]
  where
    cname =
        fromMaybe
            (error "setupHsConfigureArgs: trying to configure setup")
            (compComponentName comp)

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

setupHsBuildArgs :: ElaboratedConfiguredPackage -> [String]
setupHsBuildArgs elab@(ElaboratedConfiguredPackage{elabPkgOrComp = ElabPackage _})
    -- Fix for #3335, don't pass build arguments if it's not supported
    | elabSetupScriptCliVersion elab >= mkVersion [1, 17] =
        map (showComponentTarget (packageId elab)) (elabBuildTargets elab)
    | otherwise =
        []
setupHsBuildArgs (ElaboratedConfiguredPackage{elabPkgOrComp = ElabComponent _}) =
    []

setupHsTestFlags ::
    ElaboratedConfiguredPackage ->
    Cabal.CommonSetupFlags ->
    Cabal.TestFlags
setupHsTestFlags ElaboratedConfiguredPackage{elabConfiguration = PackageConfiguration{..}} common =
    Cabal.TestFlags
        { testCommonFlags = common
        , testMachineLog = maybeToFlag cfgTestMachineLog
        , testHumanLog = maybeToFlag cfgTestHumanLog
        , testShowDetails = maybe (Flag Cabal.Always) toFlag cfgTestShowDetails
        , testKeepTix = toFlag cfgTestKeepTix
        , testWrapper = maybeToFlag cfgTestWrapper
        , testFailWhenNoTestSuites = toFlag cfgTestFailWhenNoTestSuites
        , testOptions = cfgTestTestOptions
        }

setupHsTestArgs :: ElaboratedConfiguredPackage -> [String]
-- TODO: Does the issue #3335 affects test as well
setupHsTestArgs elab =
    mapMaybe (showTestComponentTarget (packageId elab)) (elabTestTargets elab)

setupHsCopyFlags ::
    Cabal.CommonSetupFlags ->
    FilePath ->
    Cabal.CopyFlags
setupHsCopyFlags common destdir =
    Cabal.CopyFlags
        { copyCommonFlags = common
        , copyDest = toFlag (InstallDirs.CopyTo destdir)
        }

setupHsRegisterFlags ::
    ElaboratedConfiguredPackage ->
    Cabal.CommonSetupFlags ->
    FilePath ->
    Cabal.RegisterFlags
setupHsRegisterFlags
    ElaboratedConfiguredPackage{..}
    common
    pkgConfFile =
        Cabal.RegisterFlags
            { registerCommonFlags = common
            , regPackageDB = mempty -- misfeature
            , regGenScript = mempty -- never use
            , regGenPkgConf = toFlag (Just (makeSymbolicPath pkgConfFile))
            , regInPlace = case elabBuildStyle of
                BuildInplaceOnly{} -> toFlag True
                BuildAndInstall -> toFlag False
            , regPrintId = mempty -- never use
            }

--------------------------------------------------------------------------------
-- Sanity checks

-- | Check that an 'ElaboratedConfiguredPackage' actually makes
-- sense under some 'ElaboratedSharedConfig'.
sanityCheckElaboratedConfiguredPackage ::
    ElaboratedSharedConfig ->
    ElaboratedConfiguredPackage ->
    a ->
    a
sanityCheckElaboratedConfiguredPackage
    sharedConfig
    elab =
        ( case elabPkgOrComp elab of
            ElabPackage pkg -> sanityCheckElaboratedPackage elab pkg
            ElabComponent comp -> sanityCheckElaboratedComponent elab comp
        )
            -- The assertion below fails occasionally for unknown reason
            -- so it was muted until we figure it out, otherwise it severely
            -- hinders our ability to share and test development builds of cabal-install.
            -- Tracking issue: https://github.com/haskell/cabal/issues/6006
            --
            -- either a package is being built inplace, or the
            -- 'installedPackageId' we assigned is consistent with
            -- the 'hashedInstalledPackageId' we would compute from
            -- the elaborated configured package
            . assert
                ( isInplaceBuildStyle (elabBuildStyle elab)
                    || elabComponentId elab
                        == hashedInstalledPackageId
                            (elabPackageHashInputs sharedConfig elab)
                )
            -- the stanzas explicitly disabled should not be available
            . assert
                ( optStanzaSetNull $
                    optStanzaKeysFilteredByValue (maybe False not) (elabStanzasRequested elab)
                        `optStanzaSetIntersection` elabStanzasAvailable elab
                )
            -- either a package is built inplace, or we are not attempting to
            -- build any test suites or benchmarks (we never build these
            -- for remote packages!)
            . assert
                ( isInplaceBuildStyle (elabBuildStyle elab)
                    || optStanzaSetNull (elabStanzasAvailable elab)
                )

sanityCheckElaboratedComponent ::
    ElaboratedConfiguredPackage ->
    ElaboratedComponent ->
    a ->
    a
sanityCheckElaboratedComponent
    elab
    ElaboratedComponent{..} =
        -- Should not be building bench or test if not inplace.
        assert
            ( isInplaceBuildStyle (elabBuildStyle elab)
                || case compComponentName of
                    Nothing -> True
                    Just (CLibName _) -> True
                    Just (CExeName _) -> True
                    -- This is interesting: there's no way to declare a dependency
                    -- on a foreign library at the moment, but you may still want
                    -- to install these to the store
                    Just (CFLibName _) -> True
                    Just (CBenchName _) -> False
                    Just (CTestName _) -> False
            )

sanityCheckElaboratedPackage ::
    ElaboratedConfiguredPackage ->
    ElaboratedPackage ->
    a ->
    a
sanityCheckElaboratedPackage
    elab
    ElaboratedPackage{} =
        -- we should only have enabled stanzas that actually can be built
        -- (according to the solver)
        assert (elabStanzasEnabled elab `optStanzaSetIsSubset` elabStanzasAvailable elab)
            -- the stanzas that the user explicitly requested should be
            -- enabled (by the previous test, they are also available)
            . assert
                ( optStanzaKeysFilteredByValue (fromMaybe False) (elabStanzasRequested elab)
                    `optStanzaSetIsSubset` elabStanzasEnabled elab
                )

--------------------------------------------------------------------------------
-- Configure --coverage-for flags

-- The list of non-pre-existing libraries without module holes, i.e. the
-- main library and sub-libraries components of all the local packages in
-- the project that are dependencies of the components being built and that do
-- not require instantiations or are instantiations.
determineCoverageFor ::
    -- | The package or component being configured
    ElaboratedConfiguredPackage ->
    ConcreteInstallPlan ->
    Flag [UnitId]
determineCoverageFor configuredPkg plan =
    Flag
        $ mapMaybe
            ( \case
                InstallPlan.Installed unit
                    | shouldCoverPkg (unitPlan unit) -> Just $ elabUnitId (unitPlan unit)
                InstallPlan.Configured unit
                    | shouldCoverPkg (unitPlan unit) -> Just $ elabUnitId (unitPlan unit)
                _ -> Nothing
            )
        $ InstallPlan.toList plan
  where
    libDeps = elabLibDependencies configuredPkg
    shouldCoverPkg
        elab@ElaboratedConfiguredPackage
            { elabModuleShape
            , elabPackage = SolvedPackage{solvedPkgId = pkgSID, solvedLocalToProject}
            } =
        solvedLocalToProject
            && not (isIndefiniteOrInstantiation elabModuleShape)
            -- TODO(#9493): We can only cover libraries in the same package
            -- as the testsuite
            && elabPkgSourceId configuredPkg == pkgSID
            -- Libraries only! We don't cover testsuite modules, so we never need
            -- the paths to their mix dirs. Furthermore, we do not install testsuites...
            && maybe False (\case CLibName{} -> True; CNotLibName{} -> False) (elabComponentName elab)
            -- We only want coverage for libraries which are dependencies of the given one
            && pkgSID `elem` map confSrcId libDeps

    isIndefiniteOrInstantiation :: ModuleShape -> Bool
    isIndefiniteOrInstantiation = not . Set.null . modShapeRequires
