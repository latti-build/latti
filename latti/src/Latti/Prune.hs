{-# LANGUAGE TypeFamilies #-}

-- | The configured target graph pruned to what one invocation asks for
-- (DESIGN.md §8): the units its targets name, with what each is to build,
-- and every unit they need.
--
-- A unit's targets are set, and the plan is cut to their closure in two
-- passes, since what a package built whole is configured with and what
-- its dependents need of it decide each other:
--
-- 1. The units the invocation names are the roots. A whole-package unit
--    is configured with the optional stanzas its targets name, and with
--    those whose every dependency is installed with the compiler. The
--    plan is cut to the closure of the roots, following only the
--    dependencies of the stanzas it is configured with.
-- 2. Now that the plan is known, a whole-package unit is also configured
--    with the stanzas whose every dependency is in it, and its
--    dependencies are cut to its stanzas. A unit that a unit of the plan
--    depends on builds its library, and one whose executable a unit runs
--    builds that.
--
-- A stanza whose dependencies are in the plan anyway is configured, so
-- that a package is not configured again because the targets moved from
-- a test suite to an executable: cabal-install's "sticky" test suites.
module Latti.Prune (
    TargetAction (..),
    pruneToTargets,
) where

import qualified Data.Map.Strict as Map
import Data.Map.Strict (Map)
import Data.Maybe (mapMaybe)
import qualified Data.Set as Set
import Data.Set (Set)
import Data.Foldable (fold)

import Distribution.Client.InstallPlan (GenericPlanPackage (..))
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..))
import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.Package (HasUnitId (..), UnitId, newSimpleUnitId, packageName)
import Distribution.Simple.Utils (ordNub)
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.Solver.Types.OptionalStanza (
    OptionalStanza (..),
    OptionalStanzaSet,
    optStanzaSetFromList,
    optStanzaSetMember,
    optStanzaSetToList,
 )
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.UnqualComponentName (packageNameToUnqualComponentName)
import qualified Distribution.Utils.Graph as Graph

import Latti.Unit (Backpack (..), Parts (..), Scope (..), Targets (..), Unit, UnitOf (..), UnitPlan, partOrder, setParts, setTargets)

-- | What the targets of an invocation ask of the components they name.
data TargetAction
    = -- | Build them.
      TargetActionBuild
    | -- | Run them as test suites.
      TargetActionTest
    | -- | Run them as benchmarks.
      TargetActionBench

-- | The plan cut to these targets, each unit with what it is to build.
-- The targets are the components the invocation names, by the unit that
-- is each; none of them is empty.
pruneToTargets :: TargetAction -> Map UnitId [ComponentName] -> UnitPlan -> UnitPlan
pruneToTargets action targets =
    InstallPlan.new
        . Graph.fromDistinctList
        . secondPass
        . firstPass
        . map (mapUnit (setRoot action targets))
        . InstallPlan.toList

type Node = GenericPlanPackage InstalledPackageInfo Unit

mapUnit :: (a -> b) -> GenericPlanPackage InstalledPackageInfo a -> GenericPlanPackage InstalledPackageInfo b
mapUnit _ (PreExisting ipi) = PreExisting ipi
mapUnit f (Configured unit) = Configured (f unit)
mapUnit f (Installed unit) = Installed (f unit)

-- | A root's targets: what the invocation names of it. What its dependents
-- need of it comes in the second pass.
setRoot :: TargetAction -> Map UnitId [ComponentName] -> Unit -> Unit
setRoot action targets unit = case Map.lookup (installedUnitId unit) targets of
    Nothing -> unit
    Just names -> setTargets (asked names (unitTargets unit)) unit
  where
    asked names t = case action of
        TargetActionBuild -> t{buildTargets = names}
        TargetActionTest -> t{testTargets = names}
        TargetActionBench -> t{benchTargets = names}

-- | A unit with the edges the closure follows: a whole-package unit's
-- dependencies cut to the stanzas it is configured with so far. The
-- edges are for the closure only; the unit keeps its own.
data Pruned = Pruned Unit [UnitId]

instance Graph.IsNode Pruned where
    type Key Pruned = UnitId
    nodeKey (Pruned unit _) = installedUnitId unit
    nodeNeighbors (Pruned _ deps) = deps

-- | The roots with their first stanzas, and the closure of the roots.
firstPass :: [Node] -> [Node]
firstPass nodes = maybe [] (map (mapUnit (\(Pruned unit _) -> unit))) (Graph.closure graph roots)
  where
    pruned = map (mapUnit prune) nodes
    prune unit = let unit' = withStanzas unit in Pruned unit' (neededDependencies unit')
    graph = Graph.fromDistinctList pruned
    roots = mapMaybe root pruned
    root (Configured (Pruned unit _)) | asks unit = Just (installedUnitId unit)
    root (Installed (Pruned unit _)) | asks unit = Just (installedUnitId unit)
    root _ = Nothing
    asks unit = let t = unitTargets unit in not (null (buildTargets t) && null (testTargets t) && null (benchTargets t))

    -- The stanzas the configuration asks for, those the targets name,
    -- and those whose dependencies are all installed with the compiler.
    withStanzas unit = case unitScope unit of
        WholePackage parts ->
            setParts
                parts
                    { partStanzas =
                        partStanzas parts
                            <> namedByTargets unit
                            <> withDependenciesIn installed unit parts
                    }
                unit
        OneComponent _ -> unit

    -- A component's dependencies are its own; a package's are cut to
    -- its stanzas.
    neededDependencies unit = case unitScope unit of
        OneComponent _ -> unitNeighbours unit
        WholePackage parts -> fold (CD.filterDeps (forStanzas (partStanzas parts)) (partOrder parts))

    installed = Set.fromList [installedUnitId ipi | PreExisting ipi <- nodes]

    namedByTargets unit =
        optStanzaSetFromList
            [ stanza
            | cname <- buildTargets t ++ testTargets t ++ benchTargets t
            , Just stanza <- [stanzaOf cname]
            ]
      where
        t = unitTargets unit

-- | Every whole-package unit with the stanzas whose dependencies are in
-- the plan and its dependencies cut to them; every unit with the
-- components its dependents need.
secondPass :: [Node] -> [Node]
secondPass nodes = map (mapUnit settle) nodes
  where
    settle unit =
        setTargets
            (unitTargets unit')
                { buildTargets =
                    ordNub $
                        buildTargets (unitTargets unit')
                            ++ [CLibName LMainLibName | installedUnitId unit `Set.member` neededAsLibrary]
                            ++ [ CExeName (packageNameToUnqualComponentName (packageName unit))
                               | installedUnitId unit `Set.member` neededAsTool
                               ]
                }
            unit'
      where
        unit' = case unitScope unit of
            WholePackage parts ->
                let stanzas = partStanzas parts <> withDependenciesIn inPlan unit parts
                 in setParts
                        parts
                            { partStanzas = stanzas
                            , partLibraries = CD.filterDeps (forStanzas stanzas) (partLibraries parts)
                            , partTools = CD.filterDeps (forStanzas stanzas) (partTools parts)
                            }
                        unit
            OneComponent _ -> unit

    inPlan = Set.fromList (map installedUnitId nodes)

    -- Every unit a unit of the plan builds against, a library included
    -- before it is instantiated, and every unit whose executable a unit
    -- runs. A package installed with the compiler needs nothing.
    neededAsLibrary =
        Set.fromList
            [ dep
            | Configured unit <- nodes
            , dep <- case unitScope unit of
                OneComponent _ -> backpackOrder (unitBackpack unit)
                WholePackage parts -> map (newSimpleUnitId . confInstId) (ordNub (fold (partLibraries parts)))
            ]
    neededAsTool =
        Set.fromList [newSimpleUnitId cid | Configured unit <- nodes, cid <- unitTools unit]

-- | The available stanzas of a whole-package unit whose every dependency
-- is in this set.
withDependenciesIn :: Set UnitId -> Unit -> Parts -> OptionalStanzaSet
withDependenciesIn available unit parts =
    optStanzaSetFromList
        [ stanza
        | stanza <- optStanzaSetToList (unitStanzasAvailable unit)
        , all (`Set.member` available) (CD.select (isStanza stanza) (partOrder parts))
        ]
  where
    isStanza TestStanzas (CD.ComponentTest _) = True
    isStanza BenchStanzas (CD.ComponentBench _) = True
    isStanza _ _ = False

-- | A component's dependencies count if it is no test suite or benchmark,
-- or if its stanza is configured.
forStanzas :: OptionalStanzaSet -> CD.Component -> a -> Bool
forStanzas stanzas component _ = case component of
    CD.ComponentTest _ -> TestStanzas `optStanzaSetMember` stanzas
    CD.ComponentBench _ -> BenchStanzas `optStanzaSetMember` stanzas
    _ -> True

-- | The stanza a component is, if it is a test suite or a benchmark.
stanzaOf :: ComponentName -> Maybe OptionalStanza
stanzaOf CTestName{} = Just TestStanzas
stanzaOf CBenchName{} = Just BenchStanzas
stanzaOf _ = Nothing
