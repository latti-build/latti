{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# OPTIONS_GHC -Wno-redundant-constraints #-}

-- | The interpreter of a unit's build record ("Latti.Analysis"): given a
-- 'UnitBuild' and where the unit's sources are, run its phases.
--
-- There is one way to build a unit (DESIGN.md §17, 2026-10-15): in its
-- own directory under the project's build directory, with file monitors
-- and a rebuild to resume, registering into its own db.
-- 'buildUnpackedPackage' does it through the 'Runner', which knows how to
-- run each step of the record in one of the two ways the record names
-- ('SetupMode'): in the Cabal library latti carries, on the
-- 'Cabal.LocalBuildInfo' projected from the plan node by "Latti.Provider"
-- plus the unit's programs ('unitProgramDb') and, for a Configure unit,
-- what its configure script says ('InLibrary.configureAction'); or
-- through a Setup executable this module compiles and runs, against the
-- Cabal the planner chose. A unit that is not the project's own logs to a
-- file instead of the terminal.
module Distribution.Client.ProjectBuilding.UnpackedPackage (
    buildUnpackedPackage,

    -- ** The unit's programs
    unitProgramDb,

    -- ** Setup executables
    SetupScriptOptions (..),
    setupScriptOptions,
    setupEnvironment,
    setupCommandArgs,
    setupCompileOptions,
    setupMacrosContents,
    hooksSetupScript,
    setupDir,
    setupHs,
    setupHooks,
    setupProgFile,
    setupMacrosFile,

    -- ** Utilities
    annotateFailure,
    annotateFailureNoLog,
) where

import System.Directory (copyFile)
import Distribution.Verbosity (VerbosityLevel (..))
import Latti.Process (Stdio (..), detached, terminal, withBuildLog)
import Distribution.Pretty (prettyShow)
import Latti.Logger (Logger, logDebug, logWarn, quieter)

import Distribution.Client.ProjectBuilding.SetupFlags
import Distribution.Client.ProjectBuilding.Types
import Distribution.Client.ProjectConfig.Types
import Distribution.Client.ProjectPlanning.Types
import Distribution.Client.RebuildMonad
import Latti.ConcretePlan
import Latti.Provider (Providers, dependencyIndex, localBuildInfo, unitRecords)
import qualified Latti.Test

import Distribution.Client.FileMonitor
import qualified Distribution.Client.InLibrary as InLibrary
import Distribution.Client.SetupCompat (
    filterBuildFlags,
    filterConfigureFlags,
    filterRegisterFlags,
    filterTestFlags,
 )
import Distribution.Client.SourceFiles
import Distribution.Client.SrcDist (allPackageSourceFiles)
import Distribution.Client.Types.BuildResults ( DocsResult(..), TestsResult(..) )
import Distribution.Client.Utils (
    ProgressPhase (..),
    moreRecentFile,
    progressMessage,
    tryCanonicalizePath,
 )

import qualified Distribution.Backpack as Backpack
import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import qualified Distribution.InstalledPackageInfo as Installed
import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Build.Macros ( generatePackageVersionMacros )
import Distribution.Simple.BuildPaths ( exeExtension )
import Distribution.Simple.BuildToolDepends (desugarBuildTool, getAllToolDependencies, isInternal)
import Distribution.Simple.Command (CommandUI (..), commandShowOptions)
import Distribution.Simple.Compiler
import qualified Distribution.Simple.Configure as Cabal
import qualified Distribution.Simple.Program.HcPkg as HcPkg
import qualified Distribution.Simple.LocalBuildInfo as Cabal
import Distribution.Simple.PreProcess ( unlitFile )
import Distribution.Simple.Program
import Distribution.Simple.Program.Db
import Distribution.Simple.Program.Find ( programSearchPathAsPATHVar )
import Distribution.Simple.Program.GHC ( GhcMode (..), GhcOptions (..), renderGhcOptions )
import Distribution.Simple.Program.Types ( simpleConfiguredProgram )
import Distribution.Simple.Program.Run ( getEffectiveEnvironment )
import Latti.Invocation (EnvValue (..))
import qualified Distribution.Simple.Register as Cabal
import qualified Distribution.Simple.Setup as Cabal
import Distribution.System (Platform, buildPlatform)
import Distribution.Types.BuildType
import Distribution.Types.ExeDependency (ExeDependency (..))
import Distribution.Types.LegacyExeDependency (LegacyExeDependency (..))
import Distribution.Types.ModuleRenaming (defaultRenaming)
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.LogProgress (runLogProgress)
import Distribution.Utils.NubList ( toNubListR )
import Language.Haskell.Extension (Extension (..), KnownExtension (..))

import Distribution.Client.Errors
import Distribution.Simple.Utils hiding (moreRecentFile)
import Distribution.Utils.Path hiding (
    (<.>),
    (</>),
 )
import qualified Distribution.Utils.Path as Cabal.Path
import Distribution.Version

import Distribution.Client.ProjectBuilding.PackageFileMonitor

import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import qualified Data.List.NonEmpty as NE
import qualified Data.Map.Lazy as Map

import Control.Exception (Exception (..), Handler (..), SomeAsyncException, SomeException, catches, onException, throwIO)
import System.Directory (canonicalizePath, createDirectoryIfMissing, doesFileExist)
import System.FilePath (takeDirectory, (<.>), (</>))
import System.IO (stderr)
import qualified System.Process as Process

import Control.Monad (filterM, unless, when)
import Data.Foldable (for_)
import Data.Maybe (isNothing)
import Text.PrettyPrint (render)
import Data.Traversable (for)

import Latti.Analysis

--------------------------------------------------------------------------------

-- * Running a unit's record

--------------------------------------------------------------------------------

-- | What every step of a unit's build is run with: the record, the unit,
-- and the environment it runs in. One per unit build.
data Runner = Runner
    { runnerLogger :: Logger
    , runnerEnv :: BuildEnvironment
    , runnerSettings :: BuildTimeSettings
    , runnerPlan :: ConcreteInstallPlan
    , runnerProviders :: Providers
    , runnerUnit :: ConcreteUnit
    , runnerBuild :: UnitBuild
    , runnerLogFile :: Maybe FilePath
    -- ^ The build log, initialised, of a unit that is not the project's
    -- own; a project package's build writes to the terminal.
    }

-- | What the configure phase hands the phases after it: how the unit's
-- 'SetupMode' was realised.
data Configured
    = -- | The in-library phases run on this.
      ConfiguredInLibrary Cabal.LocalBuildInfo
    | -- | The Setup executable the phases run through.
      ConfiguredSetup FilePath

-- | The configure phase. With 'True' a Configure unit's script runs again,
-- or a Setup executable's @configure@ runs; with 'False' only the
-- projection is made, or only the executable is brought up to date,
-- which an inplace build does when the unit's configuration has not
-- changed. In-library the two are the same computation, since the
-- 'Cabal.LocalBuildInfo' is a function of the plan, except that a
-- skipped configure reads the @.buildinfo@ of the script's last run
-- instead of running it again.
runConfigure :: Runner -> Bool -> IO Configured
runConfigure runner@Runner{runnerBuild = UnitBuild{unitSetup, unitConfigure}, runnerLogFile} rerun =
    annotateFailure runnerLogFile ConfigureFailed $
        case unitSetup of
            InLibrary -> ConfiguredInLibrary <$> projectInLibrary runner rerun
            SetupExecutable{} -> do
                exe <- compileSetup runner
                case unitConfigure of
                    SetupConfigure flags args
                        | rerun ->
                            runSetup runner (detached stderr) exe (Cabal.configureCommand defaultProgramDb) Cabal.configCommonFlags
                                (filterConfigureFlags flags (setupCabalVersion unitSetup))
                                args
                    _ -> return ()
                return (ConfiguredSetup exe)

-- | The build phase. Returns the files the build read beyond its
-- sources: none, since latti runs no hooks; the type is the file
-- monitor's.
runBuild :: Runner -> Configured -> BuildStep -> IO [MonitorFilePath]
runBuild runner@Runner{runnerBuild = UnitBuild{unitSetup}, runnerLogFile} configured BuildStep{buildFlags, buildArgs} =
    annotateFailure runnerLogFile BuildFailed $
        case configured of
            ConfiguredInLibrary lbi -> withLogging runner (detached stderr) $ \l s ->
                [] <$ InLibrary.build l s buildFlags lbi
            ConfiguredSetup exe ->
                [] <$ runSetup runner (detached stderr) exe (Cabal.buildCommand defaultProgramDb) Cabal.buildCommonFlags
                    (filterBuildFlags buildFlags (setupCabalVersion unitSetup))
                    buildArgs

-- | The register phase: write the unit's records into its own package db,
-- @\<unit\>.conf@ then @ghc-pkg recache@ (DESIGN.md §9), each record
-- @${pkgroot}@-relative (DESIGN.md §17). In-library the records are the
-- unit's providers, a function of the configured 'Cabal.LocalBuildInfo'
-- ('unitRecords'); a Setup executable writes its registration file, which
-- is read back and given the unit id. The db has one writer, this phase
-- of this unit, so nothing is serialised.
runRegister :: Runner -> Configured -> RegisterStep -> IO [InstalledPackageInfo]
runRegister
    runner@Runner
        { runnerLogger = logger
        , runnerEnv = BuildEnvironment{envShared = ElaboratedSharedConfig{pkgConfigCompiler = compiler}, envPrograms = progdb, envTempDirectory}
        , runnerUnit = unit
        , runnerBuild = UnitBuild{unitSetup, unitWorkDir}
        , runnerLogFile
        }
    configured
    RegisterStep{registerCommonFlags, registerDB} =
        annotateFailure runnerLogFile InstallFailed $ do
            records <- case configured of
                ConfiguredInLibrary lbi -> return (unitRecords unitWorkDir lbi)
                ConfiguredSetup exe -> do
                    ipkg <- withTempInstalledPackageInfoFile logger envTempDirectory $ \pkgConfDest ->
                        runSetup runner (detached stderr) exe Cabal.registerCommand Cabal.registerCommonFlags
                            (filterRegisterFlags (setupHsRegisterFlags (unitPlan unit) registerCommonFlags pkgConfDest) (setupCabalVersion unitSetup))
                            []
                    return [ipkg{Installed.installedUnitId = installedUnitId unit}]
            createDirectoryIfMissing True registerDB
            for_ records $ \ipkg -> do
                logDebug logger $ "Registering:\n" ++ Installed.showInstalledPackageInfo ipkg
                Cabal.registerPackage
                    logger
                    (detached stderr)
                    compiler
                    progdb
                    Nothing
                    [SpecificPackageDB (makeSymbolicPath registerDB)]
                    -- @${pkgroot}@ is the directory holding the db: the unit's.
                    (Cabal.relocatableRecord (takeDirectory registerDB) ipkg)
                    -- Written directly into the db and recached, never
                    -- through @ghc-pkg register@, which would check the
                    -- dependencies against this one db.
                    HcPkg.defaultRegisterOptions{HcPkg.registerMultiInstance = True}
            return records

-- | The test phase: the runs of the record, by "Latti.Test"; a Setup
-- executable's @test@ in Setup mode. A test suite writes to the terminal.
runTest :: Runner -> Configured -> TestStep -> IO ()
runTest runner@Runner{runnerBuild = UnitBuild{unitSetup}, runnerLogFile} configured step@TestStep{testFlags, testArgs} =
    annotateFailure runnerLogFile TestsFailed $
        case configured of
            ConfiguredInLibrary lbi -> withLogging runner terminal $ \l s ->
                Latti.Test.runTests l s lbi step
            ConfiguredSetup exe ->
                runSetup runner terminal exe Cabal.testCommand Cabal.testCommonFlags
                    (filterTestFlags testFlags (setupCabalVersion unitSetup))
                    testArgs

-- | Every phase appends to the build log, when there is one, and its
-- processes write there too. Without one they write where the phase
-- says: our stderr, or the terminal for a test suite.
withLogging :: Runner -> Stdio -> (Logger -> Stdio -> IO r) -> IO r
withLogging Runner{runnerLogger = logger, runnerLogFile} stdio action =
    case runnerLogFile of
        Nothing -> action logger stdio
        Just logFile -> withBuildLog logger logFile action

-- | The unit's 'Cabal.LocalBuildInfo': the projection of its plan node
-- ("Latti.Provider"), given the one thing that is found on this machine
-- rather than read off the plan, its programs; then, for a Configure
-- unit, its configure action, run again or not.
projectInLibrary :: Runner -> Bool -> IO Cabal.LocalBuildInfo
projectInLibrary
    runner@Runner
        { runnerEnv = env
        , runnerSettings = BuildTimeSettings{buildSettingToolVerbosity, buildSettingKeepTempFiles}
        , runnerPlan = plan
        , runnerProviders = provs
        , runnerUnit = unit
        , runnerBuild = UnitBuild{unitConfigure, unitWorkDir, unitDistDir}
        }
    rerunScript = withLogging runner (detached stderr) $ \l s -> do
        logDebug l $ "Using the in-library build for " ++ prettyShow (packageId unit)
        unitProgs <- unitProgramDb l env unit []
        index <-
            either (die' . render) return $
                dependencyIndex provs plan unit
        lbi <-
            runLogProgress l $
                localBuildInfo
                    l
                    buildSettingToolVerbosity
                    env
                    plan
                    index
                    unit
                    unitWorkDir
                    unitDistDir
                    unitProgs
                    buildSettingKeepTempFiles
        case unitConfigure of
            ConfigureScript -> InLibrary.configureAction l s rerunScript lbi
            _ -> return lbi

-- | The unit's Setup executable, compiled if out of date.
compileSetup :: Runner -> IO FilePath
compileSetup runner@Runner{runnerUnit = unit, runnerBuild = UnitBuild{unitSetup}} =
    withLogging runner (detached stderr) $ \l s ->
        case unitSetup of
            SetupExecutable{setupBuildType, setupPackages} ->
                compileSetupExecutable l s (scriptOptions runner) setupPackages (packageId unit) setupBuildType
            InLibrary -> error "compileSetup: the unit runs in-library"

runSetup ::
    Runner ->
    Stdio ->
    FilePath ->
    CommandUI flags ->
    (flags -> Cabal.CommonSetupFlags) ->
    flags ->
    [String] ->
    IO ()
runSetup runner stdio exe cmd getCommonFlags flags args = withLogging runner stdio $ \l s ->
    runSetupExecutable l s (scriptOptions runner) exe cmd getCommonFlags flags args

-- | What compiling and running the unit's Setup executable needs, read off
-- the record and the environment.
scriptOptions :: Runner -> SetupScriptOptions
scriptOptions Runner{runnerEnv, runnerPlan, runnerUnit, runnerBuild} =
    setupScriptOptions runnerEnv runnerPlan runnerUnit runnerBuild

-- | What compiling and running a unit's Setup executable needs, read off
-- the unit's record and the environment.
setupScriptOptions :: BuildEnvironment -> ConcreteInstallPlan -> ConcreteUnit -> UnitBuild -> SetupScriptOptions
setupScriptOptions
    BuildEnvironment
        { envShared = ElaboratedSharedConfig{pkgConfigCompiler = compiler, pkgConfigPlatform = platform}
        , envPrograms = progdb
        }
    plan
    unit@ConcreteUnit{unitPlan = pkg}
    UnitBuild{unitSetup, unitWorkDir, unitDistDir} =
        SetupScriptOptions
            { useCabalLibVersion = case unitSetup of
                SetupExecutable{setupCabalVersion} -> setupCabalVersion
                InLibrary -> elabSetupScriptCliVersion pkg
            , useCompiler = compiler
            , usePlatform = platform
            , usePackageDB = unitPackageDBStack unit
            , useProgramDb = progdb
            , useDistPref = unitDistDir
            , useWorkingDir = unitWorkDir
            , -- The build tools the plan provides go on the PATH of every
              -- Setup phase, ahead of extra-prog-path: that one overrides
              -- the normal PATH but not them. Their data directories go in
              -- the environment.
              useExtraPathEnv = unitExeDependencyPaths unit ++ cfgProgramPathExtra (elabConfiguration pkg)
            , useExtraEnvOverrides = dataDirsEnvironment plan
            }

-- | The environment every Setup phase runs with, as data: the build tools
-- and @extra-prog-path@ in front of the PATH, the build directory for
-- the package's own use, the data directories of the plan's units.
setupEnvironment :: SetupScriptOptions -> [(String, EnvValue)]
setupEnvironment options =
    [("PATH", EnvPrependPath (useExtraPathEnv options)) | not (null (useExtraPathEnv options))]
        ++ [("HASKELL_DIST_DIR", EnvSet (getSymbolicPath (useDistPref options)))]
        ++ [(name, EnvSet value) | (name, Just value) <- useExtraEnvOverrides options]

--------------------------------------------------------------------------------

-- * Building a unit

--------------------------------------------------------------------------------

-- | Build a unit, resuming from the phase the dry run found necessary,
-- and keep its file monitors up to date.
buildUnpackedPackage ::
    Logger ->
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    Providers ->
    ConcreteUnit ->
    UnitBuild ->
    BuildStatusRebuild ->
    IO BuildResult
buildUnpackedPackage
    logger
    env@BuildEnvironment{envShared = ElaboratedSharedConfig{pkgConfigCompiler = compiler, pkgConfigPlatform = platform}}
    buildSettings@BuildTimeSettings{buildSettingNumJobs, buildSettingLogFile}
    plan
    provs
    unit@ConcreteUnit{unitPlan = pkg, unitCacheDirectory}
    build@UnitBuild{unitSource, unitWorkDir, unitDistDir, unitBuildStep, unitRegister, unitTest}
    buildStatus = do
        -- TODO: [code cleanup] there is duplication between the
        --      unit's build directory and the builddir here: builddir is not
        --      enough, we also need the per-package cachedir
        createDirectoryIfMissing True $ interpretSymbolicPath (Just unitWorkDir) unitDistDir
        createDirectoryIfMissing True unitCacheDirectory
        initLogFile

        let runner =
                Runner
                    { runnerLogger = logger
                    , runnerEnv = env
                    , runnerSettings = buildSettings
                    , runnerPlan = plan
                    , runnerProviders = provs
                    , runnerUnit = unit
                    , runnerBuild = build
                    , runnerLogFile = mlogFile
                    }

        noticeProgress ProgressStarting

        -- Configure phase
        configured <- case buildStatus of
            BuildStatusConfigure _ -> do
                configured <- runConfigure runner True
                invalidatePackageRegFileMonitor packageFileMonitor
                updatePackageConfigFileMonitor packageFileMonitor srcdir pkg
                return configured
            _ -> runConfigure runner False

        -- Build phase
        noticeProgress ProgressBuilding
        for_ unitBuildStep $ \step ->
            withFileMonitor (runBuild runner configured step)

        -- Register phase: into the unit's own db. There is no copy.
        whenReRegister $ do
            mrecords <- for unitRegister (runRegister runner configured)
            updatePackageRegFileMonitor packageFileMonitor srcdir (unitPackageDB unit) mrecords

        -- Test phase
        for_ unitTest (runTest runner configured)

        noticeProgress ProgressCompleted

        return
            BuildResult
                { buildResultDocs = docsResult
                , buildResultTests = testsResult
                , buildResultLogFile = mlogFile
                }
      where
        srcdir = getSymbolicPath unitWorkDir
        uid = installedUnitId unit
        pkgid = packageId unit

        -- A unit that is not the project's own builds to a log file, and
        -- in a parallel build says when it starts and ends, as
        -- cabal-install's store builds did; a project package's build
        -- writes to the terminal.
        mlogFile :: Maybe FilePath
        mlogFile
            | elabLocalToProject pkg = Nothing
            | otherwise = fmap (\mkLogFile -> mkLogFile compiler platform pkgid uid) buildSettingLogFile

        initLogFile :: IO ()
        initLogFile = for_ mlogFile $ \logFile -> do
            createDirectoryIfMissing True (takeDirectory logFile)
            removeFileForcibly logFile

        noticeProgress :: ProgressPhase -> IO ()
        noticeProgress phase =
            when (buildSettingNumJobs > 1 && not (elabLocalToProject pkg)) $
                progressMessage logger phase dispname

        dispname :: String
        dispname = case elabPkgOrComp pkg of
            ElabPackage ElaboratedPackage{pkgWhyNotPerComponent} ->
                prettyShow pkgid
                    ++ " (all, legacy fallback: "
                    ++ unwords (map whyNotPerComponent $ NE.toList pkgWhyNotPerComponent)
                    ++ ")"
            ElabComponent comp ->
                prettyShow pkgid
                    ++ " ("
                    ++ maybe "custom" prettyShow (compComponentName comp)
                    ++ ")"

        docsResult = DocsNotTried
        testsResult = TestsNotTried
        buildResult :: BuildResultMisc
        buildResult = (docsResult, testsResult)

        packageFileMonitor = newPackageFileMonitor unitCacheDirectory

        withFileMonitor :: IO [MonitorFilePath] -> IO ()
        withFileMonitor runAction = do
            timestamp <- beginUpdateFileMonitor
            monitors' <-
                runAction
                    -- Be sure to invalidate the cache if building throws an exception!
                    -- If not, we'll abort execution with a stale recompilation cache.
                    -- See ghc#24926 for an example of how this can go wrong.
                    `onException` invalidatePackageRegFileMonitor packageFileMonitor
            let listSimple =
                    execRebuild srcdir (needElaboratedConfiguredPackage pkg)
                listSdist =
                    fmap (map monitorFileHashed) $
                        allPackageSourceFiles logger srcdir
                ifNullThen m m' = do
                    xs <- m
                    if null xs then m' else return xs
            -- The sources of a tarball do not change under us: its hash
            -- is in the configuration monitor's key, so nothing per file
            -- is watched. A checkout's files are.
            monitors <- case unitSource of
                TarballSource{} -> return []
                LocalSource -> case PD.buildType (elabPkgDescription pkg) of
                    Simple -> listSimple
                    Hooks -> listSdist `ifNullThen` listSimple
                    _
                        | elabSetupScriptCliVersion pkg >= mkVersion [1, 17] ->
                            listSdist `ifNullThen` listSimple
                        | otherwise ->
                            listSimple

            let dep_monitors =
                    map monitorFileHashed (unitDependencyBuildCacheFiles unit)
            updatePackageBuildFileMonitor
                packageFileMonitor
                srcdir
                timestamp
                pkg
                buildStatus
                (monitors ++ monitors' ++ dep_monitors)
                buildResult

        whenReRegister :: IO () -> IO ()
        whenReRegister action =
            case buildStatus of
                -- We registered the package already.
                BuildStatusBuild (Just _) _ ->
                    logDebug logger "whenReRegister: previously registered"
                -- There is nothing to register
                _
                    | null (elabBuildTargets pkg) ->
                        logDebug logger "whenReRegister: nothing to register"
                    | otherwise -> action

--------------------------------------------------------------------------------

-- * The unit's programs

--------------------------------------------------------------------------------

-- | The programs a unit builds with: the one input of its
-- 'Cabal.LocalBuildInfo' that is found on this machine at build time
-- rather than read off the plan, because where a preprocessor or a build
-- tool is depends on the unit's search path, and that path includes the
-- build tools the plan builds for it. The planning query of DESIGN.md
-- §8, "which programs the unit's search path yields", answered here,
-- when the unit is projected, rather than before the graph is built.
-- The export, which projects a unit before its build tools are built,
-- promises the ones the plan builds by name, path and version: a
-- promised program that is not there yet is taken as configured.
--
-- Starting from the environment's programs (the compiler and its tools,
-- configured once for the project), every builtin program (alex, happy,
-- hsc2hs, ...) is restored as unconfigured, so it can be found on the
-- unit's path; the project configuration's program paths and arguments
-- for this package are applied; the unit's path is prepended: the
-- executables it depends on first, then @extra-prog-path@; every known
-- program is configured, so the ones on the path are found and the ones
-- the compiler configured already are kept; and the build tools the
-- package requires that the plan does not build (legacy @build-tools@ on
-- the whitelist, and @build-tool-depends@ on packages not in the plan)
-- must be found, or the build fails here.
--
-- The programs run with the environment latti has. cabal-install also
-- put the unit's path and the data directories of the plan's inplace
-- units into every program's environment, so that a Template Haskell
-- splice could run a build tool the plan built; that went with the
-- action graph (DESIGN.md §17, 2026-10-14): no action carries an
-- environment, and a committed export can name no helper. A Setup
-- executable still gets both, 'scriptOptions'.
unitProgramDb :: Logger -> BuildEnvironment -> ConcreteUnit -> [(String, FilePath, Version)] -> IO ProgramDb
unitProgramDb logger BuildEnvironment{envPrograms} unit@ConcreteUnit{unitPlan = pkg} promised = do
    let progdb0 =
            userSpecifyArgss (Map.toList (elabProgramArgs pkg))
                . userSpecifyPaths (Map.toList (unitProgramPaths unit))
                $ restoreProgramDb builtinPrograms envPrograms
    progdb1 <- prependProgramSearchPath logger extraPaths [] progdb0
    missing <- filterM (\(_, path, _) -> not <$> doesFileExist path) promised
    let progdb1' =
            updateConfiguredProgs
                (\m -> foldr (\(name, path, version) -> Map.insert name (simpleConfiguredProgram name (UserSpecified path)){programVersion = Just version}) m missing)
                progdb1
    progdb2 <- configureAllKnownPrograms (quieter logger) progdb1'
    Cabal.configureRequiredPrograms logger requiredBuildTools progdb2
  where
    extraPaths = unitExeDependencyPaths unit ++ elabProgramPathExtra pkg

    -- Cabal's configure required these; 'requiredBuildTools' in
    -- 'Distribution.Simple.Configure.configurePackage'.
    requiredBuildTools :: [LegacyExeDependency]
    requiredBuildTools = do
        bi <- PD.enabledBuildInfos pkgDescr (elabEnabledSpec pkg)
        let externBuildToolDeps =
                [ LegacyExeDependency (unUnqualComponentName eName) versionRange
                | buildTool@(ExeDependency _ eName versionRange) <-
                    getAllToolDependencies pkgDescr bi
                , not $ isInternal pkgDescr buildTool
                ]
            unknownBuildTools =
                [ buildTool
                | buildTool <- PD.buildTools bi
                , isNothing (desugarBuildTool pkgDescr buildTool)
                ]
        externBuildToolDeps ++ unknownBuildTools
      where
        pkgDescr = elabPkgDescription pkg

--------------------------------------------------------------------------------

-- * Setup executables

--------------------------------------------------------------------------------

-- | What compiling and running a package's Setup executable needs, read
-- off the unit's record and the environment ('scriptOptions'). Every field
-- that cabal-install left optional for its other commands is plain here:
-- the compiler, the platform and the working directory are always known.
-- Only Custom and Hooks packages have a Setup executable, and each is the
-- package's own, compiled in its build directory; there is no shared
-- cache of generic ones.
data SetupScriptOptions = SetupScriptOptions
    { useCabalLibVersion :: Version
    -- ^ The Cabal the Setup is compiled against, which also fixes its
    -- command line.
    , useCompiler :: Compiler
    , usePlatform :: Platform
    , usePackageDB :: PackageDBStackCWD
    , useProgramDb :: ProgramDb
    , useDistPref :: SymbolicPath Pkg (Dir Dist)
    , useWorkingDir :: SymbolicPath CWD (Dir Pkg)
    -- ^ The package's source directory, which the Setup runs in.
    , useExtraPathEnv :: [FilePath]
    -- ^ Extra things to add to PATH when invoking the setup script.
    , useExtraEnvOverrides :: [(String, Maybe FilePath)]
    -- ^ Extra environment variables paired with overrides, where
    --
    -- * @'Just' v@ means \"set the environment variable's value to @v@\".
    -- * 'Nothing' means \"unset the environment variable\".
    }

workingDir :: SetupScriptOptions -> FilePath
workingDir options
    | null fp = "."
    | otherwise = fp
  where
    fp = getSymbolicPath (useWorkingDir options)

-- | Run a command through a Setup executable.
--
-- NB: cabal-install has a Windows-only workaround here for @setup clean@,
-- which would otherwise delete its own executable. latti never runs
-- @clean@ through Setup, so there is nothing to work around.
runSetupExecutable ::
    Logger ->
    -- | Where the Setup's output goes.
    Stdio ->
    SetupScriptOptions ->
    FilePath ->
    CommandUI flags ->
    (flags -> Cabal.CommonSetupFlags) ->
    flags ->
    [String] ->
    IO ()
runSetupExecutable logger stdio options path cmd getCommonFlags flags extraArgs = do
    let args = setupCommandArgs cmd getCommonFlags flags extraArgs

    progDb <-
        prependProgramSearchPath
            logger
            (useExtraPathEnv options)
            (useExtraEnvOverrides options)
            (useProgramDb options)

    searchpath <-
        programSearchPathAsPATHVar $ getProgramSearchPath progDb

    env <-
        getEffectiveEnvironment $
            [ ("PATH", Just searchpath)
            , ("HASKELL_DIST_DIR", Just (getSymbolicPath $ useDistPref options))
            ]
                ++ progOverrideEnv progDb

    let cp =
            (proc path args)
                { Process.cwd = Just (getSymbolicPath (useWorkingDir options))
                , Process.env = env
                , Process.std_in = stdioIn stdio
                , Process.std_out = stdioOut stdio
                , Process.std_err = stdioErr stdio
                , -- Setup scripts are never interactive: they run as background
                  -- tasks of the build, so ctrl+c is ours to handle.
                  Process.delegate_ctlc = False
                }
    maybeExit $ rawSystemProc logger cp

-- | The command line of one Setup command: the global flags, the command,
-- its flags and its arguments.
setupCommandArgs :: CommandUI flags -> (flags -> Cabal.CommonSetupFlags) -> flags -> [String] -> [String]
setupCommandArgs cmd getCommonFlags flags extraArgs =
    -- The 'setupWorkingDir' flag corresponds to a global argument which needs to
    -- be passed before the individual command (e.g. 'configure' or 'build').
    let globalFlags = mempty{Cabal.globalWorkingDir = Cabal.setupWorkingDir (getCommonFlags flags)}
     in commandShowOptions (Cabal.globalCommand []) globalFlags
            ++ (commandName cmd : commandShowOptions cmd flags ++ extraArgs)

-- | The Setup executable for a package, compiled if it is out of date:
-- from the package's own Setup.hs for Custom, from a generated Setup.hs
-- that imports the package's SetupHooks.hs for Hooks, and for the other
-- build types taken from the shared cache of generic Setup executables.
compileSetupExecutable ::
    Logger ->
    -- | Where the compiler's output goes.
    Stdio ->
    SetupScriptOptions ->
    -- | What to compile it against, 'setupDependencies'.
    [(ComponentId, PackageId)] ->
    PackageIdentifier ->
    BuildType ->
    IO FilePath
compileSetupExecutable logger stdio options deps pkgId bt = do
    logDebug logger $ "Using external setup method with build-type " ++ show bt
    createDirectoryIfMissing True $ i (setupDir options)
    logDebug logger $ "Using Cabal library version " ++ prettyShow version
    updateSetupScript logger stdio options version bt
    -- 'compileSetupScript' recompiles when this file is newer than the
    -- executable.
    writeFile (i (setupVersionFile options)) (show version ++ "\n")
    exePath <- compileSetupScript logger stdio pkgId bt options deps
    -- Since useWorkingDir can change the relative path, the path argument must
    -- be turned into an absolute path. On some systems, runProcess' will take
    -- path as relative to the new working directory instead of the current
    -- working directory.
    tryCanonicalizePath exePath
  where
    version = useCabalLibVersion options
    -- See Note [Symbolic paths] in Distribution.Utils.Path
    i :: SymbolicPathX allowAbs Pkg to -> FilePath
    i = interpretSymbolicPath (Just (useWorkingDir options))

-- | Update a Setup.hs script, creating it if necessary.
updateSetupScript :: Logger -> Stdio -> SetupScriptOptions -> Version -> BuildType -> IO ()
updateSetupScript _logger _stdio options _ Custom = do
    useHs <- doesFileExist customSetupHs
    useLhs <- doesFileExist customSetupLhs
    unless (useHs || useLhs) $
        dieWithException UpdateSetupScript
    let src = if useHs then customSetupHs else customSetupLhs
    srcNewer <- src `moreRecentFile` i (setupHs options)
    when srcNewer $
        if useHs
            then copyFile src (i (setupHs options))
            else unlitFile src (i (setupHs options))
  where
    customSetupHs = workingDir options </> "Setup.hs"
    customSetupLhs = workingDir options </> "Setup.lhs"
    i = interpretSymbolicPath (Just (useWorkingDir options))
updateSetupScript _ _ options cabalLibVersion Hooks = do
    let customSetupHooks = workingDir options </> "SetupHooks.hs"
    useHs <- doesFileExist customSetupHooks
    unless useHs $
        die' "Using 'build-type: Hooks' but there is no SetupHooks.hs file."
    unless (cabalLibVersion >= mkVersion [3, 13, 0]) $
        die' $
            "Using 'build-type: Hooks' needs Cabal 3.14 or later in the setup dependencies, not "
                ++ prettyShow cabalLibVersion
                ++ "."
    copyFile customSetupHooks (i (setupHooks options))
    rewriteFileLBS (i (setupHs options)) hooksSetupScript
  where
    i = interpretSymbolicPath (Just (useWorkingDir options))
updateSetupScript _ _ _ _ bt =
    error ("updateSetupScript: build-type " ++ prettyShow bt ++ " has no Setup executable")

-- | The @Setup.hs@ latti generates for a Hooks package, which has only
-- @SetupHooks.hs@: Cabal's main, given the package's hooks. It imports
-- @Distribution.Simple@ from @Cabal@, which 'setupDependencies' exposes.
hooksSetupScript :: LBS.ByteString
hooksSetupScript =
    "{-# LANGUAGE NoImplicitPrelude #-}\n"
        <> "import Distribution.Simple; import SetupHooks; main = defaultMainWithSetupHooks setupHooks\n"

setupDir :: SetupScriptOptions -> SymbolicPath Pkg (Dir setup)
setupDir opts = useDistPref opts Cabal.Path.</> makeRelativePathEx "setup"
setupVersionFile :: SetupScriptOptions -> SymbolicPath Pkg File
setupVersionFile opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("setup" <.> "version")
setupHs, setupHooks, setupProgFile, setupMacrosFile :: SetupScriptOptions -> SymbolicPath Pkg File
setupHs opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("setup" <.> "hs")
setupHooks opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("SetupHooks" <.> "hs")
setupProgFile opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("setup" <.> exeExtension buildPlatform)
setupMacrosFile opts = setupDir opts Cabal.Path.</> makeRelativePathEx "setup_macros.h"

-- | Compile the Setup.hs of the setup directory into the Setup executable,
-- when it or the Cabal version is newer than the executable. Currently
-- this is GHC only. It should really be generalised.
compileSetupScript ::
    Logger ->
    Stdio ->
    PackageIdentifier ->
    BuildType ->
    SetupScriptOptions ->
    [(ComponentId, PackageId)] ->
    IO FilePath
compileSetupScript logger stdio pkgId bt options deps = do
    setupHsNewer <- i (setupHs options) `moreRecentFile` i outPath
    cabalVersionNewer <- i (setupVersionFile options) `moreRecentFile` i outPath
    when (setupHsNewer || cabalVersionNewer) $ do
        logDebug logger "Setup executable needs to be updated, compiling..."
        let ghcCmdLine = renderGhcOptions compiler (usePlatform options) (setupCompileOptions options bt deps)
        rewriteFileEx (i (setupMacrosFile options)) (setupMacrosContents pkgId deps)
        runDbProgramCwd logger stdio mbWorkDir ghcProgram progdb ghcCmdLine
    return $ i outPath
  where
    outPath = setupProgFile options
    compiler = useCompiler options
    progdb = useProgramDb options
    mbWorkDir = Just (useWorkingDir options)
    -- See Note [Symbolic paths] in Distribution.Utils.Path
    i :: SymbolicPathX allowAbs Pkg to -> FilePath
    i = interpretSymbolicPath mbWorkDir

-- | The options the Setup executable is compiled with: @ghc --make@ over
-- the setup script, against the setup dependencies and nothing else.
setupCompileOptions :: SetupScriptOptions -> BuildType -> [(ComponentId, PackageId)] -> GhcOptions
setupCompileOptions options bt deps =
    mempty
        { ghcOptVerbosity = Cabal.Flag Normal
        , ghcOptMode = Cabal.Flag GhcModeMake
        , ghcOptInputFiles = toNubListR [setupHs options]
        , ghcOptOutputFile = Cabal.Flag (setupProgFile options)
        , ghcOptObjDir = Cabal.Flag (setupDir options)
        , ghcOptHiDir = Cabal.Flag (setupDir options)
        , ghcOptSourcePathClear = Cabal.Flag True
        , ghcOptSourcePath = case bt of
            Custom -> toNubListR [sameDirectory]
            Hooks -> toNubListR [sameDirectory]
            _ -> mempty
        , -- The package db paths are absolute: every unit's is under the
          -- project's build directory, whose root is found absolute.
          ghcOptPackageDBs = map (fmap makeSymbolicPath) (usePackageDB options)
        , ghcOptHideAllPackages = Cabal.Flag True
        , ghcOptCabal = Cabal.Flag True
        , -- The setup dependencies are exclusive: only the given ones
          -- can be used.
          ghcOptPackages = toNubListR $ map addRenaming deps
        , -- A version CPP macros .h file for the setup dependencies.
          ghcOptCppIncludes = toNubListR [setupMacrosFile options]
        , ghcOptExtra = ["-threaded"]
        , ghcOptExtensions =
            toNubListR $
                [ DisableExtension ImplicitPrelude
                | not $ bt == Custom || any (isBasePkgId . snd) deps
                ]
        , -- Pass -WNoImplicitPrelude to avoid depending on base
          -- when compiling a simple Setup.hs file.
          ghcOptExtensionMap = Map.fromList . compilerExtensions $ useCompiler options
        }
  where
    addRenaming (ipid, _) =
        -- Assert 'DefUnitId' invariant
        ( Backpack.DefiniteUnitId (unsafeMkDefUnitId (newSimpleUnitId ipid))
        , defaultRenaming
        )

-- | The version macros header the setup script is compiled with.
setupMacrosContents :: PackageIdentifier -> [(ComponentId, PackageId)] -> String
setupMacrosContents pkgId deps = generatePackageVersionMacros (pkgVersion pkgId) (map snd deps)

isBasePkgId :: PackageIdentifier -> Bool
isBasePkgId (PackageIdentifier pname _) = pname == mkPackageName "base"

--------------------------------------------------------------------------------

-- * Exported Utils

--------------------------------------------------------------------------------

{- FOURMOLU_DISABLE -}
annotateFailureNoLog :: (SomeException -> BuildFailureReason)
                     -> IO a -> IO a
annotateFailureNoLog annotate action =
  annotateFailure Nothing annotate action

annotateFailure :: Maybe FilePath
                -> (SomeException -> BuildFailureReason)
                -> IO a -> IO a
annotateFailure mlogFile annotate action =
  action `catches`
    -- It's not just IOException and ExitCode we have to deal with, there's
    -- lots, including exceptions from the hackage-security and tar packages.
    -- So we take the strategy of catching everything except async exceptions.
    [
      Handler $ \async -> throwIO (async :: SomeAsyncException)
    , Handler $ \other -> handler (other :: SomeException)
    ]
  where
    handler :: Exception e => e -> IO a
    handler = throwIO . BuildFailure mlogFile . annotate . toException

--------------------------------------------------------------------------------
-- * Other Utils
--------------------------------------------------------------------------------

withTempInstalledPackageInfoFile
  :: Logger
  -> FilePath
  -> (FilePath -> IO ())
  -> IO InstalledPackageInfo
withTempInstalledPackageInfoFile logger tempdir action =
  withTempDirectory tempdir "package-registration-" $ \dir -> do
    -- make absolute since @action@ will often change directory
    abs_dir <- canonicalizePath dir

    let pkgConfDest = abs_dir </> "pkgConf"
    action pkgConfDest

    readPkgConf "." pkgConfDest
  where
    pkgConfParseFailed :: String -> IO a
    pkgConfParseFailed perror =
      dieWithException $ PkgConfParseFailed perror

    readPkgConf :: FilePath -> FilePath -> IO InstalledPackageInfo
    readPkgConf pkgConfDir pkgConfFile = do
      pkgConfStr <- BS.readFile (pkgConfDir </> pkgConfFile)
      (warns, ipkg) <- case Installed.parseInstalledPackageInfo pkgConfStr of
        Left perrors -> pkgConfParseFailed $ unlines $ NE.toList perrors
        Right (warns, ipkg) -> return (warns, ipkg)

      unless (null warns) $
        logWarn logger $
          unlines warns

      return ipkg
