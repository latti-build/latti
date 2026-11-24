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

    -- * Setup executables
    SetupScriptOptions (..),
    setupScriptOptions,
    setupEnvironment,
    setupCommandArgs,
    setupCompileCommand,
    setupMacrosContents,
    hooksSetupScript,
    setupDir,
    setupHs,
    setupHooks,
    setupProgFile,
    setupMacrosFile,
) where

import Latti.Logger (Logger)
import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..))
import Latti.ConcretePlan
import Latti.Unit (Unit (..))
import qualified Latti.Unit as Unit

import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Build.Macros ( generatePackageVersionMacros )
import Distribution.Simple.BuildPaths ( exeExtension )
import Distribution.Simple.Command (CommandUI (..), commandShowOptions)
import Distribution.Simple.Compiler
import qualified Distribution.Simple.Configure as Cabal
import Distribution.Simple.Program
import Distribution.Simple.Program.Db
import Distribution.Simple.Program.Types ( simpleConfiguredProgram )
import Latti.Analysis.Ghc (packageDbArguments)
import Distribution.Pretty (prettyShow)
import Distribution.Utils.Generic (ordNubRight)
import Latti.Cmd (Arg, inputArg, outputArg, pathArg, textArg)
import Latti.Invocation (EnvValue (..))
import qualified Distribution.Simple.Setup as Cabal
import Distribution.System (Platform, buildPlatform)
import Distribution.Types.BuildType
import Distribution.Types.ExeDependency (ExeDependency (..))
import Distribution.Types.LegacyExeDependency (LegacyExeDependency (..))
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Language.Haskell.Extension (Extension (..), KnownExtension (..))
import Distribution.Utils.Path hiding (
    (<.>),
    (</>),
 )
import qualified Distribution.Utils.Path as Cabal.Path
import Distribution.Version

import qualified Data.ByteString.Lazy as LBS
import qualified Data.Map.Lazy as Map
import System.FilePath ((<.>))
import Latti.Analysis

--------------------------------------------------------------------------------

-- * The unit's programs

--------------------------------------------------------------------------------

-- | The programs a unit's build runs: the build environment's, which
-- the toolchain configured once for the project with every known
-- program on the path (DESIGN.md §8, "there is no configure step"), and
-- the executables the unit depends on that the plan builds, each at the
-- path the plan builds it to, with its package's version, whether it is
-- built yet or not, so that the plan is the same before a build and
-- after one. The project configuration's program arguments for this
-- package are applied, and the unit's path is prepended: those
-- executables' directories, then @extra-prog-path@, for a program that
-- runs another. Nothing is searched for or run here but what the
-- package requires and the plan does not build: what the package model
-- leaves in @build-tools@ (a legacy entry that names no executable), a
-- program on the PATH, which must be found, or the build fails here.
--
-- The programs run with the environment latti has. cabal-install also
-- puts the unit's path and the data directories of the plan's inplace
-- units into every program's environment, so that a Template Haskell
-- splice can run a build tool the plan built; latti does not
-- (latti/README.md): no action carries an environment, and a committed
-- export can name no helper. A Setup executable gets both,
-- 'setupEnvironment'.
unitProgramDb :: Logger -> BuildEnvironment -> ConcreteUnit -> [(String, FilePath, Version)] -> IO ProgramDb
unitProgramDb logger BuildEnvironment{envPrograms} unit@ConcreteUnit{unitConfigured = pkg} built = do
    progdb <-
        prependProgramSearchPath logger extraPaths [] $
            userSpecifyArgss (Map.toList (Unit.profileProgramArgs (unitProfile pkg))) $
                updateConfiguredProgs
                    (\m -> foldr (\(name, path, version) -> Map.insert name (simpleConfiguredProgram name (UserSpecified path)){programVersion = Just version}) m built)
                    (restoreProgramDb builtinPrograms envPrograms)
    Cabal.configureRequiredPrograms logger requiredBuildTools progdb
  where
    extraPaths = unitExeDependencyPaths unit ++ Unit.profileProgramPathExtra (unitProfile pkg)

    -- Cabal's configure required these; 'requiredBuildTools' in
    -- 'Distribution.Simple.Configure.configurePackage'. What is left in
    -- @build-tools@ in the package model's reading is a program on the PATH.
    requiredBuildTools :: [LegacyExeDependency]
    requiredBuildTools = do
        bi <- PD.enabledBuildInfos pkgDescr (unitAvailable pkg)
        let externBuildToolDeps =
                [ LegacyExeDependency (unUnqualComponentName eName) versionRange
                | ExeDependency name eName versionRange <- PD.buildToolDepends bi
                , name /= packageName pkgDescr
                ]
        externBuildToolDeps ++ PD.buildTools bi
      where
        pkgDescr = unitDescription pkg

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
    unit@ConcreteUnit{unitConfigured = pkg}
    UnitBuild{unitSetup, unitWorkDir, unitDistDir} =
        SetupScriptOptions
            { useCabalLibVersion = case unitSetup of
                SetupExecutable{setupCabalVersion} -> setupCabalVersion
                InLibrary -> unitCabalVersion pkg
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
              useExtraPathEnv = unitExeDependencyPaths unit ++ Unit.profileProgramPathExtra (unitProfile pkg)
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

-- | The command the Setup executable is compiled with: @ghc --make@ over
-- the setup script, against the setup dependencies and nothing else, in
-- the order Cabal's @renderGhcOptions@ gives the arguments
-- ("Latti.Analysis.Ghc"). A path is relative to the package's sources,
-- or absolute.
setupCompileCommand :: SetupScriptOptions -> BuildType -> [(ComponentId, PackageId)] -> [Arg FilePath]
setupCompileCommand options bt deps =
    concat
        [ [textArg "--make"]
        , [textArg "-fbuilding-cabal-package"]
        , [textArg "-odir", pathArg (getSymbolicPath (setupDir options))]
        , [textArg "-hidir", pathArg (getSymbolicPath (setupDir options))]
        , [textArg "-i"]
        , -- A Custom or Hooks package's Setup may import modules beside it.
          [textArg "-i" <> pathArg "." | bt `elem` [Custom, Hooks]]
        , -- A version CPP macros .h file for the setup dependencies.
          [textArg "-optP-include", textArg "-optP" <> pathArg (getSymbolicPath (setupMacrosFile options))]
        , [textArg "-hide-all-packages"]
        , -- The package db paths are absolute: every unit's is under the
          -- project's build directory, whose root is found absolute. The
          -- setup dependencies are exclusive: only the given ones can be
          -- used.
          packageDbArguments (usePackageDB options)
        , concat [[textArg "-package-id", textArg (prettyShow ipid)] | ipid <- ordNubRight (map fst deps)]
        , -- -XNoImplicitPrelude avoids depending on base when compiling
          -- a Setup.hs that names nothing of it.
          [ textArg flag
          | not (bt == Custom || any (isBasePkgId . snd) deps)
          , Just (Just flag) <- [lookup (DisableExtension ImplicitPrelude) (reverse (compilerExtensions (useCompiler options)))]
          ]
        , [inputArg (getSymbolicPath (setupHs options))]
        , [textArg "-o", outputArg (getSymbolicPath (setupProgFile options))]
        , [textArg "-threaded"]
        ]

-- | The version macros header the setup script is compiled with.
setupMacrosContents :: PackageIdentifier -> [(ComponentId, PackageId)] -> String
setupMacrosContents pkgId deps = generatePackageVersionMacros (pkgVersion pkgId) (map snd deps)

isBasePkgId :: PackageIdentifier -> Bool
isBasePkgId (PackageIdentifier pname _) = pname == mkPackageName "base"
