{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE LambdaCase #-}

module Distribution.Client.InLibrary (
    libraryConfigureInputsFromElabPackage,
    configure,
    build,
    copy,
    register,
    test,
)
where

import Distribution.Backpack.DescribeUnitId (setupMessage')
import Distribution.Client.ProjectPlanning.Types
import Distribution.Client.FileMonitor ( MonitorFilePath )
import Distribution.Client.Types.ReadyPackage
    ( GenericReadyPackage(ReadyPackage) )

import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Compiler (Compiler, PackageDBStackCWD)
import Distribution.Simple.ConfigureScript (runConfigureScript)
import Distribution.Simple.PackageDescription (readHookedBuildInfo)
import Distribution.Types.Component (componentName)
import Distribution.Simple.Build (build_setupHooks, builtinPreBuildHooks)
import qualified Distribution.Simple.Configure as Cabal
import Distribution.Simple.Install (install_setupHooks)
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import qualified Distribution.Simple.PreProcess as Cabal
import Distribution.Simple.Program.Db
import qualified Distribution.Simple.Register as Cabal
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Simple.SetupHooks.Internal
import qualified Distribution.Simple.Test as Cabal
import Distribution.Simple.Utils
import Distribution.System (Platform)
import Distribution.Types.BuildType
import Distribution.Types.ComponentRequestedSpec
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.LocalBuildInfo
import Distribution.Utils.Path (
    getSymbolicPath,
    makeRelativePathEx,
    makeSymbolicPath,
    relativeSymbolicPath,
    (</>),
 )
import Distribution.Verbosity (
    Verbosity,
    VerbosityHandles,
    defaultVerbosityHandles,
    mkVerbosity,
 )

import Distribution.Simple.Errors (CabalException (..))
import Distribution.Types.HookedBuildInfo (HookedBuildInfo, emptyHookedBuildInfo)

import Data.List ((\\))
import System.Directory (canonicalizePath)

--------------------------------------------------------------------------------
-- Configure

data LibraryConfigureInputs = LibraryConfigureInputs
    { verbosityHandles :: VerbosityHandles
    , compiler :: Compiler
    , platform :: Platform
    , buildType :: BuildType
    , compRequested :: Maybe PD.ComponentName
    , localBuildConfig :: LBC.LocalBuildConfig
    , packageDBStack :: PackageDBStackCWD
    , packageDescription :: PD.PackageDescription
    , gPackageDescription :: PD.GenericPackageDescription
    , flagAssignment :: PD.FlagAssignment
    , installedPkgIndex :: InstalledPackageIndex
    }

libraryConfigureInputsFromElabPackage ::
    VerbosityHandles ->
    BuildType ->
    ProgramDb ->
    ElaboratedSharedConfig ->
    ElaboratedReadyPackage ->
    InstalledPackageIndex ->
    -- | targets
    [String] ->
    LibraryConfigureInputs
libraryConfigureInputsFromElabPackage
    verbHandles
    bt
    progDb
    -- NB: don't use the ProgramDb from the ElaboratedSharedConfig;
    -- that one is only for the compiler itself and not for the package.
    shared@ElaboratedSharedConfig
        { pkgConfigPlatform = plat
        , pkgConfigCompiler = compil
        }
    (ReadyPackage pkg)
    ipi
    userTargets =
        LibraryConfigureInputs
            { verbosityHandles = verbHandles
            , compiler = compil
            , platform = plat
            , buildType =
                -- NB: don't get the build-type from 'pkgDescr',
                -- because for Configure build-type we rewrite the build-type
                -- to Simple for components that are neither the main library
                -- nor an executable.
                --
                -- See also 'isMainLibOrExeComponent'.
                bt
            , compRequested =
                case elabPkgOrComp pkg of
                    ElabComponent elabComp
                        | Just elabCompNm <- compComponentName elabComp ->
                            Just elabCompNm
                    _ -> Nothing
            , localBuildConfig =
                LBC.LocalBuildConfig
                    { LBC.extraConfigArgs = userTargets
                    , LBC.withPrograms = progDb
                    , LBC.withBuildOptions = elabBuildOptions pkg
                    }
            , packageDBStack = elabPackageDBStack shared pkg
            , packageDescription = pkgDescr
            , gPackageDescription = gpkgDescr
            , flagAssignment = elabFlagAssignment pkg
            , installedPkgIndex = ipi
            }
      where
        pkgDescr = elabPkgDescription pkg
        gpkgDescr = elabGPkgDescription pkg

configure ::
    LibraryConfigureInputs ->
    Cabal.ConfigFlags ->
    IO LocalBuildInfo
configure
    LibraryConfigureInputs
        { verbosityHandles = verbHandles
        , platform = plat
        , compiler = compil
        , buildType = bt
        , compRequested = mbComp
        , localBuildConfig = lbc0
        , packageDBStack = packageDBs
        , packageDescription = pkgDescr
        , gPackageDescription = gpkgDescr
        , flagAssignment = flagAssgn
        , installedPkgIndex = ipi
        }
    cfg = do
        -- Here, we essentially want to call the Cabal library 'configure' function,
        -- but skipping over all the steps we don't need such as rediscovering the
        -- compiler or re-resolving the conditionals in the package, as we have done
        -- all of that already.
        --
        -- To achieve this, we call the Cabal 'configureFinal' function which skips
        -- these preparatory steps.
        let verbFlags = Cabal.fromFlag $ Cabal.configVerbosity cfg
            verbosity = mkVerbosity verbHandles verbFlags
            mbWorkDir = Cabal.flagToMaybe $ Cabal.configWorkingDir cfg
            confHooks =
                configureHooks $
                    buildTypeSetupHooks bt

        let pkgId :: PD.PackageIdentifier
            pkgId = PD.package pkgDescr

        -- cabal-install uses paths relative to the current working directory,
        -- while the Cabal library expects symbolic paths. Perform the conversion here
        -- by making the paths absolute.
        packageDBs' <- traverse (traverse $ fmap makeSymbolicPath . canonicalizePath) packageDBs

        -- Configure package
        case mbComp of
            Nothing -> setupMessage verbosity "Configuring" pkgId
            Just cname ->
                setupMessage'
                    verbosity
                    "Configuring"
                    pkgId
                    cname
                    (Just (Cabal.configInstantiateWith cfg))

        -- TODO: we should implement recompilation checking on the level of
        -- individual components, so that we only re-configure the components that
        -- need reconfiguring (including running their hooks). See #11761.
        lbc1 <- case preConfPackageHook confHooks of
            Nothing -> return lbc0
            Just hk -> Cabal.runPreConfPackageHook cfg compil plat lbc0 hk
        let compRequestedSpec =
                maybe
                    ComponentRequestedSpec
                        { testsRequested = Cabal.fromFlag (Cabal.configTests cfg)
                        , benchmarksRequested = Cabal.fromFlag (Cabal.configBenchmarks cfg)
                        }
                    OneComponentRequestedSpec
                    mbComp

        -- NB: it's OK to discard constraints here: we already have a finalized PackageDescription
        -- in hand, and we are using exact UnitIds for all dependencies (this corresponds
        -- to using --exact-configuration and --dependency flags with the Setup CLI).
        (_allConstraints, pkgInfo) <-
            -- Use cabal-install's running InstalledPackageIndex 'ipi' to skip over
            -- having to invoke ghc-pkg once per package.
            --
            -- See (ProjIPI3) from Note [Per-project InstalledPackageIndex]
            -- in Distribution.Client.ProjectBuilding.
            Cabal.computePackageInfoFromIndex verbHandles cfg gpkgDescr ipi

        -- Post-configure hooks & per-component configure
        lbi1 <-
            Cabal.configureFinal
                verbHandles
                confHooks
                cfg
                lbc1
                (gpkgDescr, pkgDescr)
                flagAssgn
                compRequestedSpec
                compil
                plat
                packageDBs'
                pkgInfo

        -- Remember the .cabal filename if we know it.
        pkgDescrFilePath <-
            case Cabal.flagToMaybe $ Cabal.configCabalFilePath cfg of
                Just pkgFile -> return pkgFile
                Nothing -> relativeSymbolicPath <$> tryFindPackageDesc verbosity mbWorkDir
        return $ lbi1{pkgDescrFile = Just pkgDescrFilePath}

--------------------------------------------------------------------------------
-- Build

build ::
    VerbosityHandles ->
    Cabal.BuildFlags ->
    LocalBuildInfo ->
    [String] ->
    IO [MonitorFilePath]
build verbHandles flags lbi _args =
    build_setupHooks (preBuildHook, postBuildHook) verbHandles pkgDescr lbi flags Cabal.knownSuffixHandlers
  where
    hooks = buildTypeSetupHooks bt
    -- (Recall that pre-build hooks are treated specially;
    -- see 'buildTypeSetupHooks' and Cabal's 'builtinPreBuildHooks'.)
    preBuildHook = builtinPreBuildHooks bt
    postBuildHook
        | Just postBuild <- postBuildComponentHook $ buildHooks hooks =
            postBuild
        | otherwise =
            const $ return ()
    pkgDescr = localPkgDescr lbi
    bt = PD.buildType pkgDescr

--------------------------------------------------------------------------------
-- Haddock

copy ::
    VerbosityHandles ->
    Cabal.CopyFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
copy verbHandles flags lbi _args =
    install_setupHooks hooks verbHandles pkgDescr lbi flags
  where
    hooks = installHooks $ buildTypeSetupHooks bt
    pkgDescr = localPkgDescr lbi
    bt = PD.buildType pkgDescr

--------------------------------------------------------------------------------
-- Test, bench, register.
--
-- NB: no hooks into these phases.

test ::
    VerbosityHandles ->
    Cabal.TestFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
test verb flags lbi args =
    Cabal.test args verb pkgDescr lbi flags
  where
    pkgDescr = localPkgDescr lbi

register ::
    Cabal.RegisterFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
register flags lbi _args = Cabal.register pkgDescr lbi flags
  where
    pkgDescr = localPkgDescr lbi

--------------------------------------------------------------------------------
-- Hooks for the build types that run in-library

-- latti never runs a @build-type: Hooks@ package in-library: such packages
-- always go through an external Setup executable (see
-- "Distribution.Client.ProjectBuilding.UnpackedPackage"). cabal-install
-- instead talks to a separately compiled hooks executable through the
-- @hooks-exe@ package; that protocol is not carried over. So the only build
-- types that reach this module are Simple and Configure, and their hooks are
-- Cabal's own. Pre-build hooks are Cabal's 'builtinPreBuildHooks'.
buildTypeSetupHooks :: BuildType -> SetupHooks
buildTypeSetupHooks bt = case bt of
    Configure -> autoconfSetupHooks
    _ -> noSetupHooks

-- | The hooks of @build-type: Configure@: run the package's @configure@
-- script once the package is configured, and feed the @.buildinfo@ it
-- writes into each component. Cabal's 'Distribution.Simple.autoconfSetupHooks'.
autoconfSetupHooks :: SetupHooks
autoconfSetupHooks =
    noSetupHooks
        { configureHooks =
            noConfigureHooks
                { postConfPackageHook = Just postConfPackage
                , preConfComponentHook = Just preConfComponent
                }
        }
  where
    postConfPackage :: PostConfPackageInputs -> IO ()
    postConfPackage
        PostConfPackageInputs
            { localBuildConfig = LBC.LocalBuildConfig{LBC.withPrograms = progs}
            , packageBuildDescr =
                LBC.PackageBuildDescr
                    { LBC.configFlags = cfg
                    , LBC.flagAssignment = flags
                    , LBC.hostPlatform = plat
                    }
            } =
            runConfigureScript defaultVerbosityHandles cfg flags progs plat

    preConfComponent :: PreConfComponentInputs -> IO PreConfComponentOutputs
    preConfComponent
        PreConfComponentInputs
            { packageBuildDescr =
                LBC.PackageBuildDescr
                    { LBC.configFlags = cfg
                    , LBC.localPkgDescr = pkgDescr
                    }
            , component = comp
            } = do
            let verbosity = mkVerbosity defaultVerbosityHandles (Cabal.fromFlag $ Cabal.configVerbosity cfg)
                mbWorkDir = Cabal.flagToMaybe $ Cabal.configWorkingDir cfg
            distDir <- Cabal.findDistPrefOrDefault (Cabal.configDistPref cfg)
            -- Read the .buildinfo file, if the configure script wrote one,
            -- and apply it to the main library and the executables.
            let buildInfoDir = distDir </> makeRelativePathEx "build"
            hbi <-
                findHookedPackageDesc verbosity mbWorkDir buildInfoDir >>= \case
                    Nothing -> return emptyHookedBuildInfo
                    Just infoFile -> do
                        info verbosity $ "Reading parameters from " ++ getSymbolicPath infoFile
                        readHookedBuildInfo verbosity mbWorkDir infoFile
            sanityCheckHookedBuildInfo verbosity pkgDescr hbi
            let compName = componentName comp
            diff <- case hookedBuildInfoComponentDiff_maybe hbi compName of
                Nothing -> return $ emptyComponentDiff compName
                Just doDiff -> doDiff
            return PreConfComponentOutputs{componentDiff = diff}

-- | A @.buildinfo@ file may only mention a library the package has and
-- executables it declares. Cabal's 'Distribution.Simple.sanityCheckHookedBuildInfo'.
sanityCheckHookedBuildInfo :: Verbosity -> PD.PackageDescription -> HookedBuildInfo -> IO ()
sanityCheckHookedBuildInfo verbosity PD.PackageDescription{PD.library = Nothing} (Just _, _) =
    dieWithException verbosity NoLibraryForPackage
sanityCheckHookedBuildInfo verbosity pkgDescr (_, hookExes)
    | exe1 : _ <- nonExistent =
        dieWithException verbosity $ SanityCheckHookedBuildInfo exe1
  where
    pkgExeNames = ordNub (map PD.exeName (PD.executables pkgDescr))
    hookExeNames = ordNub (map fst hookExes)
    nonExistent = hookExeNames \\ pkgExeNames
sanityCheckHookedBuildInfo _ _ _ = return ()
