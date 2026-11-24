{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE PatternSynonyms #-}

-- | What of Cabal's in-library build the export asks for, on the
-- 'LocalBuildInfo' that "Latti.Provider" projects from the plan node:
-- a Configure unit's configure action, which runs the package's
-- @configure@ script and merges the @.buildinfo@ it writes (DESIGN.md
-- §3), and the unit's targets in build order. There is no configure
-- phase: what Cabal's configure computed is a function of the plan and
-- the build environment (DESIGN.md §8). There is no build phase either:
-- the engine runs the export's edges of "Latti.Analysis.Component"'s
-- actions ("Latti.Build").
module Distribution.Client.InLibrary (
    configureAction,
    componentTargets,
)
where

import Latti.Process (Stdio (..))

import qualified Distribution.PackageDescription as PD
import Distribution.Simple.BuildTarget (readTargetInfos)
import Distribution.Simple.ConfigureScript (runConfigureScript)
import Distribution.Simple.Errors (CabalException (..))
import Distribution.Simple.Utils (dieWithException, findHookedPackageDesc, ordNub, setupMessage)
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Types.HookedBuildInfo (HookedBuildInfo, emptyHookedBuildInfo)
import Distribution.Types.TargetInfo (TargetInfo (..))
import Distribution.Simple.LocalBuildInfo
import Distribution.Types.LocalBuildInfo
import Distribution.Utils.Graph (nodeKey)
import Distribution.Utils.Path (getSymbolicPath, interpretSymbolicPath)
import Distribution.Package (packageId)
import Distribution.Pretty (prettyShow)
import Latti.Logger (Logger, logDebug, logError)
import Latti.Package.Configure (Validation (..))
import qualified Latti.Package as Model
import Latti.PackageDescription (hookedBuildInfo, readBuildInfo)

import Control.Monad (when)
import qualified Data.ByteString as BS
import Data.Foldable (traverse_)
import Data.List ((\\), intercalate)
import System.Directory (doesDirectoryExist)

-- | The configure action of a @build-type: Configure@ unit, and the merge
-- of its output: run the package's @configure@ script in the unit's build
-- directory, with Cabal's 'runConfigureScript', and add the @.buildinfo@
-- it writes there, if it writes one, to the main library and the
-- executables, as Cabal's @autoconfSetupHooks@ do. The @.buildinfo@ is
-- read by the package model ("Latti.PackageDescription") and merged by
-- Cabal's 'PD.updatePackageDescription'; it is returned as the model
-- read it too, for the unit's components ("Latti.Analysis.Setting"). With 'False' the
-- script is not run again and the @.buildinfo@ of its last run is read,
-- unless the build directory is gone, in which case it is run anyway.
--
-- The 'LocalBuildInfo' is the unit's projection; only the merge changes
-- it. Its configure flags give the script's arguments, as Cabal's
-- configure flags did: the install directories, the extra include and
-- library directories, and the C compiler.
configureAction :: Logger -> Stdio -> Bool -> LocalBuildInfo -> IO (LocalBuildInfo, Maybe Model.BuildInfo)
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
    info <-
        findHookedPackageDesc mbWorkDir (buildDir lbi) >>= \case
            Nothing -> return Nothing
            Just infoFile -> do
                let path = getSymbolicPath infoFile
                logDebug logger $ "Reading parameters from " ++ path
                bytes <- BS.readFile (interpretSymbolicPath mbWorkDir infoFile)
                case readBuildInfo (localPkgDescr lbi) bytes of
                    Success info -> return (Just info)
                    Failure errs -> do
                        traverse_ (logError logger . ((path ++ ": ") ++)) errs
                        dieWithException $ FailedParsing path
    let hbi = maybe emptyHookedBuildInfo hookedBuildInfo info
    sanityCheckHookedBuildInfo (localPkgDescr lbi) hbi
    return (lbi{localPkgDescr = PD.updatePackageDescription hbi (localPkgDescr lbi)}, info)
  where
    mbWorkDir = mbWorkDirLBI lbi

-- | A @.buildinfo@ file may only mention a library the package has and
-- executables it declares. Cabal's 'Distribution.Simple.sanityCheckHookedBuildInfo'.
sanityCheckHookedBuildInfo :: PD.PackageDescription -> HookedBuildInfo -> IO ()
sanityCheckHookedBuildInfo PD.PackageDescription{PD.library = Nothing} (Just _, _) =
    dieWithException NoLibraryForPackage
sanityCheckHookedBuildInfo pkgDescr (_, hookExes)
    | exe1 : _ <- nonExistent =
        dieWithException $ SanityCheckHookedBuildInfo exe1
  where
    pkgExeNames = ordNub (map PD.exeName (PD.executables pkgDescr))
    hookExeNames = ordNub (map fst hookExes)
    nonExistent = hookExeNames \\ pkgExeNames
sanityCheckHookedBuildInfo _ _ = return ()

-- | The unit's targets, in build order: what the build flags name, or
-- every component of the unit. Nothing is carried from one component to
-- the next. Cabal's driver registers each library of a per-package build
-- into an internal package db for the components after it, and puts the
-- package's own build tools on their path; latti needs neither, because
-- an in-library unit is one component, or a package too old
-- (@cabal-version@ before 1.8) for its executables to depend on its
-- library or on its build tools, and every unit has a package db of its
-- own.
componentTargets :: Logger -> Cabal.BuildFlags -> LocalBuildInfo -> IO [TargetInfo]
componentTargets logger flags lbi = do
    let pkg = localPkgDescr lbi
    targets <- readTargetInfos logger pkg lbi (Cabal.buildTargets flags)
    let componentsToBuild = neededTargetsInBuildOrder' pkg lbi (map nodeKey targets)
    logDebug logger $
        "Component build order: "
            ++ intercalate ", " (map (prettyShow . componentLocalName . targetCLBI) componentsToBuild)

    when (null targets) $
        -- Only bother with this message if we're building the whole package
        setupMessage logger "Building" (packageId pkg)
    return componentsToBuild
