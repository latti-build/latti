{-# LANGUAGE LambdaCase #-}

-- | The build phases latti runs in-library, on the 'LocalBuildInfo' that
-- "Latti.Provider" projects from the plan node: Cabal's build, copy,
-- register and test, with no hooks. There is no configure phase: what
-- Cabal's configure computed is a function of the plan and the build
-- environment (DESIGN.md §8). Simple and Configure packages run
-- in-library; a Configure unit adds one action in front of the build,
-- 'configureAction', which runs the package's @configure@ script and
-- merges the @.buildinfo@ it writes (DESIGN.md §3). Custom and Hooks
-- packages go through a Setup executable, driven by
-- "Distribution.Client.ProjectBuilding.UnpackedPackage".
module Distribution.Client.InLibrary (
    configureAction,
    build,
    copy,
    register,
    test,
)
where

import Distribution.Client.FileMonitor (MonitorFilePath)

import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Build (build_setupHooks, builtinPreBuildHooks)
import Distribution.Simple.ConfigureScript (runConfigureScript)
import Distribution.Simple.Errors (CabalException (..))
import Distribution.Simple.PackageDescription (readHookedBuildInfo)
import Distribution.Simple.Utils (dieWithException, findHookedPackageDesc, info, ordNub)
import Distribution.Simple.Install (install_setupHooks)
import qualified Distribution.Simple.PreProcess as Cabal
import qualified Distribution.Simple.Register as Cabal
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Simple.SetupHooks.Internal (noInstallHooks)
import qualified Distribution.Simple.Test as Cabal
import Distribution.Types.BuildType (BuildType (..))
import Distribution.Types.HookedBuildInfo (HookedBuildInfo, emptyHookedBuildInfo)
import Distribution.Simple.LocalBuildInfo (mbWorkDirLBI)
import Distribution.Types.LocalBuildInfo
import Distribution.Utils.Path (getSymbolicPath, interpretSymbolicPath)
import Distribution.Verbosity (Verbosity, VerbosityHandles, verbosityHandles)

import Control.Monad (when)
import Data.List ((\\))
import System.Directory (doesDirectoryExist)

-- | The configure action of a @build-type: Configure@ unit, and the merge
-- of its output: run the package's @configure@ script in the unit's build
-- directory, with Cabal's 'runConfigureScript', and add the @.buildinfo@
-- it writes there, if it writes one, to the main library and the
-- executables, as Cabal's @autoconfSetupHooks@ do. With 'False' the
-- script is not run again and the @.buildinfo@ of its last run is read,
-- unless the build directory is gone, in which case it is run anyway.
--
-- The 'LocalBuildInfo' is the unit's projection; only the merge changes
-- it. Its configure flags give the script's arguments, as Cabal's
-- configure flags did: the install directories, the extra include and
-- library directories, and the C compiler.
configureAction :: Verbosity -> Bool -> LocalBuildInfo -> IO LocalBuildInfo
configureAction verbosity rerun lbi = do
    ran <- doesDirectoryExist (interpretSymbolicPath mbWorkDir (buildDir lbi))
    when (rerun || not ran) $
        runConfigureScript
            (verbosityHandles verbosity)
            (configFlags lbi)
            (flagAssignment lbi)
            (withPrograms lbi)
            (hostPlatform lbi)
    hbi <-
        findHookedPackageDesc verbosity mbWorkDir (buildDir lbi) >>= \case
            Nothing -> return emptyHookedBuildInfo
            Just infoFile -> do
                info verbosity $ "Reading parameters from " ++ getSymbolicPath infoFile
                readHookedBuildInfo verbosity mbWorkDir infoFile
    sanityCheckHookedBuildInfo verbosity (localPkgDescr lbi) hbi
    return lbi{localPkgDescr = PD.updatePackageDescription hbi (localPkgDescr lbi)}
  where
    mbWorkDir = mbWorkDirLBI lbi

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

build ::
    VerbosityHandles ->
    Cabal.BuildFlags ->
    LocalBuildInfo ->
    [String] ->
    IO [MonitorFilePath]
build verbHandles flags lbi _args =
    build_setupHooks
        (builtinPreBuildHooks Simple, const (return ()))
        verbHandles
        (localPkgDescr lbi)
        lbi
        flags
        Cabal.knownSuffixHandlers

copy ::
    VerbosityHandles ->
    Cabal.CopyFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
copy verbHandles flags lbi _args =
    install_setupHooks noInstallHooks verbHandles (localPkgDescr lbi) lbi flags

test ::
    VerbosityHandles ->
    Cabal.TestFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
test verb flags lbi args =
    Cabal.test args verb (localPkgDescr lbi) lbi flags

register ::
    Cabal.RegisterFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
register flags lbi _args = Cabal.register (localPkgDescr lbi) lbi flags
