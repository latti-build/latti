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

import Latti.Process (Stdio (..))
import Distribution.Client.FileMonitor (MonitorFilePath)

import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Build (build_setupHooks, builtinPreBuildHooks)
import Distribution.Simple.ConfigureScript (runConfigureScript)
import Distribution.Simple.Errors (CabalException (..))
import Distribution.Simple.PackageDescription (readHookedBuildInfo)
import Distribution.Simple.Utils (dieWithException, findHookedPackageDesc, ordNub)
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
import Latti.Logger (Logger, logDebug)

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
configureAction :: Logger -> Stdio -> Bool -> LocalBuildInfo -> IO LocalBuildInfo
configureAction logger stdio rerun lbi = do
    ran <- doesDirectoryExist (interpretSymbolicPath mbWorkDir (buildDir lbi))
    when (rerun || not ran) $
        runConfigureScript
            logger
            stdio
            (configFlags lbi)
            (flagAssignment lbi)
            (withPrograms lbi)
            (hostPlatform lbi)
    hbi <-
        findHookedPackageDesc logger mbWorkDir (buildDir lbi) >>= \case
            Nothing -> return emptyHookedBuildInfo
            Just infoFile -> do
                logDebug logger $ "Reading parameters from " ++ getSymbolicPath infoFile
                readHookedBuildInfo logger mbWorkDir infoFile
    sanityCheckHookedBuildInfo logger (localPkgDescr lbi) hbi
    return lbi{localPkgDescr = PD.updatePackageDescription hbi (localPkgDescr lbi)}
  where
    mbWorkDir = mbWorkDirLBI lbi

-- | A @.buildinfo@ file may only mention a library the package has and
-- executables it declares. Cabal's 'Distribution.Simple.sanityCheckHookedBuildInfo'.
sanityCheckHookedBuildInfo :: Logger -> PD.PackageDescription -> HookedBuildInfo -> IO ()
sanityCheckHookedBuildInfo _logger PD.PackageDescription{PD.library = Nothing} (Just _, _) =
    dieWithException NoLibraryForPackage
sanityCheckHookedBuildInfo _logger pkgDescr (_, hookExes)
    | exe1 : _ <- nonExistent =
        dieWithException $ SanityCheckHookedBuildInfo exe1
  where
    pkgExeNames = ordNub (map PD.exeName (PD.executables pkgDescr))
    hookExeNames = ordNub (map fst hookExes)
    nonExistent = hookExeNames \\ pkgExeNames
sanityCheckHookedBuildInfo _ _ _ = return ()

build ::
    Logger -> Stdio ->
    Cabal.BuildFlags ->
    LocalBuildInfo ->
    [String] ->
    IO [MonitorFilePath]
build logger stdio flags lbi _args =
    build_setupHooks
        (builtinPreBuildHooks Simple, const (return ()))
        logger stdio
        (localPkgDescr lbi)
        lbi
        flags
        Cabal.knownSuffixHandlers

copy ::
    Logger -> Stdio ->
    Cabal.CopyFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
copy logger stdio flags lbi _args =
    install_setupHooks noInstallHooks logger stdio (localPkgDescr lbi) lbi flags

test ::
    Logger -> Stdio ->
    Cabal.TestFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
test logger stdio flags lbi args =
    Cabal.test args logger stdio (localPkgDescr lbi) lbi flags

register ::
    Logger ->
    Stdio ->
    Cabal.RegisterFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
register logger stdio flags lbi _args = Cabal.register logger stdio (localPkgDescr lbi) lbi flags
