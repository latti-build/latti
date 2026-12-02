-- | The resolved plan: the packages a resolution gives, with the edges
-- planning recovers between them ("Latti.LockedPlan"), which the
-- configured units are made from ("Latti.Unit.Make").
--
-- A package of the plan is built from source, with the flags and the
-- optional stanzas the resolution gave it, the packages each of its
-- components and its Setup depend on, and the namespaces it was reached
-- in (@DESIGN.md@ §5); or it is installed with the compiler, with the
-- installed packages it depends on. Within a namespace a package has one
-- configuration (§6), so a package built from source is in the plan
-- once, by its id, whichever namespaces it is in.
module Latti.Resolved (
    ResolvedPlan (..),
    ResolvedPackage (..),
    InstalledPackage (..),
    Ref (..),
    refPackageId,
    planNamespaces,
    dependencyOrder,
    libraryEdges,
    libraryClosure,
    planProblems,
) where

import Data.Foldable (fold, toList)
import qualified Data.Graph as Graph
import Data.List (intercalate, nub, sort)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Set (Set)
import qualified Data.Set as Set

import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.Package (Package (..), PackageId, PackageName, UnitId, pkgName)
import Distribution.Pretty (prettyShow)
import Distribution.Types.Flag (FlagAssignment)
import Distribution.Types.LibraryName (LibraryName (..))

import Distribution.Client.Types.PackageLocation (PackageLocation)
import Distribution.Solver.Types.ComponentDeps (ComponentDeps)
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.Solver.Types.OptionalStanza (OptionalStanzaSet)
import Distribution.Solver.Types.SourcePackage (SourcePackage)

import Latti.Namespace (Namespace, Namespaces)

-- | The packages of a resolved plan: those built from source, by id, and
-- those installed with the compiler, by unit id.
data ResolvedPlan = ResolvedPlan
    { planBuilt :: Map PackageId ResolvedPackage
    , planInstalled :: Map UnitId InstalledPackage
    }

-- | A package built from source.
data ResolvedPackage = ResolvedPackage
    { resolvedSource :: SourcePackage PackageLocation
    , resolvedFlags :: FlagAssignment
    -- ^ Every flag it declares.
    , resolvedStanzas :: OptionalStanzaSet
    -- ^ Its test suites and benchmarks, if they are enabled.
    , resolvedLibraries :: ComponentDeps [Ref]
    -- ^ The packages whose libraries each component, and its Setup,
    -- depends on: sorted, without repeats, and never itself.
    , resolvedTools :: ComponentDeps [Ref]
    -- ^ The packages whose executables each component depends on, so
    -- sorted.
    , resolvedNamespaces :: Set Namespace
    -- ^ The namespaces it was reached in.
    }
    deriving (Eq)

instance Package ResolvedPackage where
    packageId = packageId . resolvedSource

-- | A package installed with the compiler.
data InstalledPackage = InstalledPackage
    { installedInfo :: IPI.InstalledPackageInfo
    , installedDepends :: [Ref]
    -- ^ The installed packages it depends on, sorted.
    }

-- | A package of the plan, as an edge names it: one installed with the
-- compiler by its unit id, and one built from source by its id. Edges
-- are listed in this order: the installed packages first, then by
-- package id. The order matters, because the configure arguments of a
-- package built through @Setup@ follow it, and a different order reads
-- as a changed configuration.
data Ref
    = WithCompiler PackageId UnitId
    | FromSource PackageId
    deriving (Eq, Ord, Show)

refPackageId :: Ref -> PackageId
refPackageId (WithCompiler pid _) = pid
refPackageId (FromSource pid) = pid

-- | The namespaces each package built from source was reached in.
planNamespaces :: ResolvedPlan -> Namespaces
planNamespaces = Map.map resolvedNamespaces . planBuilt

-- | Every package of the plan, as a node of its graph: what it depends
-- on, through libraries, executables and its Setup.
edgeGraph :: ResolvedPlan -> [(Ref, Ref, [Ref])]
edgeGraph plan =
    [ (FromSource pid, FromSource pid, nub (fold (resolvedLibraries p) ++ fold (resolvedTools p)))
    | (pid, p) <- Map.toList (planBuilt plan)
    ]
        ++ [ (WithCompiler (packageId (installedInfo p)) uid, WithCompiler (packageId (installedInfo p)) uid, installedDepends p)
           | (uid, p) <- Map.toList (planInstalled plan)
           ]

-- | The packages of the plan, each after every package it depends on.
-- Packages that depend on each other ('planProblems') come in no
-- particular order among themselves.
dependencyOrder :: ResolvedPlan -> [Ref]
dependencyOrder = Graph.flattenSCCs . Graph.stronglyConnComp . edgeGraph

-- | The packages whose libraries a package's own are linked with: those
-- its components depend on, not its Setup.
libraryEdges :: ResolvedPlan -> Ref -> [Ref]
libraryEdges plan (FromSource pid) = maybe [] (CD.nonSetupDeps . resolvedLibraries) (Map.lookup pid (planBuilt plan))
libraryEdges plan (WithCompiler _ uid) = maybe [] installedDepends (Map.lookup uid (planInstalled plan))

-- | The packages given, and every one they depend on through
-- 'libraryEdges'.
libraryClosure :: ResolvedPlan -> [Ref] -> Set Ref
libraryClosure plan = go Set.empty
  where
    go seen [] = seen
    go seen (r : rest)
        | Set.member r seen = go seen rest
        | otherwise = go (Set.insert r seen) (libraryEdges plan r ++ rest)

-- | Why the plan cannot be built, one line each: packages that depend on
-- each other, and a library needed at two versions where they would be
-- linked together.
--
-- The packages linked together are those of the library closure
-- ('libraryClosure') of the packages nothing depends on, and that of
-- each package's Setup dependencies, which are linked into its Setup
-- executable alone. In each, a library has one instance: one version
-- of a name, built from source or installed. Two instances may meet only
-- when one of them depends on the other, as a compatibility package does
-- on its successor.
planProblems :: ResolvedPlan -> [String]
planProblems plan =
    [ "these packages depend on each other: " ++ unwords (map (prettyShow . refPackageId) (sort refs))
    | Graph.CyclicSCC refs <- Graph.stronglyConnComp graph
    ]
        ++ nub (concatMap (clashes . libraryClosure plan) rootSets)
  where
    graph = edgeGraph plan

    rootSets =
        [r | (r, _, _) <- graph, Set.notMember r depended]
            : [setup | p <- Map.elems (planBuilt plan), let setup = CD.setupDeps (resolvedLibraries p), not (null setup)]
    depended = Set.fromList [d | (_, _, ds) <- graph, d <- ds]

    -- Each library the closure's packages need, with its instances and
    -- who needs each.
    clashes closure =
        [ prettyShow name
            ++ libraryText lib
            ++ " is needed at more than one version where they would be linked together: "
            ++ intercalate ", " [prettyShow user ++ " needs " ++ prettyShow (refPackageId r) | (r, users) <- Map.toList instances, user <- sort users]
        | ((name, lib), instances) <- Map.toList (uses closure)
        , clash (Map.keys instances)
        ]

    uses :: Set Ref -> Map (PackageName, LibraryName) (Map Ref [PackageId])
    uses closure =
        Map.fromListWith
            (Map.unionWith (++))
            [ (library dep, Map.singleton dep [refPackageId r])
            | r <- toList closure
            , dep <- libraryEdges plan r
            ]

    clash [a, b] = a `notElem` libraryEdges plan b && b `notElem` libraryEdges plan a
    clash instances = length instances > 2

    -- The library an edge leads to: a package built from source is one
    -- instance, whichever of its libraries are used; an installed library
    -- is one of its own.
    library (FromSource pid) = (pkgName pid, LMainLibName)
    library (WithCompiler pid uid) =
        (pkgName pid, maybe LMainLibName (IPI.sourceLibName . installedInfo) (Map.lookup uid (planInstalled plan)))

    libraryText LMainLibName = ""
    libraryText (LSubLibName n) = ":" ++ prettyShow n
