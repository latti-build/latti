{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | @latti plan@: the action graph of the project, as JSON or as a Ninja
-- build (DESIGN.md §13; PLAN.md, action graph step 7). The action-level
-- query: what @latti build@ would run, as data, without running it.
--
-- The plan is made as for @build@, with the lock read and left alone,
-- and pruned to the targets; the test suites among them get their test
-- runs too, so that the export has a @test@ target. The sources of every
-- unit from a repository are fetched and unpacked first, since the
-- inventory of a component reads them. Then "Latti.Export" computes the
-- graph and a renderer writes it.
module Latti.Plan (
    PlanFormat (..),
    runPlan,
) where

import Latti.Analysis (Source (..), UnitBuild (..), analysePlan)
import Latti.ConcretePlan
import Latti.Export (planGraph)
import Latti.Export.Json (encodeGraph)
import Latti.Export.Ninja (writeNinjaExport)
import Latti.Logger (Logger, logInfo)
import Latti.Orchestration
import Latti.Targets

import Distribution.Client.DistDirLayout (DistDirLayout (..))
import Distribution.Client.FetchUtils (checkFetched, fetchPackage)
import Distribution.Client.HashValue (readFileHashValue, showHashValue)
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectBuilding (withUnpackedSources)
import Distribution.Client.ProjectConfig (projectConfigWithSolverRepoContext)
import Distribution.Client.ProjectConfig.Types (BuildTimeSettings (..), ProjectConfig (..))
import Distribution.Client.ProjectPlanning (TargetAction (..), pruneInstallPlanToTargets)
import Distribution.Client.ProjectPlanning.Types
import Distribution.Client.Types.PackageLocation (FetchedSource (..))
import qualified Distribution.Client.Utils.Json as J
import Distribution.Package (UnitId, installedUnitId, packageId)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Utils (die', writeFileAtomic)
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.Path (getSymbolicPath)

import qualified Data.ByteString.Builder as BB
import Data.Foldable (for_, traverse_)
import qualified Data.Map as Map
import System.Directory (doesDirectoryExist, makeAbsolute)
import System.FilePath ((</>))
import qualified System.IO as IO

-- | How the graph is written.
data PlanFormat
    = -- | JSON, to standard output or the file named.
      PlanJson
    | -- | A Ninja build, into the directory named, or @dist-latti/ninja@.
      PlanNinja
    deriving (Eq, Show)

-- | Run @latti plan@.
runPlan :: Logger -> BaseContext -> Options -> PlanFormat -> Maybe FilePath -> IO ()
runPlan logger ctx@BaseContext{..} opts@Options{optTargets} format output = do
    -- The lock is read, and left as it is: a query writes nothing.
    (elaboratedPlan, env) <- planProject logger ctx opts{optDryRun = True}

    -- What the targets name, and the test runs of the test suites among
    -- them.
    let named = namedPackages ctx
    TargetSelection{selectedTargets = buildTargets, selectionNotes} <-
        either (die' . unlines) pure (selectBuildTargets named elaboratedPlan optTargets)
    traverse_ (logInfo logger) selectionNotes
    TargetSelection{selectedTargets = testTargets} <-
        either (die' . unlines) pure (selectTestTargets named elaboratedPlan optTargets)
    let pruned = withTestTargets testTargets (pruneInstallPlanToTargets TargetActionBuild buildTargets elaboratedPlan)
        plan = concretise ctxDistDirLayout env pruned
    builds <- either die' return (analysePlan env ctxBuildSettings plan)

    -- The sources, in place.
    ensureSources logger ctx plan builds

    root <- makeAbsolute (distProjectRootDirectory ctxDistDirLayout)
    graph <- planGraph logger root (distDirectory ctxDistDirLayout) env ctxBuildSettings plan builds
    case format of
        PlanJson -> do
            let bytes = BB.toLazyByteString (J.encodeToBuilder (encodeGraph (envShared env) plan graph))
            case output of
                Nothing -> BB.hPutBuilder IO.stdout (BB.lazyByteString bytes <> BB.char7 '\n')
                Just file -> writeFileAtomic file bytes
        PlanNinja -> do
            dir <- makeAbsolute (maybe (distDirectory ctxDistDirLayout </> "ninja") id output)
            writeNinjaExport dir graph
            logInfo logger ("Wrote " ++ dir </> "build.ninja" ++ "; run from " ++ root ++ ": ninja -f " ++ relativeOrSame root (dir </> "build.ninja"))
  where
    relativeOrSame root path = case stripPrefix' (root ++ "/") path of
        Just rel -> rel
        Nothing -> path
    stripPrefix' prefix s
        | take (length prefix) s == prefix = Just (drop (length prefix) s)
        | otherwise = Nothing

-- | The plan with these test targets set on its units: the pruning gave
-- them as build targets, which builds the suites; this adds their runs.
withTestTargets :: Map.Map UnitId [ComponentTarget] -> ElaboratedInstallPlan -> ElaboratedInstallPlan
withTestTargets tests plan =
    InstallPlan.new (InstallPlan.planIndepGoals plan) $
        Graph.fromDistinctList (map setTests (InstallPlan.toList plan))
  where
    setTests node = case node of
        InstallPlan.Configured elab -> InstallPlan.Configured (set elab)
        InstallPlan.Installed elab -> InstallPlan.Installed (set elab)
        InstallPlan.PreExisting ipi -> InstallPlan.PreExisting ipi
    set elab = case Map.lookup (installedUnitId elab) tests of
        Just targets -> onTargets (\t -> t{targetsTest = targets}) elab
        Nothing -> elab

-- | Fetch and unpack the sources of every unit from a repository whose
-- source directory is not there yet, as the build would.
ensureSources :: Logger -> BaseContext -> ConcreteInstallPlan -> Map.Map UnitId UnitBuild -> IO ()
ensureSources logger BaseContext{ctxProjectConfig, ctxBuildSettings} plan builds =
    for_ (InstallPlan.toList plan) $ \node -> case node of
        InstallPlan.Configured unit
            | Just build@UnitBuild{unitSource = TarballSource{sourceLocation, sourceHash}, unitWorkDir} <- Map.lookup (installedUnitId unit) builds -> do
                unpacked <- doesDirectoryExist (getSymbolicPath unitWorkDir)
                if unpacked
                    then return ()
                    else do
                        fetched <- checkFetched sourceLocation
                        tarball <- case fetched of
                            Just (SourceTarball path) -> return path
                            Just (SourceDirectory dir) -> return dir
                            Nothing
                                | buildSettingOfflineMode ctxBuildSettings ->
                                    die' (prettyShow (packageId unit) ++ " is not in the package cache, and --offline does not allow downloading it.")
                                | otherwise ->
                                    projectConfigWithSolverRepoContext logger (projectConfigShared ctxProjectConfig) (projectConfigBuildOnly ctxProjectConfig) $ \repoctx -> do
                                        source <- fetchPackage logger repoctx sourceLocation
                                        case source of
                                            SourceTarball path -> return path
                                            SourceDirectory dir -> return dir
                        for_ sourceHash $ \pinned -> do
                            actual <- readFileHashValue tarball
                            if actual /= pinned
                                then die' (tarball ++ " has SHA-256 " ++ showHashValue actual ++ ", and the plan pins " ++ showHashValue pinned ++ " for " ++ prettyShow (packageId unit) ++ ".")
                                else return ()
                        withUnpackedSources logger unit build tarball (return ())
        _ -> return ()
