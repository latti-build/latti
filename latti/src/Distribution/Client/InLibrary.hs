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
-- "Latti.Execute" runs them (PLAN.md, action graph step 3). The copy,
-- register and test phases are still Cabal's, until steps 5 and 6.
module Distribution.Client.InLibrary (
    configureAction,
    build,
    copy,
    register,
    test,
)
where

import Latti.Analysis.Component (componentActions)
import Latti.Analysis.Sources (inventory)
import Latti.Execute (execute)
import Latti.Process (Stdio (..))

import Distribution.Backpack.DescribeUnitId (setupMessage')
import qualified Distribution.PackageDescription as PD
import Distribution.Simple.Build (addInternalBuildTools, createInternalPackageDB)
import Distribution.Simple.BuildTarget (readTargetInfos)
import Distribution.Simple.ConfigureScript (runConfigureScript)
import Distribution.Simple.Errors (CabalException (..))
import Distribution.Simple.Flag (fromFlag, pattern Flag, pattern NoFlag, toFlag)
import Distribution.Simple.PackageDescription (readHookedBuildInfo)
import Distribution.Simple.Utils (dieWithException, findHookedPackageDesc, ordNub, setupMessage)
import Distribution.Simple.Install (install_setupHooks)
import qualified Distribution.Simple.PackageIndex as Index
import qualified Distribution.Simple.Register as Cabal
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Simple.SetupHooks.Internal (noInstallHooks)
import qualified Distribution.Simple.Test as Cabal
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

import Control.Monad (foldM_, when)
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
-- of actions its analysis yields, run in that order. Between components
-- the package's internal package db and its internal build tools are
-- carried along, as Cabal's driver did; they go with per-unit package
-- dbs (PLAN.md, step 5). The flag says whether the libraries' ABI hashes
-- are wanted, which a store unit's registration reads.
build ::
    Logger ->
    Stdio ->
    Bool ->
    Cabal.BuildFlags ->
    LocalBuildInfo ->
    IO ()
build logger stdio wantAbiHash flags lbi = do
    let pkg = localPkgDescr lbi
        distPref = fromFlag (Cabal.buildDistPref flags)

    targets <- readTargetInfos logger pkg lbi (Cabal.buildTargets flags)
    let componentsToBuild = neededTargetsInBuildOrder' pkg lbi (map nodeKey targets)
    logDebug logger $
        "Component build order: "
            ++ intercalate ", " (map (prettyShow . componentLocalName . targetCLBI) componentsToBuild)

    when (null targets) $
        -- Only bother with this message if we're building the whole package
        setupMessage logger "Building" (packageId pkg)

    internalPackageDB <- createInternalPackageDB logger stdio lbi distPref
    curDir <- absoluteWorkingDirLBI lbi

    -- latti parallelises over units; a GHC job semaphore is never shared.
    let numJobs = toFlag $ case Cabal.buildNumJobs flags of
            Flag n -> NumJobs n
            NoFlag -> Serial

    -- A per-package build registers each library in place and adds it to
    -- the index the components after it are analysed against.
    foldM_
        ( \index target -> do
            let clbi = targetCLBI target
                bi = componentBuildInfo (targetComponent target)
                -- Include any build-tool-depends on build tools internal to the current package.
                lbi' =
                    lbi
                        { withPrograms = addInternalBuildTools curDir pkg lbi bi (withPrograms lbi)
                        , withPackageDB = withPackageDB lbi ++ [internalPackageDB]
                        , installedPkgs = index
                        }
            sources <- inventory logger lbi' target
            (actions, registered) <-
                either dieWithException return $
                    componentActions numJobs curDir distPref wantAbiHash target lbi' sources
            setupMessage' logger "Building" (packageId pkg) (componentLocalName clbi) (maybeComponentInstantiatedWith clbi)
            mapM_ (execute logger stdio lbi') actions
            return (maybe index (`Index.insert` index) registered)
        )
        (installedPkgs lbi)
        componentsToBuild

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
