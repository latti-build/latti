{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}

-- | A package's component graph, from its package model configured
-- (DESIGN.md §2): the components that are built, which of them depends
-- on which, and in what order they are configured.
--
-- A component depends on another of its package through
-- @build-tool-depends@, on one of the package's executables, and through
-- @build-depends@, on one of its libraries. Those are the only edges: a
-- dependency on another package is the solver's.
module Latti.ComponentGraph (
    ComponentGraph,
    packageComponentGraph,
    graphComponents,
    needingLibrary,
    renderComponentGraph,

    -- * A cycle
    ComponentCycle (..),
    renderComponentCycle,
) where

import Data.Array (listArray, (!))
import qualified Data.Graph as G
import Data.List.NonEmpty (NonEmpty)
import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe)
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T

import qualified Distribution.Types.ComponentName as C
import qualified Distribution.Types.ComponentRequestedSpec as C
import qualified Distribution.Types.LibraryName as C
import Distribution.Pretty (prettyShow)
import Distribution.Types.PackageId (PackageIdentifier)

import Latti.Package
import Latti.PackageDescription (Configured (..), ConfiguredPackage (..))
import Latti.Unit.Model (unqualified)

-- | The components that are built, each with the components of its
-- package it depends on, in an order where a component comes after the
-- ones it depends on.
newtype ComponentGraph = ComponentGraph [(C.ComponentName, [C.ComponentName])]
    deriving (Eq, Show)

-- | Components that depend on each other, in their order as names.
newtype ComponentCycle = ComponentCycle (NonEmpty C.ComponentName)
    deriving (Eq, Show)

-- | The graph of the components that are buildable and requested, or the
-- components that depend on each other in a cycle.
--
-- A component's dependencies are its @build-tool-depends@ on the
-- package's executables, in the order of the file, then the package's
-- libraries its @build-depends@ names in any block that holds, each once,
-- in their order as names: the order of the description that cabal's
-- @finalizePD@ gives, whose dependencies are joined by package.
--
-- The order of the components is the one Cabal's
-- @Distribution.Backpack.ComponentsGraph@ gives, so that the planner
-- configures them in the order it did: the reverse of a topological
-- order of the graph whose edges go from a component to those that
-- depend on it, its vertices numbered in the order of the components'
-- names.
packageComponentGraph :: C.ComponentRequestedSpec -> ConfiguredPackage -> Either ComponentCycle ComponentGraph
packageComponentGraph requested cp =
    case concat [vs | G.CyclicSCC vs <- G.stronglyConnComp [(n, n, ds) | (n, ds) <- nodes]] of
        c : cs -> Left (ComponentCycle (NonEmpty.fromList (Set.toList (Set.fromList (c : cs)))))
        [] -> Right (ComponentGraph [table ! v | v <- G.topSort (G.transposeG graph)])
  where
    nodes = Map.toList (Map.fromList built)
    vertices = Map.fromList (zip (map fst nodes) [0 ..])
    bounds = (0, length nodes - 1)
    graph = listArray bounds [mapMaybe (`Map.lookup` vertices) ds | (_, ds) <- nodes]
    table = listArray bounds nodes

    built =
        [ (n, deps)
        | (n, (b, blocks)) <- everyComponent
        , buildable b
        , C.componentNameRequested requested n
        , let deps = tools b ++ libraries blocks
        ]

    self = packageName (configuredPackage cp)

    tools b = [C.CExeName (unqualified e) | ExeDependency p e _ <- buildToolDepends b, p == self]

    libraries blocks =
        map C.CLibName . Set.toList . Set.fromList $
            [library l | b <- blocks, Dependency p _ ls <- buildDepends b, p == self, l <- Set.toList ls]

    library MainLibrary = C.LMainLibName
    library (SubLibrary n) = C.LSubLibName (unqualified n)

    everyComponent =
        concat
            [ [(C.CLibName C.LMainLibName, fields c) | Just c <- [configuredLibrary cp]]
            , [(C.CLibName (C.LSubLibName (unqualified n)), fields c) | (n, c) <- configuredSublibraries cp]
            , [(C.CExeName (unqualified n), fields c) | (n, c) <- configuredExecutables cp]
            , [(C.CTestName (unqualified n), fields c) | (n, c) <- configuredTestSuites cp]
            , [(C.CBenchName (unqualified n), fields c) | (n, c) <- configuredBenchmarks cp]
            ]

    -- A component's fields joined, and those of each of its blocks that
    -- hold.
    fields :: Configured a -> (BuildFields, [BuildFields])
    fields Configured{configuredComponent, configuredBlocks} = (componentBuildFields configuredComponent, configuredBlocks)

-- | The components, in the graph's order, each with the components of
-- its package it depends on.
graphComponents :: ComponentGraph -> [(C.ComponentName, [C.ComponentName])]
graphComponents (ComponentGraph cs) = cs

-- | The components that depend on a library of their package, directly or
-- not, and the libraries.
needingLibrary :: ComponentGraph -> Set C.ComponentName
needingLibrary (ComponentGraph cs) = close (Set.fromList [n | (n@(C.CLibName _), _) <- cs])
  where
    close found = case Set.fromList [n | (n, ds) <- cs, any (`Set.member` found) ds] `Set.union` found of
        more
            | more == found -> found
            | otherwise -> close more

-- | The graph as the planner reports it: a line for each component, and
-- under it, indented, a line for each dependency.
renderComponentGraph :: ComponentGraph -> [Text]
renderComponentGraph (ComponentGraph cs) =
    concat [("component " <> name n) : ["    dependency " <> name d | d <- ds] | (n, ds) <- cs]
  where
    name = T.pack . prettyShow

-- | A cycle, as an error of the package.
renderComponentCycle :: PackageIdentifier -> ComponentCycle -> Text
renderComponentCycle pkgid (ComponentCycle names) =
    "The components of "
        <> T.pack (prettyShow pkgid)
        <> " depend on each other in a cycle: "
        <> T.intercalate ", " [T.pack (C.componentNameStanza n) | n <- NonEmpty.toList names]
        <> "."
