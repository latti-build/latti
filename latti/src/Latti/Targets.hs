{-# LANGUAGE NamedFieldPuns #-}

-- | Command-line targets for @latti build@ and @latti test@: their syntax,
-- and their resolution against the project packages of an elaborated plan.
--
-- The project packages are the local ones and the ones listed by name in
-- @packages:@ (@hackage:NAME@). Both are targets (@DESIGN.md@ §4); a
-- package by name is built into the store like any dependency, and only its
-- libraries and executables are available, since dependencies' test suites
-- and benchmarks are never built.
--
-- This replaces cabal-install's @TargetSelector@ and the target-resolution
-- half of @ProjectOrchestration@. The syntax is deliberately small:
--
-- > PKG              every component of the project package PKG
-- > PKG:lib          the main library of PKG
-- > PKG:NAME         the component of PKG called NAME, whatever its kind
-- > PKG:KIND:NAME    the component of kind KIND called NAME
--
-- with @KIND@ one of @lib@, @flib@, @exe@, @test@, @bench@. In @PKG:NAME@
-- the main library is called @PKG@, as in Cabal. @PKG:lib:PKG@ also names the
-- main library. The keyword wins in @PKG:lib@: a component that is literally
-- called @lib@ has to be written @PKG:KIND:lib@.
--
-- There are no directory, file or module targets, and only project packages
-- can be targets.
module Latti.Targets (
    Target (..),
    parseTarget,
    renderTarget,
    TargetSelection (..),
    selectBuildTargets,
    selectTestTargets,
) where

import Data.Either (partitionEithers)
import Data.List (intercalate, nub)
import Data.Map (Map)
import qualified Data.Map as Map
import Data.Maybe (fromMaybe)
import Data.Set (Set)
import qualified Data.Set as Set

import Distribution.Package (
    PackageName,
    UnitId,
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
import Distribution.Client.ProjectPlanning (
    AvailableTarget (..),
    AvailableTargetStatus (..),
    ComponentTarget (..),
    SubComponentTarget (..),
    availableTargets,
 )
import Distribution.Client.ProjectPlanning.Types (
    ElaboratedConfiguredPackage (..),
    ElaboratedInstallPlan,
 )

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

-- | The canonical spelling of a component: @PKG:lib@ for the main library,
-- @PKG:KIND:NAME@ for everything else.
renderComponent :: PackageName -> ComponentName -> String
renderComponent pn c = prettyShow pn ++ ":" ++ suffix
  where
    suffix = case c of
        CLibName LMainLibName -> "lib"
        CLibName (LSubLibName n) -> "lib:" ++ prettyShow n
        CFLibName n -> "flib:" ++ prettyShow n
        CExeName n -> "exe:" ++ prettyShow n
        CTestName n -> "test:" ++ prettyShow n
        CBenchName n -> "bench:" ++ prettyShow n

------------------------------------------------------------------------------
-- What the plan offers

type Avail = AvailableTarget (UnitId, ComponentName)

-- | One component of a local package, with every instance of it in the plan
-- (normally exactly one).
data Component = Component
    { componentPackage :: PackageName
    , componentName :: ComponentName
    , componentInstances :: [Avail]
    }

-- | The components of the project's packages, and the names of the
-- packages in the plan that are not project packages.
data PlanIndex = PlanIndex
    { localComponents :: Map PackageName [Component]
    -- ^ Every project package, including those without any component.
    , nonLocalPackages :: Set PackageName
    }

-- | Index the plan with 'availableTargets'. A package is local when its
-- elaborated configuration says so ('elabLocalToProject'); this is decided by
-- the planner, not here. The packages named in @packages:@ are passed in.
indexPlan :: Set PackageName -> ElaboratedInstallPlan -> PlanIndex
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
    elabs =
        [elab | InstallPlan.Configured elab <- InstallPlan.toList plan]
            ++ [elab | InstallPlan.Installed elab <- InstallPlan.toList plan]
    localNames = Set.fromList [packageName elab | elab <- elabs, elabLocalToProject elab]
    allNames = Set.fromList (map packageName (InstallPlan.toList plan))
    projectNames = localNames `Set.union` (named `Set.intersection` allNames)

    components =
        [ Component pn cn as
        | ((pn, cn), as) <-
            Map.toList $
                Map.fromListWith
                    (flip (++))
                    [ ((packageName (availableTargetPackageId a), availableTargetComponentName a), [a])
                    | as' <- Map.elems (availableTargets plan)
                    , a <- as'
                    , availableTargetLocalToProject a
                        || packageName (availableTargetPackageId a) `Set.member` named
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

-- | The roots to pass to 'pruneInstallPlanToTargets', and notes about
-- components that were skipped or ignored on the way.
data TargetSelection = TargetSelection
    { selectedTargets :: Map UnitId [ComponentTarget]
    , selectionNotes :: [String]
    }

-- | Selection for @build@. With no targets, every component of every project
-- package.
--
-- Every target must select at least one buildable component, and the
-- selection is never empty: either would mean there is nothing to build,
-- which is an error.
selectBuildTargets :: Set PackageName -> ElaboratedInstallPlan -> [Target] -> Either [String] TargetSelection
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
-- With no targets, every test suite of every project package. Explicitly named
-- components that are not test suites are dropped with a note. The selection
-- may be empty; the caller reports that.
selectTestTargets :: Set PackageName -> ElaboratedInstallPlan -> [Target] -> Either [String] TargetSelection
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
                    [ (uid, [ComponentTarget cname WholeComponent])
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
        case ([k | AvailableTarget{availableTargetStatus = TargetBuildable k _} <- componentInstances], origin) of
            (ks@(_ : _), _) -> Right (ks, Nothing)
            ([], Explicit) -> Left [render c ++ " cannot be built: " ++ reason c ++ "."]
            ([], Implied)
                | isMissingStanza c -> Right ([], Just ("Skipping " ++ render c ++ ": " ++ reason c ++ "."))
                | otherwise -> Right ([], Nothing)

    render c = renderComponent (componentPackage c) (componentName c)

    statuses c = [availableTargetStatus a | a <- componentInstances c]

    isMissingStanza c = case statuses c of
        TargetDisabledByUser : _ -> True
        TargetDisabledBySolver : _ -> True
        _ -> False

    reason c = case statuses c of
        [] -> "it is not in the plan"
        status : _ -> case status of
            TargetDisabledByUser ->
                "it is not in the plan because the "
                    ++ stanza c
                    ++ " of '"
                    ++ prettyShow (componentPackage c)
                    ++ "' are disabled in the project configuration"
            TargetDisabledBySolver ->
                "it is not in the plan because the solver could not satisfy the dependencies of the "
                    ++ stanza c
                    ++ " of '"
                    ++ prettyShow (componentPackage c)
                    ++ "'"
            TargetNotBuildable -> "it is marked 'buildable: False' in this configuration"
            TargetNotLocal -> "it does not belong to a local package"
            TargetBuildable{} -> "it is buildable" -- not reached: buildable instances are picked above

    stanza c = case componentName c of
        CBenchName _ -> "benchmarks"
        _ -> "test suites"
