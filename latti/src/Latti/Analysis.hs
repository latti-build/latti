{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | What building one unit consists of, as data (DESIGN.md §8,
-- 2026-10-14). The analysis of a concrete unit yields a 'UnitBuild': where
-- its sources come from, how its phases run, and what each phase is
-- given. Nothing here runs anything. The builder
-- ("Distribution.Client.ProjectBuilding.UnpackedPackage") interprets the
-- record, and the plan report prints it ('unitSteps').
--
-- This is the unit record of @PLAN.md@ ("Before M0: the action graph and
-- self-hosting", step 2): the phases cabal-install's builder ran as @IO@
-- closures, as values. The build phase's value is interpreted as the list
-- of the components' actions ("Latti.Analysis.Component", step 3).
module Latti.Analysis (
    -- * The unit record
    UnitBuild (..),
    Source (..),
    SetupMode (..),
    ConfigureStep (..),
    BuildStep (..),
    Install (..),
    CopyStep (..),
    RegisterStep (..),
    TestStep (..),

    -- * Analysis
    analysePlan,
    analyseUnit,
    setupDependencies,

    -- * Reporting
    unitSteps,
) where

import Distribution.Client.HashValue (HashValue)
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectBuilding.SetupFlags
import Distribution.Client.ProjectConfig.Types (BuildTimeSettings (..))
import Distribution.Client.ProjectPlanning.Types
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..))
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import qualified Distribution.InstalledPackageInfo as Installed
import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (PackageDBStackCWD)
import qualified Distribution.Simple.Program.HcPkg as HcPkg
import qualified Distribution.Simple.Setup as Cabal
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.Types.BuildType (BuildType (..))
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Utils.Path (CWD, Dist, FileOrDir (..), Pkg, SymbolicPath, makeRelativePathEx, makeSymbolicPath, relativeSymbolicPath)
import Distribution.Version (Version)
import Latti.ConcretePlan

import qualified Data.Map.Strict as Map
import Data.Map.Strict (Map)
import Data.Functor.Identity (Identity (..))
import System.FilePath (makeRelative, normalise, (</>))

--------------------------------------------------------------------------------
-- The unit record

-- | What building one unit consists of. Every field is a function of the
-- plan, the build environment and the build settings; nothing in it is
-- found out by building.
data UnitBuild = UnitBuild
    { unitSource :: Source
    , unitWorkDir :: SymbolicPath CWD (Dir Pkg)
    -- ^ The directory the unit is built in: where its sources are, or are
    -- unpacked to.
    , unitDistDir :: SymbolicPath Pkg (Dir Dist)
    -- ^ Its build directory, relative to that.
    , unitSetup :: SetupMode
    , unitConfigure :: ConfigureStep
    , unitBuildStep :: Maybe BuildStep
    -- ^ 'Nothing' when the unit has no build, test or benchmark targets.
    , unitInstall :: Install
    , unitTest :: Maybe TestStep
    -- ^ 'Nothing' when the unit has no test targets.
    }

-- | Where the unit's sources come from.
data Source
    = -- | A local package: its sources are in 'unitWorkDir' already.
      LocalSource
    | -- | A tarball, fetched if need be and unpacked into 'unitWorkDir'.
      TarballSource
        { sourceLocation :: PackageLocation
        , sourceHash :: Maybe HashValue
        -- ^ The SHA-256 the plan pins for the tarball; one that does not
        -- match is refused rather than unpacked.
        , sourceScratch :: Bool
        -- ^ A store unit is unpacked under the scratch directory and its
        -- directory removed after the build; an inplace tarball is
        -- unpacked once, under the project's build directory.
        }

-- | How the unit's phases run.
data SetupMode
    = -- | In the Cabal library latti carries, on the 'LocalBuildInfo'
      -- projected from the plan node ("Latti.Provider"): Simple and
      -- Configure packages.
      InLibrary
    | -- | Through the package's own Setup executable: Custom and Hooks
      -- packages.
      SetupExecutable
        { setupBuildType :: BuildType
        , setupCabalVersion :: Version
        -- ^ The Cabal the executable is compiled against, which also
        -- fixes its command line.
        , setupPackages :: [(ComponentId, PackageId)]
        -- ^ What it is compiled against, and all it sees:
        -- 'setupDependencies'.
        }

-- | The configure phase.
data ConfigureStep
    = -- | Nothing to configure: the projection of the plan node is not a
      -- step.
      NoConfigure
    | -- | A Configure unit's main library or executable: run the package's
      -- @configure@ script and merge the @.buildinfo@ it writes
      -- (DESIGN.md §3).
      ConfigureScript
    | -- | @Setup configure@ with these flags and arguments.
      SetupConfigure Cabal.ConfigFlags [String]

-- | The build phase: what @Setup build@, or the in-library build, is given.
data BuildStep = BuildStep
    { buildFlags :: Cabal.BuildFlags
    , buildArgs :: [String]
    }

-- | The install phase, which also says which build style the unit has.
data Install
    = -- | An inplace unit: register into the project's db, when the unit
      -- has a library.
      RegisterInplace (Maybe RegisterStep)
    | -- | A store unit: copy into an image directory, commit it to the
      -- store, and register into the store db, when the unit has a
      -- library.
      InstallIntoStore CopyStep (Maybe RegisterStep)

-- | @Setup copy@; the destination, an image directory under the scratch
-- directory, is chosen when it runs.
data CopyStep = CopyStep
    { copyCommonFlags :: Cabal.CommonSetupFlags
    , copyArgs :: [String]
    }

-- | Registration: @Setup register@ writes the unit's registration file,
-- latti reads it back, sets the unit id, and registers it itself. The
-- file's path is chosen when it runs.
data RegisterStep = RegisterStep
    { registerCommonFlags :: Cabal.CommonSetupFlags
    , registerDBs :: PackageDBStackCWD
    , registerOptions :: HcPkg.RegisterOptions
    }

-- | The test phase: what @Setup test@ is given.
data TestStep = TestStep
    { testFlags :: Cabal.TestFlags
    , testArgs :: [String]
    }

--------------------------------------------------------------------------------
-- Analysis

-- | The record of every unit the plan builds, keyed by unit id, or why
-- one cannot be built.
analysePlan ::
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    Either String (Map UnitId UnitBuild)
analysePlan env settings plan =
    fmap Map.fromList $
        sequence
            [ (,) (installedUnitId unit) <$> analyseUnit env settings plan unit
            | InstallPlan.Configured unit <- InstallPlan.toList plan
            ]

-- | The record of one unit: a pure function of the plan, the environment
-- and the settings. A Hooks package whose setup closure lacks Cabal is
-- refused here, as the Setup compile used to. The package db paths a
-- Setup executable is given are absolute already: the store's are, and
-- the project's are under its root, which is found absolute.
analyseUnit ::
    BuildEnvironment ->
    BuildTimeSettings ->
    ConcreteInstallPlan ->
    ConcreteUnit ->
    Either String UnitBuild
analyseUnit
    env@BuildEnvironment{envTempDirectory}
    BuildTimeSettings{buildSettingToolVerbosity, buildSettingKeepTempFiles}
    plan
    unit@ConcreteUnit{unitPlan = pkg} = do
        unitSetup <- case elabSetupScriptStyle pkg of
            SetupNonCustomInternalLib -> return InLibrary
            _ -> do
                deps <- setupDependencies plan pkg
                return
                    SetupExecutable
                        { setupBuildType = buildType
                        , setupCabalVersion = elabSetupScriptCliVersion pkg
                        , setupPackages = deps
                        }
        let unitConfigure = case unitSetup of
                InLibrary
                    | runsConfigureScript -> ConfigureScript
                    | otherwise -> NoConfigure
                SetupExecutable{} ->
                    SetupConfigure
                        ( runIdentity $
                            setupHsConfigureFlags
                                (Identity . makeSymbolicPath)
                                env
                                plan
                                unit
                                (commonFlags configureArgs)
                        )
                        configureArgs
        return
            UnitBuild
                { unitSource
                , unitWorkDir
                , unitDistDir
                , unitSetup
                , unitConfigure
                , unitBuildStep
                , unitInstall
                , unitTest
                }
      where
        buildType = PD.buildType (elabPkgDescription pkg)

        -- Configure's configure script can only affect the main library
        -- and the executables, through their .buildinfo files, so only
        -- those units run it: the other components of a Configure
        -- package are built as Simple. Each of those units runs it in its
        -- own build directory, as cabal-install's per-component build
        -- does; DESIGN.md §3 has it run once per package.
        runsConfigureScript = buildType == Configure && isMainLibOrExeComponent
        isMainLibOrExeComponent = case elabPkgOrComp pkg of
            -- A package built all together has at least a library or an
            -- executable.
            ElabPackage _ -> True
            ElabComponent ElaboratedComponent{compSolverName = CD.ComponentLib} -> True
            ElabComponent ElaboratedComponent{compSolverName = CD.ComponentExe _} -> True
            -- SubLib, FLib, Test, Bench or Setup.
            ElabComponent _ -> False

        -- Where the sources are, or go, and the build directory relative
        -- to there. A store unit is unpacked under the scratch directory
        -- with @dist@ inside, because a few custom Setup.hs scripts
        -- ignore @--builddir@ and look for @./dist@.
        (unitSource, unitWorkDir, unitDistDir) =
            case (elabPkgSourceLocation pkg, unitSourceDirectory unit) of
                (LocalUnpackedPackage dir, _) -> (LocalSource, makeSymbolicPath dir, distUnder dir)
                (loc@RepoTarballPackage{}, Just dir) ->
                    (TarballSource loc (elabPkgSourceHash pkg) False, makeSymbolicPath dir, distUnder dir)
                (loc@RepoTarballPackage{}, Nothing) ->
                    ( TarballSource loc (elabPkgSourceHash pkg) True
                    , makeSymbolicPath (envTempDirectory </> ("src-" ++ prettyShow (installedUnitId pkg)) </> prettyShow (packageId pkg))
                    , relativeSymbolicPath (makeRelativePathEx "dist")
                    )
        distUnder dir = makeSymbolicPath (makeRelative (normalise dir) (unitBuildDirectory unit))

        commonFlags targets =
            setupHsCommonFlags buildSettingToolVerbosity (Just unitWorkDir) unitDistDir targets buildSettingKeepTempFiles

        configureArgs = setupHsConfigureArgs pkg

        buildArgs = setupHsBuildArgs pkg
        buildStep = BuildStep{buildFlags = setupHsBuildFlags (commonFlags buildArgs), buildArgs}
        unitBuildStep = case elabBuildStyle pkg of
            -- A store unit is built whatever its targets say.
            BuildAndInstall -> Just buildStep
            BuildInplaceOnly{}
                | null (elabBuildTargets pkg)
                , -- NB: the test and benchmark suites have to be built too.
                  null (elabTestTargets pkg)
                , null (elabBenchTargets pkg) ->
                    Nothing
                | otherwise -> Just buildStep

        -- The copy copies what was built, no less.
        copyArgs = buildArgs

        register options
            | elabRequiresRegistration pkg =
                Just
                    RegisterStep
                        { registerCommonFlags = commonFlags []
                        , registerDBs = unitPackageDBStack unit
                        , registerOptions = options
                        }
            | otherwise = Nothing
        unitInstall = case elabBuildStyle pkg of
            BuildInplaceOnly{} -> RegisterInplace (register HcPkg.defaultRegisterOptions)
            BuildAndInstall ->
                InstallIntoStore
                    CopyStep{copyCommonFlags = commonFlags copyArgs, copyArgs}
                    ( register
                        HcPkg.defaultRegisterOptions
                            { HcPkg.registerMultiInstance = True
                            , HcPkg.registerSuppressFilesCheck = True
                            }
                    )

        testArgs = setupHsTestArgs pkg
        unitTest
            | null (elabTestTargets pkg) = Nothing
            | otherwise = Just TestStep{testFlags = setupHsTestFlags pkg (commonFlags testArgs), testArgs}

-- | The packages a Setup executable is compiled against, and the only ones
-- it sees: other packages in the environment are hidden, so the Setup
-- has no access to the rest of the store or the local package dbs. They
-- are the package's own @setup-depends@, as the solver resolved them,
-- and, for a Hooks package, the @Cabal@ library that its @Cabal-hooks@
-- brings into the setup closure: the generated @Setup.hs@
-- ('Distribution.Client.ProjectBuilding.UnpackedPackage.hooksSetupScript')
-- imports it, and @setup-depends@ need not name it. That is a dependency
-- of code latti writes, not a guess about the author's, so it is added
-- here rather than to the solver's input (DESIGN.md §17).
setupDependencies :: ConcreteInstallPlan -> ElaboratedConfiguredPackage -> Either String [(ComponentId, PackageId)]
setupDependencies plan pkg
    | PD.buildType (elabPkgDescription pkg) /= Hooks = Right direct
    | any ((== cabalName) . pkgName . snd) direct = Right direct
    | c : _ <- closureCabal = Right (direct ++ [c])
    | otherwise =
        Left $
            prettyShow (packageId pkg)
                ++ " has build-type: Hooks, but nothing in its setup-depends brings in Cabal,"
                ++ " which the Setup.hs latti generates for it imports. Add Cabal-hooks to its setup-depends."
  where
    cabalName = mkPackageName "Cabal"
    direct =
        [ (cid, srcid)
        | ConfiguredId srcid (Just (CLibName LMainLibName)) cid <- elabSetupDependencies pkg
        ]
    closureCabal =
        [ (cid, packageId node)
        | node <- InstallPlan.dependencyClosure plan [newSimpleUnitId cid | (cid, _) <- direct]
        , packageName node == cabalName
        , Just cid <- [mainLibrary node]
        ]
    mainLibrary :: ConcretePlanPackage -> Maybe ComponentId
    mainLibrary (InstallPlan.PreExisting ipi)
        | Installed.sourceLibName ipi == LMainLibName = Just (Installed.installedComponentId ipi)
        | otherwise = Nothing
    mainLibrary (InstallPlan.Configured unit) = unitMainLibrary unit
    mainLibrary (InstallPlan.Installed unit) = unitMainLibrary unit
    unitMainLibrary ConcreteUnit{unitPlan = elab} =
        case elabPkgOrComp elab of
            ElabPackage _ -> Just (elabComponentId elab)
            ElabComponent ElaboratedComponent{compSolverName = CD.ComponentLib} -> Just (elabComponentId elab)
            ElabComponent _ -> Nothing

--------------------------------------------------------------------------------
-- Reporting

-- | The unit's steps by name, in order, for the plan report: what @-v@
-- shows after the reason a unit is built, and what @--message-format
-- json@ lists.
unitSteps :: UnitBuild -> [String]
unitSteps UnitBuild{..} =
    concat
        [ ["unpack" | TarballSource{} <- [unitSource]]
        , ["compile Setup" | SetupExecutable{} <- [unitSetup]]
        , case unitConfigure of
            NoConfigure -> []
            ConfigureScript -> ["configure script"]
            SetupConfigure{} -> ["configure"]
        , ["build" | Just _ <- [unitBuildStep]]
        , case unitInstall of
            RegisterInplace mreg -> ["register" | Just _ <- [mreg]]
            InstallIntoStore _ mreg -> "copy" : ["register" | Just _ <- [mreg]]
        , ["test" | Just _ <- [unitTest]]
        ]
