{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE PatternSynonyms #-}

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
--
-- The build phase is latti's own driver: for each component in build
-- order, "Latti.Analysis.Component" lists its actions and
-- "Latti.Execute" runs them (PLAN.md, action graph step 3). There is no
-- copy phase; the register phase writes the unit's records itself
-- ("Distribution.Client.ProjectBuilding.UnpackedPackage") and the test
-- phase runs the record's test runs ("Latti.Test") (step 6).
module Distribution.Client.InLibrary (
    configureAction,
    componentTargets,
    build,
)
where

import Latti.Analysis.Component (componentActions)
import Latti.Analysis.Sources (inventory)
import Latti.Execute (execute)
import Latti.Process (Stdio (..))

import Distribution.Backpack.DescribeUnitId (setupMessage')
import qualified Distribution.PackageDescription as PD
import Distribution.Simple.BuildTarget (readTargetInfos)
import Distribution.Simple.ConfigureScript (runConfigureScript)
import Distribution.Simple.Errors (CabalException (..))
import Distribution.Simple.Flag (fromFlag, pattern Flag, pattern NoFlag, toFlag)
import Distribution.Simple.PackageDescription (readHookedBuildInfo)
import Distribution.Simple.Utils (dieWithException, findHookedPackageDesc, ordNub, setupMessage)
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Types.HookedBuildInfo (HookedBuildInfo, emptyHookedBuildInfo)
import Distribution.Types.ParStrat (ParStratX (..))
import Distribution.Types.TargetInfo (TargetInfo (..))
import Distribution.Simple.LocalBuildInfo
import Distribution.Types.LocalBuildInfo
import Distribution.Types.ComponentLocalBuildInfo (maybeComponentInstantiatedWith)
import Distribution.Utils.Graph (nodeKey)
import Distribution.Utils.Path (getSymbolicPath, interpretSymbolicPath)
import Distribution.Package (packageId)
import Distribution.Pretty (prettyShow)
import Latti.Logger (Logger, logDebug)

import Control.Monad (when)
import Data.Foldable (for_)
import Data.List ((\\), intercalate)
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
        findHookedPackageDesc mbWorkDir (buildDir lbi) >>= \case
            Nothing -> return emptyHookedBuildInfo
            Just infoFile -> do
                logDebug logger $ "Reading parameters from " ++ getSymbolicPath infoFile
                readHookedBuildInfo logger mbWorkDir infoFile
    sanityCheckHookedBuildInfo (localPkgDescr lbi) hbi
    return lbi{localPkgDescr = PD.updatePackageDescription hbi (localPkgDescr lbi)}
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

-- | The build phase: the unit's targets, in build order, each as the list
-- of actions its analysis yields, run in that order. Nothing is carried
-- from one component to the next: Cabal's driver registered each library
-- of a per-package build into an internal package db for the components
-- after it, and put the package's own build tools on their path, but an
-- in-library unit is one component, or a package too old
-- (@cabal-version@ before 1.8) for its executables to depend on its
-- library or on its build tools; with per-unit package dbs (PLAN.md,
-- step 5) both went. The first component's actions also copy the
-- package's data files into the unit's @data/@ (step 6).
build ::
    Logger ->
    Stdio ->
    Cabal.BuildFlags ->
    LocalBuildInfo ->
    IO ()
build logger stdio flags lbi = do
    let pkg = localPkgDescr lbi
        distPref = fromFlag (Cabal.buildDistPref flags)

    componentsToBuild <- componentTargets logger flags lbi

    -- latti parallelises over units; a GHC job semaphore is never shared.
    let numJobs = toFlag $ case Cabal.buildNumJobs flags of
            Flag n -> NumJobs n
            NoFlag -> Serial

    for_ (zip (True : repeat False) componentsToBuild) $ \(first, target) -> do
        let clbi = targetCLBI target
        sources <- inventory logger lbi target
        actions <-
            either dieWithException return $
                componentActions numJobs distPref first target lbi sources
        setupMessage' logger "Building" (packageId pkg) (componentLocalName clbi) (maybeComponentInstantiatedWith clbi)
        mapM_ (execute logger stdio lbi) actions

-- | The unit's targets, in build order: what the build flags name, or
-- every component of the unit.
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
