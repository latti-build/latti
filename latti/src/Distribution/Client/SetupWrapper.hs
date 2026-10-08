{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE KindSignatures #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeFamilies #-}
{- FOURMOLU_DISABLE -}

-----------------------------------------------------------------------------
-- |
-- Module      :  Distribution.Client.SetupWrapper
-- Copyright   :  (c) The University of Glasgow 2006,
--                    Duncan Coutts 2008
--
-- Maintainer  :  cabal-devel@haskell.org
-- Stability   :  alpha
-- Portability :  portable
--
-- Runs one phase of a package's build through Cabal's Setup interface:
-- directly in the Cabal library latti links, when the package is Simple or
-- Configure and the planner chose that Cabal version for it, and otherwise
-- through a Setup executable compiled against the chosen Cabal.
module Distribution.Client.SetupWrapper
  ( SetupScriptOptions (..)
  , setupWrapper
  , InLibraryArgs(..)
  , SPostConfigurePhase(..)
  , InLibraryLBI(..)
  , InLibraryPhaseRes
  ) where

import Distribution.Pretty (prettyShow)

import qualified Distribution.Backpack as Backpack
import Distribution.Package
  ( ComponentId
  , PackageId
  , PackageIdentifier (..)
  , mkPackageName
  , newSimpleUnitId
  , unsafeMkDefUnitId
  )
import Distribution.PackageDescription
  ( BuildType (..)
  , PackageDescription (..)
  , buildType
  )
import qualified Distribution.Simple as Simple
import Distribution.Simple.Build.Macros
  ( generatePackageVersionMacros
  )
import Distribution.Simple.BuildPaths
  ( exeExtension
  )
import Distribution.Simple.Compiler
import Distribution.Simple.Configure
  hiding ( getInstalledPackages )
import Distribution.Simple.PreProcess
  ( ppUnlit
  , runSimplePreProcessor
  )
import Distribution.Simple.Program
import Distribution.Simple.Program.Db
import Distribution.Simple.Program.Find
  ( programSearchPathAsPATHVar
  )
import Distribution.Simple.Program.Run
  ( getEffectiveEnvironment
  )
import qualified Distribution.Simple.Program.Strip as Strip
import Distribution.Types.ModuleRenaming (defaultRenaming)
import Distribution.Version
  ( Version
  , mkVersion
  )

import Latti.Directories
  ( defaultSetupExeCacheDir
  )
import Distribution.Client.FileMonitor
  ( MonitorFilePath )
import Distribution.Client.Utils
  ( makeRelativeToDirS
  , moreRecentFile
  , tryCanonicalizePath
  )
import Distribution.Utils.Path
  hiding ( (</>), (<.>) )
import qualified Distribution.Utils.Path as Cabal.Path
import Distribution.Simple.Command
  ( CommandUI (..)
  , commandShowOptions
  )
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import Distribution.Simple.Program.GHC
  ( GhcMode (..)
  , GhcOptions (..)
  , renderGhcOptions
  )
import Distribution.Simple.Utils
  ( cabalVersion
  , copyFileVerbose
  , createDirectoryIfMissingVerbose
  , debug
  , die'
  , dieWithException
  , info
  , installExecutableFile
  , maybeExit
  , rawSystemProc
  , rewriteFileEx
  , rewriteFileLBS
  )

import Distribution.ReadE
import Distribution.Simple.Setup
import Distribution.Compat.Process (proc)
import Distribution.System (Platform, buildPlatform)
import Distribution.Utils.NubList
  ( toNubListR
  )
import Distribution.Types.LocalBuildInfo ( LocalBuildInfo )
import qualified Distribution.Types.LocalBuildInfo as LBI
import Distribution.Verbosity
import Distribution.Client.Errors
import qualified Distribution.Client.InLibrary as InLibrary
import Distribution.Client.ProjectPlanning.Types

import Control.Concurrent.MVar (MVar, withMVar)
import Control.Concurrent.STM (TVar, readTVarIO)
import qualified Data.ByteString.Lazy as BS
import Data.Kind (Type)
import qualified Data.Map.Lazy as Map
import System.Directory (doesFileExist)
import System.FilePath ((<.>), (</>))
import System.IO (Handle, hPutStr)
import System.Process (StdStream (..))
import qualified System.Process as Process
import Control.Monad (when, unless)

--------------------------------------------------------------------------------

-- | The phases after configure, each with the type of its flags.
data SPostConfigurePhase (flags :: Type) where
  SBuildPhase    :: SPostConfigurePhase BuildFlags
  SHaddockPhase  :: SPostConfigurePhase HaddockFlags
  SCopyPhase     :: SPostConfigurePhase CopyFlags
  SRegisterPhase :: SPostConfigurePhase RegisterFlags
  STestPhase     :: SPostConfigurePhase TestFlags
  SBenchPhase    :: SPostConfigurePhase BenchmarkFlags

-- | What the configure phase produced: the 'LocalBuildInfo' when it ran
-- in-library, nothing when it ran through a Setup executable. The later
-- phases get it back, and when they run in-library they need it.
data InLibraryLBI
  = InLibraryLBI LocalBuildInfo
  | NotInLibraryNoLBI

-- | What a phase needs beyond its flags, should it run in-library.
data InLibraryArgs (flags :: Type) where
  InLibraryConfigureArgs
    :: ElaboratedSharedConfig
    -> ElaboratedReadyPackage
    -> TVar InstalledPackageIndex
    -> InLibraryArgs ConfigFlags
  InLibraryPostConfigureArgs
    :: SPostConfigurePhase flags
    -> InLibraryLBI
    -> InLibraryArgs flags

-- | What a phase returns. A phase run through a Setup executable returns
-- the empty value of the same type.
type family InLibraryPhaseRes flags where
  InLibraryPhaseRes ConfigFlags  = InLibraryLBI
  InLibraryPhaseRes BuildFlags   = [MonitorFilePath]
  InLibraryPhaseRes HaddockFlags = [MonitorFilePath]
  InLibraryPhaseRes _            = ()

-- | How a package's Setup phases run.
data SetupMethod
  = LibraryMethod
  -- ^ Directly use Cabal library functions, bypassing the Setup
  -- mechanism entirely.
  | ExternalMethod FilePath
  -- ^ Run Cabal commands through this Setup executable.

-- | @SetupScriptOptions@ are options used to configure and run 'Setup', as
-- opposed to options given to the Cabal command at runtime.
--
-- latti builds these in one place, 'setupHsScriptOptions', from a plan node
-- and the shared configuration, so every field that cabal-install left
-- optional for its other commands is plain here: the compiler, the platform
-- and the working directory are always known, the setup dependencies are
-- always exclusive (they come from the solver), and the setup cache is
-- always shared between parallel builds.
data SetupScriptOptions = SetupScriptOptions
  { useCabalLibVersion :: Version
  -- ^ The version of the Cabal library the package's Setup is compiled
  -- against, as the planner decided it ('packageSetupScriptSpecVersion'):
  -- the Cabal among the setup dependencies when there is one, else the
  -- one latti links. It also fixes the Setup command-line interface, so a
  -- package whose version differs from latti's cannot run in-library.
  , useCompiler :: Compiler
  , usePlatform :: Platform
  , usePackageDB :: PackageDBStackCWD
  , useProgramDb :: ProgramDb
  , useDistPref :: SymbolicPath Pkg (Dir Dist)
  , useLoggingHandle :: Maybe Handle
  -- ^ Where the Setup script's output goes; 'Nothing' inherits ours.
  , useWorkingDir :: SymbolicPath CWD (Dir Pkg)
  -- ^ The package's source directory, which the Setup script runs in.
  , useExtraPathEnv :: [FilePath]
  -- ^ Extra things to add to PATH when invoking the setup script.
  , useExtraEnvOverrides :: [(String, Maybe FilePath)]
  -- ^ Extra environment variables paired with overrides, where
  --
  -- * @'Just' v@ means \"set the environment variable's value to @v@\".
  -- * 'Nothing' means \"unset the environment variable\".
  , useDependencies :: [(ComponentId, PackageId)]
  -- ^ The dependencies to use when building Setup.hs, and the only ones:
  -- other packages in the environment are hidden. For a Hooks package the
  -- planner includes the Cabal library its @main@ needs.
  , useVersionMacros :: Bool
  -- ^ Should we build the Setup.hs with CPP version macros available?
  -- We turn this on when we have a setup stanza in .cabal that declares
  -- explicit setup dependencies.
  , -- Serialises access to the setup cache between parallel builds.
    --
    -- Note: setup exe cache
    ------------------------
    -- We always use the external setup method for Custom and Hooks
    -- packages. Since compiling the setup script each time adds noticeable
    -- overhead, we use a shared setup script cache under latti's cache
    -- root. For each (compiler, platform, Cabal version) combination the
    -- cache holds a compiled setup script executable. This only affects the
    -- Simple and Configure build types; for the Custom and Hooks build
    -- types we always compile the setup script anew.
    setupCacheLock :: MVar ()
  , isMainLibOrExeComponent :: Bool
  -- ^ Let the setup script logic know if it is being run to build a main
  -- library or executable component.  This is used to determine if we should
  -- use the configure command, if the build-type is 'Configure'.  For
  -- configure, only the main library and execomponents have 'configure'
  -- support, and thus we can skip running configure for other components.
  }

workingDir :: SetupScriptOptions -> FilePath
workingDir options
  | null fp = "."
  | otherwise = fp
  where
    fp = getSymbolicPath (useWorkingDir options)

-- | Run one Setup phase of a package: decide how the package's Setup runs,
-- produce the phase's flags for the Cabal version in use, and run it.
setupWrapper
  :: Verbosity
  -> SetupScriptOptions
  -> PackageDescription
  -> CommandUI flags
  -> (flags -> CommonSetupFlags)
  -> (Version -> IO flags)
  -- ^ produce command flags given the Cabal library version
  -> (Version -> [String])
  -- ^ extra command-line arguments, likewise
  -> InLibraryArgs flags
  -> IO (InLibraryPhaseRes flags)
setupWrapper verbosity options pkg cmd getCommonFlags getFlags getExtraArgs libArgs = do
  -- We retain Configure only for the main library and executable components.
  -- For other components, we rewrite the buildType to Simple to skip the
  -- configure step.  This is because the configure step is not supported for
  -- other components.  Configure can only impact MainLib and Exe through
  -- .buildinfo files.
  let bt = case (buildType pkg, isMainLibOrExeComponent options) of
        (Configure, False) -> Simple
        (bt', _) -> bt'
      version = useCabalLibVersion options
  method <- setupMethod verbosity options pkg bt
  flags <- getFlags version
  let extraArgs = getExtraArgs version
  case method of
    ExternalMethod path -> do
      runExternalSetup verbosity options path cmd getCommonFlags flags extraArgs
      return $ case libArgs of
        InLibraryConfigureArgs {} -> NotInLibraryNoLBI
        InLibraryPostConfigureArgs sPhase _ ->
          case sPhase of
            SBuildPhase    -> []
            SHaddockPhase  -> []
            SCopyPhase     -> ()
            SRegisterPhase -> ()
            STestPhase     -> ()
            SBenchPhase    -> ()
    LibraryMethod ->
      runInLibrary verbosity options bt flags extraArgs libArgs

-- | Decide if we're going to be able to do a direct internal call to the
-- entry point in the Cabal library or if we're going to have to compile
-- and execute an external Setup.hs script.
--
-- latti runs only Simple and Configure packages in-library, and only when
-- the planner chose the Cabal version latti links for them. Custom and
-- Hooks packages always get an external Setup executable: cabal-install's
-- in-library Hooks support needs the separate hooks-exe protocol, which
-- latti does not carry.
setupMethod
  :: Verbosity
  -> SetupScriptOptions
  -> PackageDescription
  -> BuildType
  -> IO SetupMethod
setupMethod verbosity options pkg bt
  | bt == Custom
      || bt == Hooks
      || useCabalLibVersion options /= cabalVersion = do
      debug verbosity $ "Using external setup method with build-type " ++ show bt
      ExternalMethod <$> compileExternalExe verbosity options pkg bt
  | otherwise = do
      debug verbosity $ "Using in-library setup method with build-type " ++ show bt
      return LibraryMethod

-- ------------------------------------------------------------

-- * In-library method

-- ------------------------------------------------------------

runInLibrary
  :: Verbosity
  -> SetupScriptOptions
  -> BuildType
  -> flags
  -> [String]
  -> InLibraryArgs flags
  -> IO (InLibraryPhaseRes flags)
runInLibrary verbosity options bt flags extraArgs libArgs =
  case libArgs of
    InLibraryConfigureArgs elabSharedConfig elabReadyPkg ipiTVar -> do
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
        mkProgramDb verbHandles flags
          (restoreProgramDb builtinPrograms $
            pkgConfigCompilerProgs elabSharedConfig)
      setupProgDb <-
        prependProgramSearchPath verbosity
          (useExtraPathEnv options)
          (useExtraEnvOverrides options)
          baseProgDb
      -- Read the project InstalledPackageIndex to avoid needing to query
      -- @ghc-pkg@ to obtain it.
      -- in Distribution.Client.ProjectBuilding.
      ipi <- readTVarIO ipiTVar
      lbi0 <-
        InLibrary.configure
          (InLibrary.libraryConfigureInputsFromElabPackage
             verbHandles
             bt
             setupProgDb
             elabSharedConfig
             elabReadyPkg
             ipi
             extraArgs
          )
          flags
      let progs0 = LBI.withPrograms lbi0
      -- See (2)(b) in Note [Constructing the ProgramDb]
      progs1 <- updatePathProgDb verbosity progs0
      let
          lbi =
            lbi0
              { LBI.withPrograms = progs1
              }
          mbWorkDir = Just (useWorkingDir options)
          distPref = useDistPref options
      -- Write the LocalBuildInfo to disk. This is needed, for instance, if we
      -- skip re-configuring; we retrieve the LocalBuildInfo stored on disk from
      -- the previous invocation of 'configure' and pass it to 'build'.
      writePersistBuildConfig mbWorkDir distPref lbi
      return (InLibraryLBI lbi)
    InLibraryPostConfigureArgs sPhase mbLBI ->
      case mbLBI of
        NotInLibraryNoLBI ->
          error "internal error: in-library post-conf but no LBI"
          -- To avoid running into the above error, we must ensure that
          -- when we skip re-configuring, we retrieve the cached
          -- LocalBuildInfo (see "whenReconfigure"
          --   in Distribution.Client.ProjectBuilding.UnpackedPackage).
        InLibraryLBI lbi ->
          case sPhase of
            SBuildPhase    -> InLibrary.build    verbHandles flags lbi extraArgs
            SHaddockPhase  -> InLibrary.haddock  verbHandles flags lbi extraArgs
            SCopyPhase     -> InLibrary.copy     verbHandles flags lbi extraArgs
            STestPhase     -> InLibrary.test     verbHandles flags lbi extraArgs
            SBenchPhase    -> InLibrary.bench    verbHandles flags lbi extraArgs
            SRegisterPhase -> InLibrary.register             flags lbi extraArgs
  where
    verbHandles = verbosityHandles verbosity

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

-- ------------------------------------------------------------

-- * External method

-- ------------------------------------------------------------

-- | Run a command through a Setup executable.
--
-- NB: cabal-install has a Windows-only workaround here for @setup clean@,
-- which would otherwise delete its own executable. latti never runs
-- @clean@ through Setup, so there is nothing to work around.
runExternalSetup
  :: Verbosity
  -> SetupScriptOptions
  -> FilePath
  -> CommandUI flags
  -> (flags -> CommonSetupFlags)
  -> flags
  -> [String]
  -> IO ()
runExternalSetup verbosity options path cmd getCommonFlags flags extraArgs = do
  -- The 'setupWorkingDir' flag corresponds to a global argument which needs to
  -- be passed before the individual command (e.g. 'configure' or 'build').
  let globalFlags = mempty { globalWorkingDir = setupWorkingDir (getCommonFlags flags) }
      args =
        verbosityHack (useCabalLibVersion options) $
          commandShowOptions (globalCommand []) globalFlags
            ++ (commandName cmd : commandShowOptions cmd flags ++ extraArgs)

  info verbosity $ unwords (path : args)
  case useLoggingHandle options of
    Nothing -> return ()
    Just logHandle -> info verbosity $ "Redirecting build log to " ++ show logHandle

  progDb <- prependProgramSearchPath verbosity (useExtraPathEnv options) (useExtraEnvOverrides options) (useProgramDb options)

  searchpath <-
    programSearchPathAsPATHVar $ getProgramSearchPath progDb

  env <-
    getEffectiveEnvironment $
      [ ("PATH", Just searchpath)
      , ("HASKELL_DIST_DIR", Just (getSymbolicPath $ useDistPref options))
      ]
        ++ progOverrideEnv progDb

  let loggingHandle = maybe Inherit UseHandle (useLoggingHandle options)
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

-- | The Setup executable for a package: compiled from the package's own
-- Setup.hs for Custom, from a generated Setup.hs that imports the package's
-- SetupHooks.hs for Hooks, and for the other build types taken from the
-- shared cache of generic Setup executables.
compileExternalExe
  :: Verbosity
  -> SetupScriptOptions
  -> PackageDescription
  -> BuildType
  -> IO FilePath
compileExternalExe verbosity options pkg bt = do
  createDirectoryIfMissingVerbose verbosity True $ i (setupDir options)
  debug verbosity $ "Using Cabal library version " ++ prettyShow version
  updateSetupScript verbosity options version bt
  -- 'compileSetupScript' recompiles when this file is newer than the
  -- executable.
  writeFile (i (setupVersionFile options)) (show version ++ "\n")
  exePath <-
    if bt == Simple || bt == Configure
      then getCachedSetupExecutable verbosity (package pkg) bt options
      else compileSetupScript verbosity (package pkg) bt options False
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
buildTypeScript :: BuildType -> Version -> BS.ByteString
buildTypeScript bt cabalLibVersion = "{-# LANGUAGE NoImplicitPrelude #-}\n" <> case bt of
  Simple -> "import Distribution.Simple; main = defaultMain\n"
  Configure
    | cabalLibVersion >= mkVersion [3, 13, 0]
    -> "import Distribution.Simple; main = defaultMainWithSetupHooks autoconfSetupHooks\n"
    | cabalLibVersion >= mkVersion [1, 3, 10]
    -> "import Distribution.Simple; main = defaultMainWithHooks autoconfUserHooks\n"
    | otherwise
    -> "import Distribution.Simple; main = defaultMainWithHooks defaultUserHooks\n"
  Make -> error "buildtypeScript Make is no longer supported"
  Hooks
    | cabalLibVersion >= mkVersion [3, 13, 0]
    -> "import Distribution.Simple; import SetupHooks; main = defaultMainWithSetupHooks setupHooks\n"
    | otherwise
    -> error "buildTypeScript Hooks with Cabal < 3.13"
  Custom -> error "buildTypeScript Custom"

-- | Look up the executable in the cache; update the cache if the executable
-- is not found.
getCachedSetupExecutable
  :: Verbosity
  -> PackageIdentifier
  -> BuildType
  -> SetupScriptOptions
  -> IO FilePath
getCachedSetupExecutable verbosity pkgId bt options = do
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
            src <- compileSetupScript verbosity pkgId bt options True
            createDirectoryIfMissingVerbose verbosity True setupCacheDir
            installExecutableFile verbosity src cachedSetupProgFile
            -- Add the relevant PATH overrides for the package to the
            -- program database.
            setupProgDb
              <- prependProgramSearchPath verbosity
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
setupVersionFile opts = setupDir opts Cabal.Path.</> makeRelativePathEx ( "setup" <.> "version" )
setupHs, setupHooks, setupProgFile :: SetupScriptOptions -> SymbolicPath Pkg File
setupHs opts = setupDir opts Cabal.Path.</> makeRelativePathEx ( "setup" <.> "hs" )
setupHooks opts = setupDir opts Cabal.Path.</> makeRelativePathEx ( "SetupHooks" <.> "hs" )
setupProgFile opts = setupDir opts Cabal.Path.</> makeRelativePathEx ( "setup" <.> exeExtension buildPlatform )

-- | Compile the Setup.hs of the setup directory into the Setup executable,
-- when it or the Cabal version is newer than the executable, or when told
-- to. Currently this is GHC only. It should really be generalised.
compileSetupScript
  :: Verbosity
  -> PackageIdentifier
  -> BuildType
  -> SetupScriptOptions
  -> Bool
  -> IO FilePath
compileSetupScript verbosity pkgId bt options forceCompile = do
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
                ghcOptVerbosity = Flag $ min (verbosityLevel verbosity) Normal
              , ghcOptMode = Flag GhcModeMake
              , ghcOptInputFiles = toNubListR [setupHs options]
              , ghcOptOutputFile = Flag outPath
              , ghcOptObjDir = Flag (setupDir options)
              , ghcOptHiDir = Flag (setupDir options)
              , ghcOptSourcePathClear = Flag True
              , ghcOptSourcePath = case bt of
                  Custom -> toNubListR [sameDirectory]
                  Hooks -> toNubListR [sameDirectory]
                  _ -> mempty
              , ghcOptPackageDBs = pkgDbs
              , ghcOptHideAllPackages = Flag True
              , ghcOptCabal = Flag True
              -- The setup dependencies are exclusive: only the given ones
              -- can be used.
              , ghcOptPackages = toNubListR $ map addRenaming deps
              -- With 'useVersionMacros', use a version CPP macros .h file.
              , ghcOptCppIncludes =
                  toNubListR
                    [ cppMacrosFile
                    | useVersionMacros options
                    ]
              , ghcOptExtra = ["-threaded"]
              , ghcOptExtensions = toNubListR $
                  [ Simple.DisableExtension Simple.ImplicitPrelude
                  | not $ bt == Custom || any (isBasePkgId . snd) deps
                  ]
                  -- Pass -WNoImplicitPrelude to avoid depending on base
                  -- when compiling a simple Setup.hs file.
              , ghcOptExtensionMap = Map.fromList . Simple.compilerExtensions $ compiler
              }
          ghcCmdLine = renderGhcOptions compiler (usePlatform options) ghcOptions
      when (useVersionMacros options) $
        rewriteFileEx verbosity (i cppMacrosFile) $
          generatePackageVersionMacros (pkgVersion pkgId) (map snd deps)
      case useLoggingHandle options of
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
