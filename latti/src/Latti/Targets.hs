{-# LANGUAGE NamedFieldPuns #-}

-- | Command-line targets for @latti build@, @latti test@, @latti plan@ and
-- @latti run@: their syntax, and their resolution against the workspace
-- packages of the configured target graph ("Latti.Unit").
--
-- The workspace packages are those given by path and those listed by name
-- in @packages:@ (@hackage:NAME@). Both are targets (@DESIGN.md@ §4); a
-- package by name is built like any dependency, and only its libraries
-- and executables are available, since dependencies' test suites and
-- benchmarks are never built.
--
-- This replaces cabal-install's @TargetSelector@ and the target-resolution
-- half of @ProjectOrchestration@. The syntax is deliberately small:
--
-- > PKG              every component of the workspace package PKG
-- > PKG:lib          the main library of PKG
-- > PKG:NAME         the component of PKG called NAME, whatever its kind
-- > PKG:KIND:NAME    the component of kind KIND called NAME
--
-- with @KIND@ one of @lib@, @flib@, @exe@, @test@, @bench@. In @PKG:NAME@
-- the main library is called @PKG@, as in Cabal. @PKG:lib:PKG@ also names the
-- main library. The keyword wins in @PKG:lib@: a component that is literally
-- called @lib@ has to be written @PKG:KIND:lib@.
--
-- There are no directory, file or module targets, and only workspace
-- packages can be targets.
module Latti.Targets (
    Target (..),
    parseTarget,
    renderTarget,
    TargetSelection (..),
    selectBuildTargets,
    selectTestTargets,

    -- * @latti run@
    Runnable (..),
    renderRunnable,
    projectExecutables,
    resolveRunnable,
    runnableSelection,
    selectEnvironmentTargets,
) where

import Data.Either (partitionEithers)
import Data.List (intercalate, nub)
import Data.Map (Map)
import qualified Data.Map as Map
import Data.Maybe (fromMaybe)
import Data.Set (Set)
import qualified Data.Set as Set

import Distribution.Package (
    PackageId,
    PackageName,
    UnitId,
    installedUnitId,
    newSimpleUnitId,
    packageId,
    packageName,
 )
import Distribution.Parsec (eitherParsec)
import Distribution.Pretty (prettyShow)
import Distribution.Types.ComponentName (
    ComponentName (..),
    componentNameString,
 )
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.UnqualComponentName (
    UnqualComponentName,
    packageNameToUnqualComponentName,
 )

import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..))
import Distribution.Solver.Types.OptionalStanza (OptionalStanza (..), optStanzaLookup, optStanzaSetMember)

import Latti.Component (renderComponent)
import Latti.Unit (Scope (..), Unit, UnitOf (..), unitModel, UnitPlan)
import Latti.Unit.Model (packageComponents)

------------------------------------------------------------------------------
-- Syntax

-- | A target as written on the command line.
data Target
    = -- | @PKG@
      TargetPackage PackageName
    | -- | @PKG:NAME@: a component named by its unqualified name only.
      TargetNamed PackageName UnqualComponentName
    | -- | @PKG:lib@ or @PKG:KIND:NAME@: a fully qualified component.
      TargetComponent PackageName ComponentName
    deriving (Eq, Show)

-- | Parse @PKG@, @PKG:NAME@, @PKG:lib@ or @PKG:KIND:NAME@.
parseTarget :: String -> Either String Target
parseTarget str = case splitOnColon str of
    [p] -> TargetPackage <$> pkg p
    [p, "lib"] -> (\pn -> TargetComponent pn (CLibName LMainLibName)) <$> pkg p
    [p, n] -> TargetNamed <$> pkg p <*> comp n
    [p, k, n] -> do
        pn <- pkg p
        cn <- comp n
        c <- kind pn cn k
        pure (TargetComponent pn c)
    _ -> Left (bad "expected PKG, PKG:NAME, PKG:lib or PKG:KIND:NAME")
  where
    bad why = "invalid target '" ++ str ++ "': " ++ why

    pkg p = either (const (Left (bad ("'" ++ p ++ "' is not a valid package name")))) Right (eitherParsec p)
    comp n = either (const (Left (bad ("'" ++ n ++ "' is not a valid component name")))) Right (eitherParsec n)

    kind pn cn k = case k of
        "lib"
            | cn == packageNameToUnqualComponentName pn -> Right (CLibName LMainLibName)
            | otherwise -> Right (CLibName (LSubLibName cn))
        "flib" -> Right (CFLibName cn)
        "exe" -> Right (CExeName cn)
        "test" -> Right (CTestName cn)
        "bench" -> Right (CBenchName cn)
        _ -> Left (bad ("unknown component kind '" ++ k ++ "'; expected lib, flib, exe, test or bench"))

splitOnColon :: String -> [String]
splitOnColon s = case break (== ':') s of
    (a, []) -> [a]
    (a, _ : rest) -> a : splitOnColon rest

-- | Render a target in the syntax 'parseTarget' accepts.
renderTarget :: Target -> String
renderTarget (TargetPackage pn) = prettyShow pn
renderTarget (TargetNamed pn n) = prettyShow pn ++ ":" ++ prettyShow n
renderTarget (TargetComponent pn c) = renderComponent pn c

------------------------------------------------------------------------------
-- What the plan offers

-- | A component of a package of the plan that a target could name, in
-- one unit, whether or not that unit can build it.
data Avail = Avail
    { availPackageId :: PackageId
    , availComponentName :: ComponentName
    , availStatus :: Status
    , availWorkspace :: Bool
    -- ^ Its package is a workspace package given by path.
    }

-- | Whether a unit can build a component, and if not, why not.
data Status
    = -- | A test suite or a benchmark the configuration disables.
      DisabledByUser
    | -- | A test suite or a benchmark whose dependencies the resolution
      -- did not find.
      DisabledBySolver
    | -- | @buildable: False@ in this configuration.
      NotBuildable
    | -- | A test suite or a benchmark, or a component other than a
      -- library or an executable of a package built whole, of a package
      -- that is not a workspace package.
      NotLocal
    | -- | The unit builds it.
      Buildable (UnitId, ComponentName)

-- | Every component of every package of the plan, by package and name,
-- with each unit that is it or holds it.
--
-- A unit that is one component knows its package's other components by
-- name only: they stand in, once each, for the components the plan has
-- no unit of, which it cannot build. A unit that is an instantiation of
-- an indefinite one offers nothing: a target names the indefinite unit.
availableTargets :: UnitPlan -> Map (PackageId, ComponentName) [Avail]
availableTargets plan =
    Map.union
        (Map.fromListWith (++) [((availPackageId a, availComponentName a), [a]) | (False, a) <- offered])
        (Map.fromList [((availPackageId a, availComponentName a), [a]) | (True, a) <- offered])
  where
    offered = concatMap offers (InstallPlan.toList plan)

    offers node = case node of
        InstallPlan.PreExisting ipi ->
            [(False, Avail (packageId ipi) (CLibName LMainLibName) (Buildable (installedUnitId ipi, CLibName LMainLibName)) False)]
        InstallPlan.Configured unit -> ofUnit unit
        InstallPlan.Installed unit -> ofUnit unit

    -- Each with whether it only stands in for another unit's.
    ofUnit unit =
        [ (standIn, Avail (packageId unit) cname status (unitWorkspace unit))
        | unitCanonical unit
        , (cname, buildable) <- packageComponents (unitModel unit)
        , let standIn = case unitScope unit of
                OneComponent own -> own /= cname
                WholePackage _ -> False
              status = statusOf unit cname buildable
        , case status of
            Buildable _ -> not standIn
            _ -> True
        ]

    statusOf unit cname buildable = case stanzaOf cname of
        Nothing
            | not buildable -> NotBuildable
            | otherwise -> Buildable (unitId unit, cname)
        Just stanza
            | not (inUnit unit cname) -> NotLocal
            | otherwise -> case (optStanzaLookup stanza (unitStanzasRequested unit), optStanzaSetMember stanza (unitStanzasAvailable unit)) of
                (Just False, _) -> DisabledByUser
                (Nothing, False) -> DisabledBySolver
                _ | not buildable -> NotBuildable
                (Just True, True) -> Buildable (unitId unit, cname)
                (Nothing, True) -> Buildable (unitId unit, cname)
                (Just True, False) -> error ("availableTargets: requested and not available: " ++ prettyShow cname)

    -- A workspace package offers every component; another, the one its
    -- unit is, or the library and executables of a package built whole.
    inUnit unit cname =
        unitWorkspace unit || case unitScope unit of
            OneComponent own -> own == cname
            WholePackage _ -> case cname of
                CLibName LMainLibName -> True
                CExeName _ -> True
                _ -> False

    stanzaOf CTestName{} = Just TestStanzas
    stanzaOf CBenchName{} = Just BenchStanzas
    stanzaOf _ = Nothing

-- | One component of a workspace package, with every instance of it in the
-- plan (normally exactly one).
data Component = Component
    { componentPackage :: PackageName
    , componentName :: ComponentName
    , componentInstances :: [Avail]
    }

-- | The components of the workspace packages, and the names of the
-- packages in the plan that are not workspace packages.
data PlanIndex = PlanIndex
    { localComponents :: Map PackageName [Component]
    -- ^ Every workspace package, including those without any component.
    , nonLocalPackages :: Set PackageName
    }

-- | Index the plan with 'availableTargets'. Which packages were given by
-- path the planner decides ('unitWorkspace'), not this module; the
-- packages named in @packages:@ are passed in.
indexPlan :: Set PackageName -> UnitPlan -> PlanIndex
indexPlan named plan =
    PlanIndex
        { localComponents =
            Map.unionWith
                (++)
                (Map.fromListWith (flip (++)) [(componentPackage c, [c]) | c <- components])
                (Map.fromSet (const []) projectNames)
        , nonLocalPackages = allNames `Set.difference` projectNames
        }
  where
    units =
        [unit | InstallPlan.Configured unit <- InstallPlan.toList plan]
            ++ [unit | InstallPlan.Installed unit <- InstallPlan.toList plan]
    localNames = Set.fromList [packageName unit | unit <- units, unitWorkspace unit]
    allNames = Set.fromList (map packageName (InstallPlan.toList plan))
    projectNames = localNames `Set.union` (named `Set.intersection` allNames)

    components =
        [ Component pn cn as
        | ((pn, cn), as) <-
            Map.toList $
                Map.fromListWith
                    (flip (++))
                    [ ((packageName (availPackageId a), availComponentName a), [a])
                    | as' <- Map.elems (availableTargets plan)
                    , a <- as'
                    , availWorkspace a
                        || packageName (availPackageId a) `Set.member` named
                    ]
        ]

------------------------------------------------------------------------------
-- Resolution: target to components

-- | How a component came to be selected. A component named explicitly must
-- be buildable; one that is merely part of a whole package is skipped when
-- it is not.
data Origin = Explicit | Implied

lookupPackage :: PlanIndex -> PackageName -> Either String [Component]
lookupPackage idx pn
    | Just cs <- Map.lookup pn (localComponents idx) = Right cs
    | pn `Set.member` nonLocalPackages idx =
        Left $
            "package '"
                ++ prettyShow pn
                ++ "' is a dependency, not a package of the project; "
                ++ "only project packages can be targets. "
                ++ localPackageList idx
    | otherwise =
        Left ("unknown package '" ++ prettyShow pn ++ "'. " ++ localPackageList idx)

localPackageList :: PlanIndex -> String
localPackageList idx =
    "Project packages: " ++ intercalate ", " (map prettyShow (Map.keys (localComponents idx))) ++ "."

availableComponents :: PackageName -> [Component] -> String
availableComponents pn [] = "Package '" ++ prettyShow pn ++ "' has no components."
availableComponents pn cs =
    "Components of '"
        ++ prettyShow pn
        ++ "': "
        ++ intercalate ", " [renderComponent pn (componentName c) | c <- cs]
        ++ "."

-- | The components a target refers to.
resolveTarget :: PlanIndex -> Target -> Either String [(Origin, Component)]
resolveTarget idx target = case target of
    TargetPackage pn -> map ((,) Implied) <$> lookupPackage idx pn
    TargetNamed pn n -> do
        cs <- lookupPackage idx pn
        case [c | c <- cs, unqualName pn (componentName c) == n] of
            [c] -> Right [(Explicit, c)]
            [] -> Left (noSuch ++ " " ++ availableComponents pn cs)
            matches ->
                Left $
                    "target '"
                        ++ renderTarget target
                        ++ "' is ambiguous; it could be any of "
                        ++ intercalate ", " [renderComponent pn (componentName c) | c <- matches]
                        ++ ". Use PKG:KIND:NAME."
    TargetComponent pn cn -> do
        cs <- lookupPackage idx pn
        case [c | c <- cs, componentName c == cn] of
            [] -> Left (noSuch ++ " " ++ availableComponents pn cs)
            matches -> Right [(Explicit, c) | c <- matches]
  where
    noSuch = "target '" ++ renderTarget target ++ "': no such component."

    -- The main library answers to the package name, as in Cabal.
    unqualName pn = fromMaybe (packageNameToUnqualComponentName pn) . componentNameString

------------------------------------------------------------------------------
-- Selection: components to plan roots

-- | The roots to pass to 'Latti.Prune.pruneToTargets', and notes about
-- components that were skipped or ignored on the way.
data TargetSelection = TargetSelection
    { selectedTargets :: Map UnitId [ComponentName]
    , selectionNotes :: [String]
    }

-- | Selection for @build@. With no targets, every component of every project
-- package.
--
-- Every target must select at least one buildable component, and the
-- selection is never empty: either would mean there is nothing to build,
-- which is an error.
selectBuildTargets :: Set PackageName -> UnitPlan -> [Target] -> Either [String] TargetSelection
selectBuildTargets named plan targets = do
    groups <- resolveAll idx targets
    picked <- traverseCollect (\(t, rs) -> (,) t <$> pickAll (const True) rs) groups
    case [emptyTarget t | (t, ([], _)) <- picked] of
        [] -> Right (mkSelection (map snd picked))
        errs -> Left errs
  where
    idx = indexPlan named plan
    emptyTarget Nothing = "the project has no buildable components. " ++ localPackageList idx
    emptyTarget (Just t) = "target '" ++ renderTarget t ++ "' selects no buildable component."

-- | Selection for @test@: the test suites among what the targets refer to.
-- With no targets, every test suite of every workspace package. Explicitly
-- named components that are not test suites are dropped with a note. The
-- selection may be empty; the caller reports that.
selectTestTargets :: Set PackageName -> UnitPlan -> [Target] -> Either [String] TargetSelection
selectTestTargets named plan targets = do
    groups <- resolveAll (indexPlan named plan) targets
    let resolved = concatMap snd groups
        ignored =
            [ "Ignoring " ++ renderComponent (componentPackage c) (componentName c) ++ ": it is not a test suite."
            | (Explicit, c) <- resolved
            , not (isTest c)
            ]
    picked <- pickAll isTest resolved
    let sel = mkSelection [picked]
    pure sel{selectionNotes = ignored ++ selectionNotes sel}
  where
    isTest c = case componentName c of
        CTestName _ -> True
        _ -> False

-- | Resolve every target, or every project component when there are none
-- (the 'Nothing' group). All resolution errors are reported together.
resolveAll :: PlanIndex -> [Target] -> Either [String] [(Maybe Target, [(Origin, Component)])]
resolveAll idx [] = Right [(Nothing, [(Implied, c) | cs <- Map.elems (localComponents idx), c <- cs])]
resolveAll idx targets = traverseCollect (\t -> (,) (Just t) <$> either (Left . pure) Right (resolveTarget idx t)) targets

-- | Like 'traverse' for 'Either', but collects every error.
traverseCollect :: (a -> Either [e] b) -> [a] -> Either [e] [b]
traverseCollect f xs = case partitionEithers (map f xs) of
    ([], ys) -> Right ys
    (errs, _) -> Left (concat errs)

mkSelection :: [([(UnitId, ComponentName)], [String])] -> TargetSelection
mkSelection picked =
    TargetSelection
        { selectedTargets =
            Map.map nub $
                Map.fromListWith
                    (flip (++))
                    [ (uid, [cname])
                    | (ks, _) <- picked
                    , (uid, cname) <- ks
                    ]
        , selectionNotes = nub (concatMap snd picked)
        }

-- | Keep the components that satisfy the predicate and are buildable;
-- return their plan keys and notes about what was skipped.
--
-- An explicitly named component that cannot be built is an error. An implied
-- one is skipped: silently if it is @buildable: False@ (the package author
-- asked for that), with a note if it is a test suite or benchmark missing from
-- the plan.
pickAll ::
    (Component -> Bool) ->
    [(Origin, Component)] ->
    Either [String] ([(UnitId, ComponentName)], [String])
pickAll wanted resolved =
    (\ps -> (concatMap fst ps, [n | (_, Just n) <- ps]))
        <$> traverseCollect pick (filter (wanted . snd) resolved)
  where
    pick (origin, c@Component{componentInstances}) =
        case ([k | Avail{availStatus = Buildable k} <- componentInstances], origin) of
            (ks@(_ : _), _) -> Right (ks, Nothing)
            ([], Explicit) -> Left [render c ++ " cannot be built: " ++ reason c ++ "."]
            ([], Implied)
                | isMissingStanza c -> Right ([], Just ("Skipping " ++ render c ++ ": " ++ reason c ++ "."))
                | otherwise -> Right ([], Nothing)

    render c = renderComponent (componentPackage c) (componentName c)

    statuses c = [availStatus a | a <- componentInstances c]

    isMissingStanza c = case statuses c of
        DisabledByUser : _ -> True
        DisabledBySolver : _ -> True
        _ -> False

    reason c = case statuses c of
        [] -> "it is not in the plan"
        status : _ -> case status of
            DisabledByUser ->
                "it is not in the plan because the "
                    ++ stanza c
                    ++ " of '"
                    ++ prettyShow (componentPackage c)
                    ++ "' are disabled in the project configuration"
            DisabledBySolver ->
                "it is not in the plan because the solver could not satisfy the dependencies of the "
                    ++ stanza c
                    ++ " of '"
                    ++ prettyShow (componentPackage c)
                    ++ "'"
            NotBuildable -> "it is marked 'buildable: False' in this configuration"
            NotLocal -> "it does not belong to a local package"
            Buildable{} -> "it is buildable" -- not reached: buildable instances are picked above

    stanza c = case componentName c of
        CBenchName _ -> "benchmarks"
        _ -> "test suites"

------------------------------------------------------------------------------
-- What @latti run@ runs

-- | An executable or test suite of a workspace package, with its unit in the
-- plan: something @latti run@ can run.
data Runnable = Runnable
    { runnablePackage :: PackageName
    , runnableComponent :: ComponentName
    , runnableUnit :: UnitId
    }

-- | The canonical spelling of a runnable component, @PKG:KIND:NAME@.
renderRunnable :: Runnable -> String
renderRunnable r = renderComponent (runnablePackage r) (runnableComponent r)

-- | The buildable executables of the workspace packages, the components a bare
-- name on @latti run@'s command line can mean.
projectExecutables :: Set PackageName -> UnitPlan -> [Runnable]
projectExecutables named plan =
    [ r
    | cs <- Map.elems (localComponents (indexPlan named plan))
    , c <- cs
    , isExe (componentName c)
    , r <- buildableRunnables c
    ]
  where
    isExe CExeName{} = True
    isExe _ = False

buildableRunnables :: Component -> [Runnable]
buildableRunnables c =
    [ Runnable (componentPackage c) cname uid
    | Avail{availStatus = Buildable (uid, cname)} <- componentInstances c
    ]

-- | Read the first word of @latti run@'s command as a target (DESIGN.md
-- §13). A bare word names a project executable, and is not a target when
-- no executable has that name: 'Nothing', so the caller looks for a
-- command. A word with a colon is a target, and must name exactly one
-- executable or test suite that can be built.
resolveRunnable :: Set PackageName -> UnitPlan -> String -> Either String (Maybe Runnable)
resolveRunnable named plan word
    | ':' `notElem` word =
        case [r | r <- projectExecutables named plan, fmap prettyShow (componentNameString (runnableComponent r)) == Just word] of
            [] -> Right Nothing
            [r] -> Right (Just r)
            rs ->
                Left $
                    "'"
                        ++ word
                        ++ "' is ambiguous; it could be any of "
                        ++ intercalate ", " (map renderRunnable rs)
                        ++ ". Use PKG:exe:NAME."
    | otherwise = do
        target <- parseTarget word
        resolved <- resolveTarget idx target
        case [c | (_, c) <- resolved, isRunnable (componentName c)] of
            [c] -> case buildableRunnables c of
                r : _ -> Right (Just r)
                [] -> Left ("target '" ++ word ++ "' cannot be built in this configuration.")
            [] -> Left ("target '" ++ word ++ "' is not an executable or a test suite, so it cannot be run.")
            cs ->
                Left $
                    "target '"
                        ++ word
                        ++ "' is ambiguous; it could be any of "
                        ++ intercalate ", " [renderComponent (componentPackage c) (componentName c) | c <- cs]
                        ++ ". Use PKG:KIND:NAME."
  where
    idx = indexPlan named plan
    isRunnable CExeName{} = True
    isRunnable CTestName{} = True
    isRunnable _ = False

-- | The selection that builds one runnable component and its closure.
runnableSelection :: Runnable -> TargetSelection
runnableSelection r = mkSelection [([(runnableUnit r, runnableComponent r)], [])]

-- | Selection for @latti run@ with a command that is not a project
-- executable (DESIGN.md §13): the libraries and executables of every
-- workspace package, and the libraries the test suites and benchmarks
-- depend on, since the environment exposes them, but not the test suites
-- and benchmarks themselves. Unlike 'selectBuildTargets' it may be empty.
selectEnvironmentTargets :: Set PackageName -> UnitPlan -> Either [String] TargetSelection
selectEnvironmentTargets named plan = do
    groups <- resolveAll (indexPlan named plan) []
    let resolved = concatMap snd groups
    picked <- pickAll (inEnvironment . componentName) resolved
    (testOnly, _) <- pickAll (not . inEnvironment . componentName) resolved
    let dependencies =
            [ (uid, cname)
            | (testUid, _) <- testOnly
            , Just (InstallPlan.Configured unit) <- [InstallPlan.lookup plan testUid]
            , dep <- unitLibraries unit
            , let uid = newSimpleUnitId (confInstId dep)
            , Just node <- [InstallPlan.lookup plan uid]
            , cname <- InstallPlan.foldPlanPackage (const []) libraryComponent node
            ]
    pure (mkSelection [picked, (dependencies, [])])
  where
    inEnvironment CLibName{} = True
    inEnvironment CExeName{} = True
    inEnvironment _ = False

    libraryComponent unit = case unitScope unit of
        OneComponent cname -> [cname]
        WholePackage _ -> [CLibName LMainLibName]
