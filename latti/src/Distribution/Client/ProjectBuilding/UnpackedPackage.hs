{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards #-}

-- | What a unit's build needs that the plan does not say: the programs on
-- its search path ('unitProgramDb'), and how its Setup executable is
-- compiled and run ('SetupScriptOptions'), for Custom and Hooks units.
-- "Latti.Export" reads both to make the unit's edges; nothing here runs
-- anything.
--
-- Unlike cabal-install's module of this name, this one does not build a
-- unit: it runs no phases and keeps no file monitors. The engine runs the
-- export's edges ("Latti.Build").
module Distribution.Client.ProjectBuilding.UnpackedPackage (
    -- * The unit's programs
    unitProgramDb,
    ProgramDbCache,
    newProgramDbCache,

    -- * Setup executables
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
) where

import Distribution.Verbosity (VerbosityLevel (..))
import Latti.Logger (Logger, quieter)
import Distribution.Client.ProjectPlanning.Types
import Latti.ConcretePlan

import qualified Distribution.Backpack as Backpack
import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Build.Macros ( generatePackageVersionMacros )
import Distribution.Simple.BuildPaths ( exeExtension )
import Distribution.Simple.Command (CommandUI (..), commandShowOptions)
import Distribution.Simple.Compiler
import qualified Distribution.Simple.Configure as Cabal
import Distribution.Simple.Program
import Distribution.Simple.Program.Db
import Distribution.Simple.Program.GHC ( GhcMode (..), GhcOptions (..) )
import Distribution.Simple.Program.Types ( simpleConfiguredProgram )
import Latti.Invocation (EnvValue (..))
import qualified Distribution.Simple.Setup as Cabal
import Distribution.System (Platform, buildPlatform)
import Distribution.Types.BuildType
import Distribution.Types.ExeDependency (ExeDependency (..))
import Distribution.Types.LegacyExeDependency (LegacyExeDependency (..))
import Distribution.Types.ModuleRenaming (defaultRenaming)
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.NubList ( toNubListR )
import Language.Haskell.Extension (Extension (..), KnownExtension (..))
import Distribution.Utils.Path hiding (
    (<.>),
    (</>),
 )
import qualified Distribution.Utils.Path as Cabal.Path
import Distribution.Version

import qualified Data.ByteString.Lazy as LBS
import qualified Data.Map.Lazy as Map
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import System.Directory (doesFileExist)
import System.FilePath ((<.>))
import Control.Monad (filterM)
import Latti.Analysis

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
-- the compiler configured already are kept; and every build tool the
-- package requires (its @build-tool-depends@ on other packages, and what
-- "Latti.BuildTools" left in @build-tools@, a program on the PATH) must be
-- found, or the build fails here.
--
-- The programs run with the environment latti has. cabal-install also
-- puts the unit's path and the data directories of the plan's inplace
-- units into every program's environment, so that a Template Haskell
-- splice can run a build tool the plan built; latti does not (DESIGN.md
-- §17): no action carries an environment, and a committed export can
-- name no helper. A Setup executable gets both, 'setupEnvironment'.
--
-- Every program configured, before the required ones are checked, depends
-- only on the unit's path, its program settings and the promised programs
-- not built yet, besides the environment's programs, which a plan has one
-- of. Most units share all three, and configuring searches the path for
-- every known program and runs some of them (@tar --help@,
-- @pkg-config --version@), so the result is shared through the cache.
unitProgramDb :: Logger -> ProgramDbCache -> BuildEnvironment -> ConcreteUnit -> [(String, FilePath, Version)] -> IO ProgramDb
unitProgramDb logger (ProgramDbCache cache) BuildEnvironment{envPrograms} unit@ConcreteUnit{unitPlan = pkg} promised = do
    missing <- filterM (\(_, path, _) -> not <$> doesFileExist path) promised
    let key = (extraPaths, Map.toList (elabProgramArgs pkg), Map.toList (unitProgramPaths unit), missing)
    cached <- Map.lookup key <$> readIORef cache
    progdb2 <- case cached of
        Just progdb -> return progdb
        Nothing -> do
            let progdb0 =
                    userSpecifyArgss (Map.toList (elabProgramArgs pkg))
                        . userSpecifyPaths (Map.toList (unitProgramPaths unit))
                        $ restoreProgramDb builtinPrograms envPrograms
            progdb1 <- prependProgramSearchPath logger extraPaths [] progdb0
            let progdb1' =
                    updateConfiguredProgs
                        (\m -> foldr (\(name, path, version) -> Map.insert name (simpleConfiguredProgram name (UserSpecified path)){programVersion = Just version}) m missing)
                        progdb1
            progdb <- configureAllKnownPrograms (quieter logger) progdb1'
            modifyIORef' cache (Map.insert key progdb)
            return progdb
    Cabal.configureRequiredPrograms logger requiredBuildTools progdb2
  where
    extraPaths = unitExeDependencyPaths unit ++ elabProgramPathExtra pkg

    -- Cabal's configure required these; 'requiredBuildTools' in
    -- 'Distribution.Simple.Configure.configurePackage'. What is left in
    -- @build-tools@ after "Latti.BuildTools" is a program on the PATH.
    requiredBuildTools :: [LegacyExeDependency]
    requiredBuildTools = do
        bi <- PD.enabledBuildInfos pkgDescr (elabEnabledSpec pkg)
        let externBuildToolDeps =
                [ LegacyExeDependency (unUnqualComponentName eName) versionRange
                | ExeDependency name eName versionRange <- PD.buildToolDepends bi
                , name /= packageName pkgDescr
                ]
        externBuildToolDeps ++ PD.buildTools bi
      where
        pkgDescr = elabPkgDescription pkg

-- | The programs 'unitProgramDb' configured, by what they depend on: the
-- unit's search path, its program arguments and paths, and the promised
-- programs not built yet. One per plan.
newtype ProgramDbCache = ProgramDbCache (IORef (Map.Map ([FilePath], [(String, [String])], [(String, FilePath)], [(String, FilePath, Version)]) ProgramDb))

newProgramDbCache :: IO ProgramDbCache
newProgramDbCache = ProgramDbCache <$> newIORef Map.empty

--------------------------------------------------------------------------------

-- * Setup executables

--------------------------------------------------------------------------------

-- | What compiling and running a package's Setup executable needs, read
-- off the unit's record and the environment ('setupScriptOptions'). Every
-- field that cabal-install left optional for its other commands is plain
-- here: the compiler, the platform and the working directory are always
-- known. Only Custom and Hooks packages have a Setup executable, and each
-- is the package's own, compiled in its build directory; there is no
-- shared cache of generic ones.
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

-- | The command line of one Setup command: the global flags, the command,
-- its flags and its arguments.
setupCommandArgs :: CommandUI flags -> (flags -> Cabal.CommonSetupFlags) -> flags -> [String] -> [String]
setupCommandArgs cmd getCommonFlags flags extraArgs =
    -- The 'setupWorkingDir' flag corresponds to a global argument which needs to
    -- be passed before the individual command (e.g. 'configure' or 'build').
    let globalFlags = mempty{Cabal.globalWorkingDir = Cabal.setupWorkingDir (getCommonFlags flags)}
     in commandShowOptions Cabal.globalCommand globalFlags
            ++ (commandName cmd : commandShowOptions cmd flags ++ extraArgs)

-- | The @Setup.hs@ latti generates for a Hooks package, which has only
-- @SetupHooks.hs@: Cabal's main, given the package's hooks. It imports
-- @Distribution.Simple@ from @Cabal@, which 'Latti.Analysis.setupDependencies' exposes.
hooksSetupScript :: LBS.ByteString
hooksSetupScript =
    "{-# LANGUAGE NoImplicitPrelude #-}\n"
        <> "import Distribution.Simple; import SetupHooks; main = defaultMainWithSetupHooks setupHooks\n"

setupDir :: SetupScriptOptions -> SymbolicPath Pkg (Dir setup)
setupDir opts = useDistPref opts Cabal.Path.</> makeRelativePathEx "setup"
setupHs, setupHooks, setupProgFile, setupMacrosFile :: SetupScriptOptions -> SymbolicPath Pkg File
setupHs opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("setup" <.> "hs")
setupHooks opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("SetupHooks" <.> "hs")
setupProgFile opts = setupDir opts Cabal.Path.</> makeRelativePathEx ("setup" <.> exeExtension buildPlatform)
setupMacrosFile opts = setupDir opts Cabal.Path.</> makeRelativePathEx "setup_macros.h"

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
