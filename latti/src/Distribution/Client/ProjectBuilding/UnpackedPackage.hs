{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# OPTIONS_GHC -Wno-redundant-constraints #-}

-- | This module exposes functions to build and register unpacked packages.
--
-- Mainly, unpacked packages are either:
--  * Built and registered in-place
--  * Built and installed
--
-- The two cases differ significantly for there to be a distinction.
-- For instance, we only care about file monitoring and re-building when dealing
-- with "inplace" registered packages, whereas for installed packages we don't.
--
-- Each phase of a package's build runs through Cabal's Setup interface, in
-- one of two ways the planner chose for the package ('SetupScriptStyle'):
-- directly in the Cabal library latti links, for Simple and Configure
-- packages whose spec version it knows, and otherwise through a Setup
-- executable compiled against the Cabal the solver picked. This module
-- reads that choice once, at configure, and runs the phases either way.
module Distribution.Client.ProjectBuilding.UnpackedPackage (
    buildInplaceUnpackedPackage,
    buildAndInstallUnpackedPackage,

    -- ** Auxiliary definitions
    buildAndRegisterUnpackedPackage,
    PackageBuildingPhase,

    -- ** Utilities
    annotateFailure,
    annotateFailureNoLog,
) where

import Distribution.Pretty (prettyShow)
import Distribution.Verbosity

import Distribution.Client.PackageHash (renderPackageHashInputs)
import Distribution.Client.ProjectBuilding.Types
import Distribution.Client.ProjectConfig.Types
import Distribution.Client.ProjectPlanning
import Distribution.Client.ProjectPlanning.Types
import Distribution.Client.RebuildMonad
import Distribution.Client.Store

import Distribution.Client.DistDirLayout
import Distribution.Client.FileMonitor
import qualified Distribution.Client.InLibrary as InLibrary
import Distribution.Client.SetupCompat (
    filterBuildFlags,
    filterConfigureFlags,
    filterCopyFlags,
    filterRegisterFlags,
    filterTestFlags,
 )
import Distribution.Client.SourceFiles
import Distribution.Client.SrcDist (allPackageSourceFiles)
import Distribution.Client.Types.BuildResults ( DocsResult(..), TestsResult(..) )
import Distribution.Client.Types.ConfiguredId ( ConfiguredId(..) )
import Distribution.Client.Types.ReadyPackage ( GenericReadyPackage(ReadyPackage) )
import Distribution.Client.Utils (
    ProgressPhase (..),
    makeRelativeToDirS,
    moreRecentFile,
    progressMessage,
    tryCanonicalizePath,
 )
import Latti.Directories ( defaultSetupExeCacheDir )

import qualified Distribution.Backpack as Backpack
import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import qualified Distribution.InstalledPackageInfo as Installed
import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Build.Macros ( generatePackageVersionMacros )
import Distribution.Simple.BuildPaths ( exeExtension )
import Distribution.Simple.Command (CommandUI (..), commandShowOptions)
import Distribution.Simple.Compiler
import qualified Distribution.Simple.Configure as Cabal
import qualified Distribution.Simple.InstallDirs as InstallDirs
import qualified Distribution.Simple.LocalBuildInfo as Cabal
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.PreProcess ( ppUnlit, runSimplePreProcessor )
import Distribution.Simple.Program
import Distribution.Simple.Program.Db
import Distribution.Simple.Program.Find ( programSearchPathAsPATHVar )
import Distribution.Simple.Program.GHC ( GhcMode (..), GhcOptions (..), renderGhcOptions )
import Distribution.Simple.Program.Run ( getEffectiveEnvironment )
import qualified Distribution.Simple.Program.Strip as Strip
import qualified Distribution.Simple.Register as Cabal
import qualified Distribution.Simple.Setup as Cabal
import Distribution.System (Platform, buildPlatform)
import Distribution.Types.BuildType
import Distribution.Types.ComponentName ( ComponentName(..) )
import Distribution.Types.LibraryName ( LibraryName(..) )
import Distribution.Types.ModuleRenaming (defaultRenaming)
import Distribution.Utils.NubList ( toNubListR )
import Language.Haskell.Extension (Extension (..), KnownExtension (..))

import Distribution.Client.Errors
import Distribution.ReadE ( runReadE )
import Distribution.Simple.Utils hiding (moreRecentFile)
import Distribution.Utils.Path hiding (
    (<.>),
    (</>),
 )
import qualified Distribution.Utils.Path as Cabal.Path
import Distribution.Version

import Distribution.Client.ProjectBuilding.PackageFileMonitor
import qualified Distribution.Solver.Types.ComponentDeps as CD

import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.Lazy.Char8 as LBS.Char8
import qualified Data.List.NonEmpty as NE
import qualified Data.Map.Lazy as Map

import Control.Concurrent.MVar (MVar, withMVar)
import Control.Concurrent.STM (TVar, atomically, modifyTVar, readTVarIO)
import Control.Exception (Exception (..), Handler (..), SomeAsyncException, SomeException, assert, catches, onException, throwIO)
import Data.IORef (newIORef, readIORef, writeIORef)
import System.Directory (canonicalizePath, createDirectoryIfMissing, doesDirectoryExist, doesFileExist, listDirectory)
import System.FilePath (dropDrive, normalise, takeDirectory, (<.>), (</>))
import System.IO (Handle, IOMode (AppendMode), hPutStr, withFile)
import System.Process (StdStream (..))
import qualified System.Process as Process

import Control.Monad (unless, when)
import Data.Foldable (traverse_)
import Data.Functor (void)
import Data.List (isPrefixOf)
import Data.Traversable (for)

-- | The phases of a package's build after configure, as the configure
-- phase hands them over. When the package runs in-library they close
-- over the 'Cabal.LocalBuildInfo' configure produced; when it runs
-- through a Setup executable, over that executable. The phases do not
-- know which.
data ConfiguredSetup = ConfiguredSetup
    { setupBuild :: IO [MonitorFilePath]
    -- ^ Build. Returns the files the build read, when it can tell: the
    -- in-library build does, a Setup executable does not.
    , setupCopy :: FilePath -> IO ()
    -- ^ Copy into this destination directory.
    , setupRegister :: FilePath -> IO ()
    -- ^ Write the package's registration file there.
    , setupTest :: IO ()
    }

-- | Each unpacked package is processed in the following phases:
--
-- * Configure phase
-- * Build phase
-- * Install phase (copy + register)
-- * Register phase
-- * Test phase
--
-- Depending on whether we are installing the package or building it inplace,
-- the phases will be carried out differently. For example, when installing,
-- the test and benchmark phases are ignored.
data PackageBuildingPhase r where
    PBConfigurePhase ::
        { runConfigure :: IO ConfiguredSetup
        , skipConfigure :: IO ConfiguredSetup
        -- ^ Pick up the previous configure instead of running one. Only an
        -- inplace build does this, when the package's configuration has
        -- not changed.
        } ->
        PackageBuildingPhase ConfiguredSetup
    PBBuildPhase :: {runBuild :: IO [MonitorFilePath]} -> PackageBuildingPhase ()
    PBInstallPhase ::
        { runCopy :: FilePath -> IO ()
        , runRegister ::
            PackageDBStackCWD ->
            Cabal.RegisterOptions ->
            IO InstalledPackageInfo
        , getInstalledPackageInfo :: IO InstalledPackageInfo
        -- ^ Compute the 'InstalledPackageInfo' from the build output,
        -- without registering with @ghc-pkg@. Deterministic.
        } ->
        PackageBuildingPhase ()
    PBTestPhase :: {runTest :: IO ()} -> PackageBuildingPhase ()

-- | Structures the phases of building and registering a package amongst others
-- (see t'PackageBuildingPhase'). Delegates logic specific to a certain
-- building style (notably, inplace vs install) to the delegate function that
-- receives as an argument t'PackageBuildingPhase')
buildAndRegisterUnpackedPackage ::
    Verbosity ->
    DistDirLayout ->
    StoreDirLayout ->
    BuildTimeSettings ->
    -- | Serialises registration
    MVar () ->
    -- | Serialises access to the setup executable cache
    MVar () ->
    ElaboratedSharedConfig ->
    ElaboratedInstallPlan ->
    ElaboratedReadyPackage ->
    -- | Running 'InstalledPackageIndex', updated as @cabal-install@ registers
    -- packages
    TVar InstalledPackageIndex ->
    SymbolicPath CWD (Dir Pkg) ->
    SymbolicPath Pkg (Dir Dist) ->
    -- | The path to an /initialized/ log file
    Maybe FilePath ->
    (forall r. PackageBuildingPhase r -> IO r) ->
    IO ()
buildAndRegisterUnpackedPackage
    verbosity
    distDirLayout@DistDirLayout{distTempDirectory}
    storeDirLayout
    BuildTimeSettings{buildSettingKeepTempFiles}
    registerLock
    cacheLock
    pkgshared@ElaboratedSharedConfig
        { pkgConfigCompiler = compiler
        , pkgConfigPlatform = platform
        , pkgConfigCompilerProgs = progdb
        }
    plan
    rpkg@(ReadyPackage pkg)
    ipiTVar
    srcdir
    builddir
    mlogFile
    delegate = do
        -- Configure phase. How this package's Setup runs is the planner's
        -- decision, 'elabSetupScriptStyle', and this is the one place
        -- that reads it: in-library for a Simple or Configure package
        -- whose spec version latti knows, through a Setup executable for
        -- the rest. The phases after configure are the same either way.
        configured <-
            delegate $ case elabSetupScriptStyle pkg of
                SetupNonCustomInternalLib ->
                    PBConfigurePhase
                        { runConfigure =
                            annotateFailure mlogFile ConfigureFailed $
                                inLibrary <$> configureInLibrary
                        , skipConfigure =
                            inLibrary <$> previousInLibraryConfigure
                        }
                _ ->
                    PBConfigurePhase
                        { runConfigure =
                            annotateFailure mlogFile ConfigureFailed $ do
                                exe <- compileSetup
                                flags <- configureFlags
                                runSetup
                                    exe
                                    configureCommand
                                    Cabal.configCommonFlags
                                    (filterConfigureFlags flags cabalLibVersion)
                                    configureArgs
                                return (external exe)
                        , skipConfigure =
                            annotateFailure mlogFile ConfigureFailed $
                                external <$> compileSetup
                        }

        -- Build phase
        delegate $
            PBBuildPhase $
                annotateFailure mlogFile BuildFailed $
                    setupBuild configured

        -- Install phase
        let getIpkg = do
                -- Grab and modify the InstalledPackageInfo. We decide what
                -- the installed package id is, not the build system.
                ipkg0 <-
                    withTempInstalledPackageInfoFile
                        verbosity
                        distTempDirectory
                        (setupRegister configured)
                return ipkg0{Installed.installedUnitId = uid}
        delegate $
            PBInstallPhase
                { runCopy = \destdir ->
                    annotateFailure mlogFile InstallFailed $
                        setupCopy configured destdir
                , runRegister = \pkgDBStack registerOpts ->
                    annotateFailure mlogFile InstallFailed $ do
                        -- We register ourselves, rather than via Setup.hs.
                        ipkg <- getIpkg
                        withMVar registerLock $ \() ->
                            Cabal.registerPackage
                                verbosity
                                compiler
                                progdb
                                Nothing
                                (coercePackageDBStack pkgDBStack)
                                ipkg
                                registerOpts
                        return ipkg
                , getInstalledPackageInfo = getIpkg
                }

        -- Test phase
        whenTest
            $ delegate
            $ PBTestPhase
            $ annotateFailure mlogFile TestsFailed
            $ setupTest configured

        return ()
      where
        uid = installedUnitId rpkg
        pkgid = packageId rpkg

        whenTest action
            | null (elabTestTargets pkg) = return ()
            | otherwise = action

        -- The Cabal the planner chose for this package's Setup: the one
        -- latti links when it runs in-library, the solver's pick otherwise
        -- ('packageSetupScriptSpecVersion'). It fixes the Setup command
        -- line, so the flags of an external Setup are filtered for it.
        cabalLibVersion = elabSetupScriptCliVersion pkg

        -- Configure's configure script can only affect the main library
        -- and the executables, through their .buildinfo files, so only
        -- those components run it: the other components of a Configure
        -- package are built as Simple.
        buildType = case (PD.buildType (elabPkgDescription pkg), isMainLibOrExeComponent) of
            (Configure, False) -> Simple
            (bt, _) -> bt
        isMainLibOrExeComponent = case elabPkgOrComp pkg of
            -- A package built all together has at least a library or an
            -- executable.
            ElabPackage _ -> True
            ElabComponent ElaboratedComponent{compSolverName = CD.ComponentLib} -> True
            ElabComponent ElaboratedComponent{compSolverName = CD.ComponentExe _} -> True
            -- SubLib, FLib, Test, Bench or Setup.
            ElabComponent _ -> False

        -- The build tools the plan provides go on the PATH of every Setup
        -- phase, ahead of extra-prog-path: that one overrides the normal
        -- PATH but not them. Their data directories go in the environment.
        extraPathEnv = elabExeDependencyPaths pkg ++ cfgProgramPathExtra (elabConfiguration pkg)
        extraEnvOverrides = dataDirsEnvironmentForPlan distDirLayout plan

        mbWorkDir = Just srcdir
        commonFlags targets =
            setupHsCommonFlags verbosity mbWorkDir builddir targets buildSettingKeepTempFiles

        configureCommand = Cabal.configureCommand defaultProgramDb
        configureFlags =
            setupHsConfigureFlags
                (fmap makeSymbolicPath . canonicalizePath)
                storeDirLayout
                plan
                rpkg
                pkgshared
                (commonFlags configureArgs)
        configureArgs = setupHsConfigureArgs pkg

        buildCommand = Cabal.buildCommand defaultProgramDb
        buildFlags = setupHsBuildFlags pkg pkgshared (commonFlags buildArgs)
        buildArgs = setupHsBuildArgs pkg

        copyFlags destdir = setupHsCopyFlags pkg pkgshared (commonFlags copyArgs) destdir
        -- In theory, we could want to copy less things than those that were
        -- built, but instead, we simply copy the targets that were built.
        copyArgs = buildArgs

        registerFlags pkgConfDest =
            setupHsRegisterFlags pkg pkgshared (commonFlags []) pkgConfDest

        testCommand = Cabal.testCommand
        testFlags = setupHsTestFlags pkg (commonFlags testArgs)
        testArgs = setupHsTestArgs pkg

        -- Every phase appends to the build log, when there is one, and
        -- its Setup writes there too.
        withLogging :: (Verbosity -> Maybe Handle -> IO r) -> IO r
        withLogging action =
            case mlogFile of
                Nothing -> action verbosity Nothing
                Just logFile -> withFile logFile AppendMode $ \h ->
                    action (setVerbosityHandles (Just h) verbosity) (Just h)

        -- In-library ---------------------------------------------------

        inLibrary :: Cabal.LocalBuildInfo -> ConfiguredSetup
        inLibrary lbi =
            ConfiguredSetup
                { setupBuild = withLogging $ \v _ ->
                    InLibrary.build (verbosityHandles v) buildFlags lbi buildArgs
                , setupCopy = \destdir -> withLogging $ \v _ ->
                    InLibrary.copy (verbosityHandles v) (copyFlags destdir) lbi copyArgs
                , setupRegister = \pkgConfDest -> withLogging $ \_ _ ->
                    InLibrary.register (registerFlags pkgConfDest) lbi []
                , setupTest = withLogging $ \v _ ->
                    InLibrary.test (verbosityHandles v) testFlags lbi testArgs
                }

        configureInLibrary :: IO Cabal.LocalBuildInfo
        configureInLibrary = withLogging $ \v _ -> do
            debug v $ "Using in-library setup method with build-type " ++ show buildType
            flags <- configureFlags
            let verbHandles = verbosityHandles v
            -- Start from the pre-configured compiler ProgramDb, augmented
            -- with all builtin programs (restored as unconfigured).
            -- This ensures:
            --   (a) configureAllKnownPrograms inside configureFinal skips
            --       compiler programs (already configured at project level),
            --   (b) builtin preprocessors like alex and happy are present as
            --       unconfigured programs, so configureFinal's
            --       configureAllKnownPrograms can find them using the
            --       per-package search path (respecting extra-prog-path).
            -- See (1) in Note [Constructing the ProgramDb].

            -- Apply per-package user-supplied program args/paths.
            -- See (2)(a) in Note [Constructing the ProgramDb]
            baseProgDb <-
                -- Use 'mkProgramDb' to pass user-supplied per-package
                -- program options (--PROG-options=...).
                Cabal.mkProgramDb verbHandles flags (restoreProgramDb builtinPrograms progdb)
            setupProgDb <-
                prependProgramSearchPath v extraPathEnv extraEnvOverrides baseProgDb
            -- Read the project InstalledPackageIndex to avoid needing to
            -- query @ghc-pkg@ to obtain it. See (ProjIPI3) in
            -- Note [Per-project InstalledPackageIndex] in
            -- Distribution.Client.ProjectBuilding.
            ipi <- readTVarIO ipiTVar
            lbi0 <-
                InLibrary.configure
                    ( InLibrary.libraryConfigureInputsFromElabPackage
                        verbHandles
                        buildType
                        setupProgDb
                        pkgshared
                        rpkg
                        ipi
                        configureArgs
                    )
                    flags
            -- See (2)(b) in Note [Constructing the ProgramDb]
            progs1 <- updatePathProgDb v (Cabal.withPrograms lbi0)
            let lbi = lbi0{Cabal.withPrograms = progs1}
            -- Write the LocalBuildInfo to disk, for a later run that skips
            -- configure ('previousInLibraryConfigure').
            Cabal.writePersistBuildConfig mbWorkDir builddir lbi
            return lbi

        -- The 'Cabal.LocalBuildInfo' of the configure being skipped. That
        -- configure ran in-library against this same Cabal: the planner's
        -- choice is part of the plan node the package's file monitor
        -- compares, so a different choice reconfigures instead.
        previousInLibraryConfigure :: IO Cabal.LocalBuildInfo
        previousInLibraryConfigure = do
            lbi <- Cabal.getPersistBuildConfig mbWorkDir builddir
            -- Restore info about unconfigured programs, since it is not
            -- serialized.
            return
                lbi
                    { Cabal.withPrograms =
                        restoreProgramDb builtinPrograms (Cabal.withPrograms lbi)
                    }

        -- Setup executable ---------------------------------------------

        external :: FilePath -> ConfiguredSetup
        external exe =
            ConfiguredSetup
                { setupBuild =
                    [] <$ runSetup exe buildCommand Cabal.buildCommonFlags
                        (filterBuildFlags buildFlags cabalLibVersion)
                        buildArgs
                , setupCopy = \destdir ->
                    runSetup exe Cabal.copyCommand Cabal.copyCommonFlags
                        (filterCopyFlags (copyFlags destdir) cabalLibVersion)
                        copyArgs
                , setupRegister = \pkgConfDest ->
                    runSetup exe Cabal.registerCommand Cabal.registerCommonFlags
                        (filterRegisterFlags (registerFlags pkgConfDest) cabalLibVersion)
                        []
                , setupTest =
                    runSetup exe testCommand Cabal.testCommonFlags
                        (filterTestFlags testFlags cabalLibVersion)
                        testArgs
                }

        compileSetup :: IO FilePath
        compileSetup = withLogging $ \v h ->
            compileSetupExecutable v h scriptOptions pkgid buildType

        runSetup ::
            FilePath ->
            CommandUI flags ->
            (flags -> Cabal.CommonSetupFlags) ->
            flags ->
            [String] ->
            IO ()
        runSetup exe cmd getCommonFlags flags args = withLogging $ \v h ->
            runSetupExecutable v h scriptOptions exe cmd getCommonFlags flags args

        scriptOptions =
            SetupScriptOptions
                { useCabalLibVersion = cabalLibVersion
                , useCompiler = compiler
                , usePlatform = platform
                , usePackageDB = elabPackageDBStack pkgshared pkg
                , useProgramDb = progdb
                , useDistPref = builddir
                , useWorkingDir = srcdir
                , useExtraPathEnv = extraPathEnv
                , useExtraEnvOverrides = extraEnvOverrides
                , useDependencies =
                    [ (cid, srcid)
                    | ConfiguredId srcid (Just (CLibName LMainLibName)) cid <-
                        elabSetupDependencies pkg
                    ]
                , useVersionMacros = elabSetupScriptStyle pkg == SetupCustomExplicitDeps
                , setupCacheLock = cacheLock
                }

{- Note [Constructing the ProgramDb]
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
When using the in-library method for configuring a package, we want to start off
with the information cabal-install already has in hand, such as the compiler.
Specifically, we skip 'Cabal.Distribution.Simple.preConfigurePackage', which
includes the call to 'configCompilerEx'.

To obtain a program database with all the required information, we do a few
things:

  (1) We retrieve the pre-configured compiler program database (typically
      containing ghc, ghc-pkg, haddock, and toolchain programs such as ar, ld),
      and restore all builtin programs (alex, happy, hsc2hs, ...) as unconfigured
      entries on top of it.

      This serves two purposes:

        (a) The compiler programs (ghc, ghc-pkg, haddock, hsc2hs, ...) that were
            already configured at the project level appear in 'configuredProgs'.
            The 'configureAllKnownPrograms' call inside the Cabal per-package
            'configureFinal' skips them, saving redundant work.

        (b) Builtin preprocessors (e.g. alex, happy) are NOT configured at the
            project level; restoring them here means the call to
            'configureAllKnownPrograms' in 'configureFinal' can find them using
            the per-package search path (including 'extra-prog-path').

  (2)
    (a) When building a package with internal build tools, we must ensure that
        these build tools are available in PATH, with appropriate environment
        variable overrides for their data directory. To do this, we call
        'prependProgramSearchPath'.

    (b) Moreover, these programs must be available in the search paths for the
        compiler itself, in case they are run at compile-time (e.g. with a Template
        Haskell splice). We achieve this using 'updatePathProgDb'.
-}

--------------------------------------------------------------------------------

-- * Setup executables

--------------------------------------------------------------------------------

-- | What compiling and running a package's Setup executable needs, read
-- off the plan node in 'buildAndRegisterUnpackedPackage'. Every field
-- that cabal-install left optional for its other commands is plain here:
-- the compiler, the platform and the working directory are always known,
-- the setup dependencies always come from the solver, and the setup cache
-- is always shared between parallel builds.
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
    , useDependencies :: [(ComponentId, PackageId)]
    -- ^ The dependencies to compile Setup.hs against, and the only ones:
    -- other packages in the environment are hidden. They are the solver's
    -- setup dependencies, explicit or implicit ('mkDefaultSetupDeps'). The
    -- implicit ones are meant to cover everything a legacy Setup.hs needs;
    -- letting the compiler pick up other packages would mean giving the
    -- Setup access to all of the store and local package dbs.
    , useVersionMacros :: Bool
    -- ^ Compile Setup.hs with CPP version macros for its dependencies.
    -- On when the package declares explicit setup dependencies.
    , setupCacheLock :: MVar ()
    -- ^ Serialises access to the setup cache between parallel builds.
    --
    -- Note: setup exe cache
    ------------------------
    -- Compiling the setup script each time adds noticeable overhead, so
    -- the Simple and Configure Setups, which are generic, are kept in a
    -- shared cache under latti's cache root: one executable for each
    -- (compiler, platform, Cabal version). The Custom and Hooks Setups are
    -- the package's own and are compiled anew.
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
    Verbosity ->
    -- | Where the Setup's output goes; 'Nothing' inherits ours.
    Maybe Handle ->
    SetupScriptOptions ->
    FilePath ->
    CommandUI flags ->
    (flags -> Cabal.CommonSetupFlags) ->
    flags ->
    [String] ->
    IO ()
runSetupExecutable verbosity mLogHandle options path cmd getCommonFlags flags extraArgs = do
    -- The 'setupWorkingDir' flag corresponds to a global argument which needs to
    -- be passed before the individual command (e.g. 'configure' or 'build').
    let globalFlags = mempty{Cabal.globalWorkingDir = Cabal.setupWorkingDir (getCommonFlags flags)}
        args =
            verbosityHack (useCabalLibVersion options) $
                commandShowOptions (Cabal.globalCommand []) globalFlags
                    ++ (commandName cmd : commandShowOptions cmd flags ++ extraArgs)

    info verbosity $ unwords (path : args)
    case mLogHandle of
        Nothing -> return ()
        Just logHandle -> info verbosity $ "Redirecting build log to " ++ show logHandle

    progDb <-
        prependProgramSearchPath
            verbosity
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

    let loggingHandle = maybe Inherit UseHandle mLogHandle
        cp =
            (proc path args)
                { Process.cwd = Just (getSymbolicPath (useWorkingDir options))
                , Process.env = env
                , Process.std_out = loggingHandle
                , Process.std_err = loggingHandle
                , -- Setup scripts are never interactive: they run as background
                  -- tasks of the build, so ctrl+c is ours to handle.
                  Process.delegate_ctlc = False
                }
    maybeExit $ rawSystemProc verbosity cp

-- | This is a horrible hack to make sure passing fancy verbosity
-- flags (e.g., @-v'info +callstack'@) doesn't break horribly on
-- old Setup.  We can't do it in 'filterConfigureFlags' because
-- verbosity applies to ALL commands.
verbosityHack :: Version -> [String] -> [String]
verbosityHack ver args0
    | ver >= mkVersion [2, 1] = args0
    | otherwise = go args0
  where
    go (('-' : 'v' : rest) : args)
        | Just rest' <- munch rest = ("-v" ++ rest') : go args
    go (('-' : '-' : 'v' : 'e' : 'r' : 'b' : 'o' : 's' : 'e' : '=' : rest) : args)
        | Just rest' <- munch rest = ("--verbose=" ++ rest') : go args
    go ("--verbose" : rest : args)
        | Just rest' <- munch rest = "--verbose" : rest' : go args
    go rest@("--" : _) = rest
    go (arg : args) = arg : go args
    go [] = []

    munch rest =
        case runReadE flagToVerbosity rest of
            Right v
                | ver < mkVersion [2, 0]
                , verboseHasFlags v ->
                    -- We could preserve the prefix, but since we're assuming
                    -- it's Cabal's verbosity flag, we can assume that
                    -- any format is OK
                    Just (showForCabal (verboseNoFlags v))
                | ver < mkVersion [2, 1]
                , isVerboseTimestamp v ->
                    -- +timestamp wasn't yet available in Cabal-2.0.0
                    Just (showForCabal (verboseNoTimestamp v))
            _ -> Nothing

-- | The Setup executable for a package, compiled if it is out of date:
-- from the package's own Setup.hs for Custom, from a generated Setup.hs
-- that imports the package's SetupHooks.hs for Hooks, and for the other
-- build types taken from the shared cache of generic Setup executables.
compileSetupExecutable ::
    Verbosity ->
    -- | Where the compiler's output goes; 'Nothing' inherits ours.
    Maybe Handle ->
    SetupScriptOptions ->
    PackageIdentifier ->
    BuildType ->
    IO FilePath
compileSetupExecutable verbosity mLogHandle options pkgId bt = do
    debug verbosity $ "Using external setup method with build-type " ++ show bt
    createDirectoryIfMissingVerbose verbosity True $ i (setupDir options)
    debug verbosity $ "Using Cabal library version " ++ prettyShow version
    updateSetupScript verbosity options version bt
    -- 'compileSetupScript' recompiles when this file is newer than the
    -- executable.
    writeFile (i (setupVersionFile options)) (show version ++ "\n")
    exePath <-
        if bt == Simple || bt == Configure
            then getCachedSetupExecutable verbosity mLogHandle pkgId bt options
            else compileSetupScript verbosity mLogHandle pkgId bt options False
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
updateSetupScript :: Verbosity -> SetupScriptOptions -> Version -> BuildType -> IO ()
updateSetupScript verbosity options _ Custom = do
    useHs <- doesFileExist customSetupHs
    useLhs <- doesFileExist customSetupLhs
    unless (useHs || useLhs) $
        dieWithException verbosity UpdateSetupScript
    let src = if useHs then customSetupHs else customSetupLhs
    srcNewer <- src `moreRecentFile` i (setupHs options)
    when srcNewer $
        if useHs
            then copyFileVerbose verbosity src (i (setupHs options))
            else runSimplePreProcessor ppUnlit src (i (setupHs options)) verbosity
  where
    customSetupHs = workingDir options </> "Setup.hs"
    customSetupLhs = workingDir options </> "Setup.lhs"
    i = interpretSymbolicPath (Just (useWorkingDir options))
updateSetupScript verbosity options cabalLibVersion Hooks = do
    let customSetupHooks = workingDir options </> "SetupHooks.hs"
    useHs <- doesFileExist customSetupHooks
    unless useHs $
        die' verbosity "Using 'build-type: Hooks' but there is no SetupHooks.hs file."
    copyFileVerbose verbosity customSetupHooks (i (setupHooks options))
    rewriteFileLBS verbosity (i (setupHs options)) (buildTypeScript Hooks cabalLibVersion)
  where
    i = interpretSymbolicPath (Just (useWorkingDir options))
updateSetupScript verbosity options cabalLibVersion bt' =
    rewriteFileLBS verbosity (i (setupHs options)) (buildTypeScript bt' cabalLibVersion)
  where
    i = interpretSymbolicPath (Just (useWorkingDir options))

-- | The source code for a non-Custom 'Setup' executable.
buildTypeScript :: BuildType -> Version -> LBS.ByteString
buildTypeScript bt cabalLibVersion = "{-# LANGUAGE NoImplicitPrelude #-}\n" <> case bt of
    Simple -> "import Distribution.Simple; main = defaultMain\n"
    Configure
        | cabalLibVersion >= mkVersion [3, 13, 0] ->
            "import Distribution.Simple; main = defaultMainWithSetupHooks autoconfSetupHooks\n"
        | cabalLibVersion >= mkVersion [1, 3, 10] ->
            "import Distribution.Simple; main = defaultMainWithHooks autoconfUserHooks\n"
        | otherwise ->
            "import Distribution.Simple; main = defaultMainWithHooks defaultUserHooks\n"
    Make -> error "buildtypeScript Make is no longer supported"
    Hooks
        | cabalLibVersion >= mkVersion [3, 13, 0] ->
            "import Distribution.Simple; import SetupHooks; main = defaultMainWithSetupHooks setupHooks\n"
        | otherwise ->
            error "buildTypeScript Hooks with Cabal < 3.13"
    Custom -> error "buildTypeScript Custom"

-- | Look up the executable in the cache; update the cache if the executable
-- is not found.
getCachedSetupExecutable ::
    Verbosity ->
    Maybe Handle ->
    PackageIdentifier ->
    BuildType ->
    SetupScriptOptions ->
    IO FilePath
getCachedSetupExecutable verbosity mLogHandle pkgId bt options = do
    setupCacheDir <- defaultSetupExeCacheDir
    let cachedSetupProgFile =
            setupCacheDir
                </> ( "setup-"
                        ++ show bt
                        ++ "-Cabal-"
                        ++ prettyShow (useCabalLibVersion options)
                        ++ "-"
                        ++ prettyShow platform
                        ++ "-"
                        ++ prettyShow (compilerId (useCompiler options))
                    )
                <.> exeExtension buildPlatform
    cachedSetupExists <- doesFileExist cachedSetupProgFile
    if cachedSetupExists
        then
            debug verbosity $
                "Found cached setup executable: " ++ cachedSetupProgFile
        else criticalSection' $ do
            -- The cache may have been populated while we were waiting.
            cachedSetupExists' <- doesFileExist cachedSetupProgFile
            if cachedSetupExists'
                then
                    debug verbosity $
                        "Found cached setup executable: " ++ cachedSetupProgFile
                else do
                    debug verbosity "Setup executable not found in the cache."
                    src <- compileSetupScript verbosity mLogHandle pkgId bt options True
                    createDirectoryIfMissingVerbose verbosity True setupCacheDir
                    installExecutableFile verbosity src cachedSetupProgFile
                    -- Add the relevant PATH overrides for the package to the
                    -- program database.
                    setupProgDb <-
                        prependProgramSearchPath
                            verbosity
                            (useExtraPathEnv options)
                            (useExtraEnvOverrides options)
                            (useProgramDb options)
                            >>= configureAllKnownPrograms verbosity
                    Strip.stripExe
                        verbosity
                        platform
                        setupProgDb
                        cachedSetupProgFile
    return cachedSetupProgFile
  where
    platform = usePlatform options
    criticalSection' = withMVar (setupCacheLock options) . const

setupDir :: SetupScriptOptions -> SymbolicPath Pkg (Dir setup)
setupDir opts = useDistPref opts Cabal.Path.</> makeRelativePathEx "setup"
setupVersionFile :: SetupScriptOptions -> SymbolicPath Pkg File
setupVersionFile opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("setup" <.> "version")
setupHs, setupHooks, setupProgFile :: SetupScriptOptions -> SymbolicPath Pkg File
setupHs opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("setup" <.> "hs")
setupHooks opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("SetupHooks" <.> "hs")
setupProgFile opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("setup" <.> exeExtension buildPlatform)

-- | Compile the Setup.hs of the setup directory into the Setup executable,
-- when it or the Cabal version is newer than the executable, or when told
-- to. Currently this is GHC only. It should really be generalised.
compileSetupScript ::
    Verbosity ->
    Maybe Handle ->
    PackageIdentifier ->
    BuildType ->
    SetupScriptOptions ->
    Bool ->
    IO FilePath
compileSetupScript verbosity mLogHandle pkgId bt options forceCompile = do
    setupHsNewer <- i (setupHs options) `moreRecentFile` i outPath
    cabalVersionNewer <- i (setupVersionFile options) `moreRecentFile` i outPath
    when (setupHsNewer || cabalVersionNewer || forceCompile) $ do
        debug verbosity "Setup executable needs to be updated, compiling..."
        pkgDbs <- traverse (traverse (makeRelativeToDirS mbWorkDir)) (coercePackageDBStack (usePackageDB options))
        let addRenaming (ipid, _) =
                -- Assert 'DefUnitId' invariant
                ( Backpack.DefiniteUnitId (unsafeMkDefUnitId (newSimpleUnitId ipid))
                , defaultRenaming
                )
            cppMacrosFile = setupDir options Cabal.Path.</> makeRelativePathEx "setup_macros.h"
            ghcOptions =
                mempty
                    { -- Respect -v0, but don't crank up verbosity on GHC if
                      -- Cabal verbosity is requested. For that, use
                      -- --ghc-option=-v instead!
                      ghcOptVerbosity = Cabal.Flag $ min (verbosityLevel verbosity) Normal
                    , ghcOptMode = Cabal.Flag GhcModeMake
                    , ghcOptInputFiles = toNubListR [setupHs options]
                    , ghcOptOutputFile = Cabal.Flag outPath
                    , ghcOptObjDir = Cabal.Flag (setupDir options)
                    , ghcOptHiDir = Cabal.Flag (setupDir options)
                    , ghcOptSourcePathClear = Cabal.Flag True
                    , ghcOptSourcePath = case bt of
                        Custom -> toNubListR [sameDirectory]
                        Hooks -> toNubListR [sameDirectory]
                        _ -> mempty
                    , ghcOptPackageDBs = pkgDbs
                    , ghcOptHideAllPackages = Cabal.Flag True
                    , ghcOptCabal = Cabal.Flag True
                    , -- The setup dependencies are exclusive: only the given ones
                      -- can be used.
                      ghcOptPackages = toNubListR $ map addRenaming deps
                    , -- With 'useVersionMacros', use a version CPP macros .h file.
                      ghcOptCppIncludes =
                        toNubListR
                            [ cppMacrosFile
                            | useVersionMacros options
                            ]
                    , ghcOptExtra = ["-threaded"]
                    , ghcOptExtensions =
                        toNubListR $
                            [ DisableExtension ImplicitPrelude
                            | not $ bt == Custom || any (isBasePkgId . snd) deps
                            ]
                    , -- Pass -WNoImplicitPrelude to avoid depending on base
                      -- when compiling a simple Setup.hs file.
                      ghcOptExtensionMap = Map.fromList . compilerExtensions $ compiler
                    }
            ghcCmdLine = renderGhcOptions compiler (usePlatform options) ghcOptions
        when (useVersionMacros options) $
            rewriteFileEx verbosity (i cppMacrosFile) $
                generatePackageVersionMacros (pkgVersion pkgId) (map snd deps)
        case mLogHandle of
            Nothing -> runDbProgramCwd verbosity mbWorkDir ghcProgram progdb ghcCmdLine
            -- If build logging is enabled, redirect compiler output to
            -- the log file.
            Just logHandle -> do
                output <-
                    getDbProgramOutputCwd
                        verbosity
                        mbWorkDir
                        ghcProgram
                        progdb
                        ghcCmdLine
                hPutStr logHandle output
    return $ i outPath
  where
    outPath = setupProgFile options
    compiler = useCompiler options
    progdb = useProgramDb options
    deps = useDependencies options
    mbWorkDir = Just (useWorkingDir options)
    -- See Note [Symbolic paths] in Distribution.Utils.Path
    i :: SymbolicPathX allowAbs Pkg to -> FilePath
    i = interpretSymbolicPath mbWorkDir

isBasePkgId :: PackageIdentifier -> Bool
isBasePkgId (PackageIdentifier pname _) = pname == mkPackageName "base"

--------------------------------------------------------------------------------

-- * Build Inplace

--------------------------------------------------------------------------------

buildInplaceUnpackedPackage ::
    Verbosity ->
    DistDirLayout ->
    StoreDirLayout ->
    BuildTimeSettings ->
    MVar () ->
    MVar () ->
    ElaboratedSharedConfig ->
    ElaboratedInstallPlan ->
    ElaboratedReadyPackage ->
    TVar InstalledPackageIndex ->
    BuildStatusRebuild ->
    SymbolicPath CWD (Dir Pkg) ->
    SymbolicPath Pkg (Dir Dist) ->
    IO BuildResult
buildInplaceUnpackedPackage
    verbosity
    distDirLayout@DistDirLayout{distPackageCacheDirectory}
    storeDirLayout
    buildSettings
    registerLock
    cacheLock
    pkgshared
    plan
    rpkg@(ReadyPackage pkg)
    ipiTVar
    buildStatus
    srcdir
    builddir = do
        -- TODO: [code cleanup] there is duplication between the
        --      distdirlayout and the builddir here builddir is not
        --      enough, we also need the per-package cachedir
        createDirectoryIfMissingVerbose verbosity True $ interpretSymbolicPath (Just srcdir) builddir
        createDirectoryIfMissingVerbose
            verbosity
            True
            (distPackageCacheDirectory dparams)

        buildAndRegisterUnpackedPackage
            verbosity
            distDirLayout
            storeDirLayout
            buildSettings
            registerLock
            cacheLock
            pkgshared
            plan
            rpkg
            ipiTVar
            srcdir
            builddir
            Nothing -- no log file for inplace builds!
            $ \case
                PBConfigurePhase{runConfigure, skipConfigure} ->
                    case buildStatus of
                        BuildStatusConfigure _ -> do
                            configured <- runConfigure
                            invalidatePackageRegFileMonitor packageFileMonitor
                            updatePackageConfigFileMonitor packageFileMonitor (getSymbolicPath srcdir) pkg
                            return configured
                        _ -> skipConfigure
                PBBuildPhase{runBuild} ->
                    whenRebuild $ withFileMonitor runBuild
                PBInstallPhase{runCopy = _runCopy, runRegister} -> do
                    -- PURPOSELY omitted: no copy!

                    whenReRegister $ do
                        -- Register locally
                        mipkg <-
                            if elabRequiresRegistration pkg
                                then do
                                    ipkg <-
                                        runRegister
                                            (elabPackageDBStack pkgshared pkg)
                                            Cabal.defaultRegisterOptions
                                    -- Keep the per-project running InstalledPackageIndex up to date.
                                    -- See (ProjIPI2) from Note [Per-project InstalledPackageIndex]
                                    -- in Distribution.Client.ProjectBuilding.
                                    atomically $ modifyTVar ipiTVar (PackageIndex.insert ipkg)
                                    return (Just ipkg)
                                else return Nothing

                        updatePackageRegFileMonitor packageFileMonitor (getSymbolicPath srcdir) mipkg
                PBTestPhase{runTest} -> runTest

        return
            BuildResult
                { buildResultDocs = docsResult
                , buildResultTests = testsResult
                , buildResultLogFile = Nothing
                }
      where
        docsResult = DocsNotTried
        testsResult = TestsNotTried
        buildResult :: BuildResultMisc
        buildResult = (docsResult, testsResult)

        dparams = elabDistDirParams pkgshared pkg

        packageFileMonitor = newPackageFileMonitor pkgshared distDirLayout dparams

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
                    execRebuild (getSymbolicPath srcdir) (needElaboratedConfiguredPackage pkg)
                listSdist =
                    fmap (map monitorFileHashed) $
                        allPackageSourceFiles verbosity (getSymbolicPath srcdir)
                ifNullThen m m' = do
                    xs <- m
                    if null xs then m' else return xs
            monitors <- case PD.buildType (elabPkgDescription pkg) of
                Simple -> listSimple
                Hooks -> listSdist `ifNullThen` listSimple
                _
                    | elabSetupScriptCliVersion pkg >= mkVersion [1, 17] ->
                        listSdist `ifNullThen` listSimple
                    | otherwise ->
                        listSimple

            let dep_monitors =
                    map monitorFileHashed $
                        elabInplaceDependencyBuildCacheFiles
                            distDirLayout
                            pkgshared
                            plan
                            pkg
            updatePackageBuildFileMonitor
                packageFileMonitor
                (getSymbolicPath srcdir)
                timestamp
                pkg
                buildStatus
                (monitors ++ monitors' ++ dep_monitors)
                buildResult

        whenRebuild, whenReRegister :: IO () -> IO ()
        whenRebuild action
            | null (elabBuildTargets pkg)
            , -- NB: we have to build the test/bench suite!
              null (elabTestTargets pkg)
            , null (elabBenchTargets pkg) =
                return ()
            | otherwise = action

        whenReRegister action =
            case buildStatus of
                -- We registered the package already.
                -- No need to update ipiTVar: the InstalledPackageInfo for this package
                -- was picked up at startup.
                -- See Note [Per-project InstalledPackageIndex] in Distribution.Client.ProjectBuilding.
                BuildStatusBuild (Just _) _ ->
                    info verbosity "whenReRegister: previously registered"
                -- There is nothing to register
                _
                    | null (elabBuildTargets pkg) ->
                        info verbosity "whenReRegister: nothing to register"
                    | otherwise -> action

--------------------------------------------------------------------------------

-- * Build and Install

--------------------------------------------------------------------------------

buildAndInstallUnpackedPackage ::
    Verbosity ->
    DistDirLayout ->
    StoreDirLayout ->
    BuildTimeSettings ->
    MVar () ->
    MVar () ->
    ElaboratedSharedConfig ->
    ElaboratedInstallPlan ->
    ElaboratedReadyPackage ->
    TVar InstalledPackageIndex ->
    SymbolicPath CWD (Dir Pkg) ->
    SymbolicPath Pkg (Dir Dist) ->
    IO BuildResult
buildAndInstallUnpackedPackage
    verbosity
    distDirLayout
    storeDirLayout@StoreDirLayout
        { storePackageDBStack
        }
    buildSettings@BuildTimeSettings{buildSettingNumJobs, buildSettingLogFile}
    registerLock
    cacheLock
    pkgshared@ElaboratedSharedConfig
        { pkgConfigCompiler = compiler
        , pkgConfigPlatform = platform
        }
    plan
    rpkg@(ReadyPackage pkg)
    ipiTVar
    srcdir
    builddir = do
        createDirectoryIfMissingVerbose verbosity True (interpretSymbolicPath (Just srcdir) builddir)

        -- TODO: [code cleanup] deal consistently with talking to older
        --      Setup.hs versions, much like we do for ghc, with a proper
        --      options type and rendering step which will also let us
        --      call directly into the lib, rather than always going via
        --      the lib's command line interface, which would also allow
        --      passing data like installed packages, compiler, and
        --      program db for a quicker configure.

        -- TODO: [required feature] docs and tests
        -- TODO: [required feature] sudo re-exec

        initLogFile

        buildAndRegisterUnpackedPackage
            verbosity
            distDirLayout
            storeDirLayout
            buildSettings
            registerLock
            cacheLock
            pkgshared
            plan
            rpkg
            ipiTVar
            srcdir
            builddir
            mlogFile
            $ \case
                PBConfigurePhase{runConfigure} -> do
                    noticeProgress ProgressStarting
                    runConfigure
                PBBuildPhase{runBuild} -> do
                    noticeProgress ProgressBuilding
                    _monitors <- runBuild
                    return ()
                PBInstallPhase{runCopy, runRegister, getInstalledPackageInfo} -> do
                    noticeProgress ProgressInstalling

                    -- Create an IORef used to retrieve the InstalledPackageInfo computed
                    -- by running "register".
                    ipkgRef <- newIORef Nothing

                    let registerPkg
                            | not (elabRequiresRegistration pkg) =
                                debug verbosity $
                                    "registerPkg: elab does NOT require registration for "
                                        ++ prettyShow uid
                            | otherwise = do
                                assert
                                    ( elabPackageDBStack pkgshared pkg
                                        == storePackageDBStack compiler (elabPackageDbs pkg)
                                    )
                                    (return ())
                                ipkg <-
                                    runRegister
                                        (elabPackageDBStack pkgshared pkg)
                                        Cabal.defaultRegisterOptions
                                            { Cabal.registerMultiInstance = True
                                            , Cabal.registerSuppressFilesCheck = True
                                            }
                                -- Write the InstalledPackageInfo to the IORef
                                writeIORef ipkgRef (Just ipkg)

                    -- Actual installation
                    void $
                        newStoreEntry
                            verbosity
                            storeDirLayout
                            compiler
                            uid
                            (copyPkgFiles verbosity storeDirLayout pkgshared pkg runCopy)
                            registerPkg

                    -- Keep the per-project running InstalledPackageIndex TVar up to date.
                    -- This must run regardless of whether newStoreEntry won or lost the
                    -- race (UseNewStoreEntry/UseExistingStoreEntry).
                    --
                    -- See (ProjIPI2) in Note [Per-project InstalledPackageIndex].
                    when (elabRequiresRegistration pkg) $ do
                        -- If we won the race, we use the InstalledPackageInfo that was
                        -- computed by 'runRegister'. If we lost, then we fall back to
                        -- 'getInstalledPackageInfo' which re-runs 'Cabal register'
                        -- (takes ~100ms).
                        mipkg <- readIORef ipkgRef
                        ipkg <- maybe getInstalledPackageInfo return mipkg
                        atomically $ modifyTVar ipiTVar (PackageIndex.insert ipkg)

                -- No tests on install
                PBTestPhase{} -> return ()

        -- TODO: [nice to have] we currently rely on Setup.hs copy to do the right
        -- thing. Although we do copy into an image dir and do the move into the
        -- final location ourselves, perhaps we ought to do some sanity checks on
        -- the image dir first.

        -- TODO: [required eventually] note that for nix-style
        -- installations it is not necessary to do the
        -- 'withWin32SelfUpgrade' dance, but it would be necessary for a
        -- shared bin dir.

        -- TODO: [required feature] docs and test phases
        let docsResult = DocsNotTried
            testsResult = TestsNotTried

        noticeProgress ProgressCompleted

        return
            BuildResult
                { buildResultDocs = docsResult
                , buildResultTests = testsResult
                , buildResultLogFile = mlogFile
                }
      where
        uid = installedUnitId rpkg
        pkgid = packageId rpkg

        dispname :: String
        dispname = case elabPkgOrComp pkg of
            -- Packages built altogether, instead of per component
            ElabPackage ElaboratedPackage{pkgWhyNotPerComponent} ->
                prettyShow pkgid
                    ++ " (all, legacy fallback: "
                    ++ unwords (map whyNotPerComponent $ NE.toList pkgWhyNotPerComponent)
                    ++ ")"
            -- Packages built per component
            ElabComponent comp ->
                prettyShow pkgid
                    ++ " ("
                    ++ maybe "custom" prettyShow (compComponentName comp)
                    ++ ")"

        noticeProgress :: ProgressPhase -> IO ()
        noticeProgress phase =
            when (buildSettingNumJobs > 1) $
                progressMessage verbosity phase dispname

        mlogFile :: Maybe FilePath
        mlogFile =
            case buildSettingLogFile of
                Nothing -> Nothing
                Just mkLogFile -> Just (mkLogFile compiler platform pkgid uid)

        initLogFile :: IO ()
        initLogFile =
            case mlogFile of
                Nothing -> return ()
                Just logFile -> do
                    createDirectoryIfMissing True (takeDirectory logFile)
                    removeFileForcibly logFile

-- | The copy part of the installation phase when doing build-and-install
copyPkgFiles ::
    Verbosity ->
    StoreDirLayout ->
    ElaboratedSharedConfig ->
    ElaboratedConfiguredPackage ->
    -- | The 'runCopy' function which invokes ./Setup copy for the
    -- given filepath
    (FilePath -> IO ()) ->
    -- | The temporary dir file path
    FilePath ->
    IO (FilePath, [FilePath])
copyPkgFiles verbosity storeDirLayout pkgshared pkg runCopy tmpDir = do
    let tmpDirNormalised = normalise tmpDir
    runCopy tmpDirNormalised
    -- Note that the copy command has put the files into
    -- @$tmpDir/$prefix@ so we need to return this dir so
    -- the store knows which dir will be the final store entry.
    let prefix =
            normalise $
                dropDrive (InstallDirs.prefix (elabInstallDirs storeDirLayout pkgshared pkg))
        entryDir = tmpDirNormalised </> prefix

    -- if there weren't anything to build, it might be that directory is not created
    -- the @setup Cabal.copyCommand@ above might do nothing.
    -- https://github.com/haskell/cabal/issues/4130
    createDirectoryIfMissingVerbose verbosity True entryDir

    let hashFileName = entryDir </> "cabal-hash.txt"
        outPkgHashInputs = renderPackageHashInputs (elabPackageHashInputs pkgshared pkg)

    info verbosity $
        "creating file with the inputs used to compute the package hash: " ++ hashFileName

    LBS.writeFile hashFileName outPkgHashInputs

    debug verbosity "Package hash inputs:"
    traverse_
        (debug verbosity . ("> " ++))
        (lines $ LBS.Char8.unpack outPkgHashInputs)

    -- Ensure that there are no files in `tmpDir`, that are
    -- not in `entryDir`. While this breaks the
    -- prefix-relocatable property of the libraries, it is
    -- necessary on macOS to stay under the load command limit
    -- of the macOS mach-o linker. See also
    -- @PackageHash.hashedInstalledPackageIdVeryShort@.
    --
    -- We also normalise paths to ensure that there are no
    -- different representations for the same path. Like / and
    -- \\ on windows under msys.
    otherFiles <-
        filter (not . isPrefixOf entryDir)
            <$> listFilesRecursive tmpDirNormalised
    -- Here's where we could keep track of the installed files
    -- ourselves if we wanted to by making a manifest of the
    -- files in the tmp dir.
    return (entryDir, otherFiles)
  where
    listFilesRecursive :: FilePath -> IO [FilePath]
    listFilesRecursive path = do
        files <- fmap (path </>) <$> listDirectory path
        allFiles <- for files $ \file -> do
            isDir <- doesDirectoryExist file
            if isDir
                then listFilesRecursive file
                else return [file]
        return (concat allFiles)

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
  :: Verbosity
  -> FilePath
  -> (FilePath -> IO ())
  -> IO InstalledPackageInfo
withTempInstalledPackageInfoFile verbosity tempdir action =
  withTempDirectory tempdir "package-registration-" $ \dir -> do
    -- make absolute since @action@ will often change directory
    abs_dir <- canonicalizePath dir

    let pkgConfDest = abs_dir </> "pkgConf"
    action pkgConfDest

    readPkgConf "." pkgConfDest
  where
    pkgConfParseFailed :: String -> IO a
    pkgConfParseFailed perror =
      dieWithException verbosity $ PkgConfParseFailed perror

    readPkgConf :: FilePath -> FilePath -> IO InstalledPackageInfo
    readPkgConf pkgConfDir pkgConfFile = do
      pkgConfStr <- BS.readFile (pkgConfDir </> pkgConfFile)
      (warns, ipkg) <- case Installed.parseInstalledPackageInfo pkgConfStr of
        Left perrors -> pkgConfParseFailed $ unlines $ NE.toList perrors
        Right (warns, ipkg) -> return (warns, ipkg)

      unless (null warns) $
        warn verbosity $
          unlines warns

      return ipkg
