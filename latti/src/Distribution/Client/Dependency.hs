{-# LANGUAGE DeriveGeneric #-}

-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Client.Dependency
-- Copyright   :  (c) David Himmelstrup 2005,
--                    Bjorn Bringert 2007
--                    Duncan Coutts 2008
-- License     :  BSD-like
--
-- Stability   :  provisional
-- Portability :  portable
--
-- Top level interface to dependency resolution.
module Distribution.Client.Dependency (
    -- * The solver's inputs
    DepResolverParams (..),
    basicInstallPolicy,
    PackageSpecifier (..),
    PackageProperty (..),
    PackageConstraint (..),
    scopeToplevel,
    addConstraints,
    removeLowerBounds,
    removeUpperBounds,
    relaxesPackage,

    -- * Checking a plan
    validateSolverResult,
    Progress (..),
    foldProgress,
) where

import Distribution.Pretty (prettyShow)

import Distribution.Client.SolverInstallPlan (SolverInstallPlan)
import qualified Distribution.Client.SolverInstallPlan as SolverInstallPlan
import Distribution.Client.Types.AllowNewer (
    AllowNewer (..),
    AllowOlder (..),
    RelaxDepMod (..),
    RelaxDepScope (..),
    RelaxDepSubject (..),
    RelaxDeps (..),
    RelaxedDep (..),
    isRelaxDeps,
 )
import Distribution.Client.Types.PackageLocation (
    PackageLocation,
 )
import Distribution.Client.Types.PackageSpecifier (
    PackageSpecifier (..),
    pkgSpecifierConstraints,
 )
import Distribution.Client.Types.SourcePackageDb (
    SourcePackageDb (SourcePackageDb),
 )
import Distribution.Client.Utils (
    MergeResult (..),
    duplicatesBy,
    mergeBy,
 )
import qualified Distribution.Utils.Graph as Graph
import qualified Latti.Package as Model
import Latti.Package.Solver (cabalPackageName)
import qualified Latti.Relax as Relax

import Distribution.Compiler (
    CompilerInfo (..),
 )
import Distribution.Package (
    Package (..),
    PackageId,
    PackageIdentifier (PackageIdentifier),
    PackageName,
    packageName,
 )
import qualified Distribution.PackageDescription as PD
import Distribution.PackageDescription.Configuration (
    finalizePD,
 )
import qualified Distribution.PackageDescription.Configuration as PD
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import qualified Distribution.Simple.PackageIndex as InstalledPackageIndex
import Distribution.System (
    Platform,
 )
import Distribution.Types.Dependency
import Distribution.Types.DependencySatisfaction (
    DependencySatisfaction (..),
 )
import Distribution.Version

import Distribution.Solver.Types.ComponentDeps (ComponentDeps)
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.Solver.Types.LabeledPackageConstraint
import Distribution.Solver.Types.OptionalStanza
import Distribution.Solver.Types.PackageConstraint
import qualified Distribution.Solver.Types.PackageIndex as PackageIndex
import Distribution.Solver.Types.Progress
import Distribution.Solver.Types.ResolverPackage
import Distribution.Solver.Types.SolverId
import Distribution.Solver.Types.SolverPackage (
    SolverPackage (SolverPackage),
 )
import Distribution.Solver.Types.SourcePackage

import Control.Exception (
    assert,
 )
import Data.Foldable (Foldable (..), fold)
import Data.Function (on)
import Data.List (
    intercalate,
    nubBy,
    sort,
    sortBy,
 )
import qualified Data.Map as Map
import Data.Maybe (mapMaybe)
import Data.Ord (comparing)

-- ------------------------------------------------------------

-- * The solver's inputs

-- ------------------------------------------------------------

-- | What the planner gives the solver ("Latti.Solve"): the constraints, and
-- the installed and source packages it chooses from. cabal-install's modular
-- solver also takes targets, preferences and its search settings here; latti
-- resolves with PubGrub, whose roots are the workspace packages and which
-- reads none of those, so they are not here.
data DepResolverParams = DepResolverParams
    { depResolverConstraints :: [LabeledPackageConstraint]
    , depResolverInstalledPkgIndex :: InstalledPackageIndex
    , depResolverSourcePkgIndex :: PackageIndex.PackageIndex (SourcePackage PackageLocation)
    }

basicDepResolverParams ::
    InstalledPackageIndex ->
    PackageIndex.PackageIndex (SourcePackage PackageLocation) ->
    DepResolverParams
basicDepResolverParams installedPkgIndex sourcePkgIndex =
    DepResolverParams
        { depResolverConstraints = []
        , depResolverInstalledPkgIndex = installedPkgIndex
        , depResolverSourcePkgIndex = sourcePkgIndex
        }

addConstraints ::
    [LabeledPackageConstraint] ->
    DepResolverParams ->
    DepResolverParams
addConstraints extraConstraints params =
    params
        { depResolverConstraints =
            extraConstraints
                ++ depResolverConstraints params
        }

addSourcePackages ::
    [SourcePackage PackageLocation] ->
    DepResolverParams ->
    DepResolverParams
addSourcePackages pkgs params =
    params
        { depResolverSourcePkgIndex =
            foldl
                (flip PackageIndex.insert)
                (depResolverSourcePkgIndex params)
                pkgs
        }

hideInstalledPackagesSpecificBySourcePackageId ::
    [PackageId] ->
    DepResolverParams ->
    DepResolverParams
hideInstalledPackagesSpecificBySourcePackageId pkgids params =
    -- TODO: this should work using exclude constraints instead
    params
        { depResolverInstalledPkgIndex =
            foldl'
                (flip InstalledPackageIndex.deleteSourcePackageId)
                (depResolverInstalledPkgIndex params)
                pkgids
        }

-- | Remove upper bounds in dependencies using the policy specified by the
-- 'AllowNewer' argument (all/some/none).
--
-- Note: It's important to apply 'removeUpperBounds' after
-- 'addSourcePackages'. Otherwise, the packages inserted by
-- 'addSourcePackages' won't have upper bounds in dependencies relaxed.
removeUpperBounds :: AllowNewer -> DepResolverParams -> DepResolverParams
removeUpperBounds (AllowNewer relDeps) = removeBounds RelaxUpper relDeps

-- | Dual of 'removeUpperBounds'
removeLowerBounds :: AllowOlder -> DepResolverParams -> DepResolverParams
removeLowerBounds (AllowOlder relDeps) = removeBounds RelaxLower relDeps

data RelaxKind = RelaxLower | RelaxUpper

-- | Common internal implementation of 'removeLowerBounds'/'removeUpperBounds'
removeBounds :: RelaxKind -> RelaxDeps -> DepResolverParams -> DepResolverParams
removeBounds _ rd params | not (isRelaxDeps rd) = params -- no-op optimisation
removeBounds relKind relDeps params =
    params
        { depResolverSourcePkgIndex = sourcePkgIndex'
        }
  where
    sourcePkgIndex' :: PackageIndex.PackageIndex (SourcePackage PackageLocation)
    sourcePkgIndex' = relaxDeps <$> depResolverSourcePkgIndex params

    -- The model and the description are relaxed alike, so that they stay
    -- in step: the solver reads one and readers the other.
    relaxDeps :: SourcePackage PackageLocation -> SourcePackage PackageLocation
    relaxDeps srcPkg =
        srcPkg
            { srcpkgModel = relaxModelDeps relKind relDeps (srcpkgPackageId srcPkg) (srcpkgModel srcPkg)
            , srcpkgDescription = relaxPackageDeps relKind relDeps (srcpkgPackageId srcPkg) (srcpkgDescription srcPkg)
            }

-- | Relax the dependencies of this package if needed.
--
-- Helper function used by 'removeBounds'
relaxPackageDeps ::
    RelaxKind ->
    RelaxDeps ->
    PackageId ->
    PD.GenericPackageDescription ->
    PD.GenericPackageDescription
relaxPackageDeps _ rd _ gpd | not (isRelaxDeps rd) = gpd -- subsumed by no-op case in 'removeBounds'
relaxPackageDeps relKind rd pid gpd = PD.transformAllBuildDepends relax gpd
  where
    relaxFor = relaxation rd pid
    relax :: Dependency -> Dependency
    relax d@(Dependency depName verRange cs) = case relaxFor depName of
        Just relMod -> Dependency depName (removeBound relKind relMod verRange) cs
        Nothing -> d

-- | 'relaxPackageDeps' over the package model ("Latti.Relax").
relaxModelDeps :: RelaxKind -> RelaxDeps -> PackageId -> Model.Package -> Model.Package
relaxModelDeps _ rd _ pkg | not (isRelaxDeps rd) = pkg
relaxModelDeps relKind rd pid pkg = Relax.relaxDependencies bound (fmap form . relaxFor . cabalPackageName) pkg
  where
    relaxFor = relaxation rd pid
    bound = case relKind of
        RelaxUpper -> Relax.Upper
        RelaxLower -> Relax.Lower
    form RelaxDepModNone = Relax.Every
    form RelaxDepModCaret = Relax.Caret

-- | How a release relaxes its dependency on a package, if it does: under
-- @all@ every bound; otherwise by the entries in scope for the release,
-- an entry for every package before one for this one, and of two for
-- the same package the later.
relaxation :: RelaxDeps -> PackageId -> PackageName -> Maybe RelaxDepMod
relaxation RelaxDepsAll _ = const (Just RelaxDepModNone)
relaxation (RelaxDepsSome depsToRelax0) thisPkgId = relaxSome
  where
    thisPkgName = packageName thisPkgId
    depsToRelax = Map.fromList $ mapMaybe f depsToRelax0

    f :: RelaxedDep -> Maybe (RelaxDepSubject, RelaxDepMod)
    f (RelaxedDep scope rdm p) = case scope of
        RelaxDepScopeAll -> Just (p, rdm)
        RelaxDepScopePackage p0
            | p0 == thisPkgName -> Just (p, rdm)
            | otherwise -> Nothing
        RelaxDepScopePackageId p0
            | p0 == thisPkgId -> Just (p, rdm)
            | otherwise -> Nothing

    relaxSome :: PackageName -> Maybe RelaxDepMod
    relaxSome depName
        | Just relMod <- Map.lookup RelaxDepSubjectAll depsToRelax =
            -- a '*'-subject acts absorbing, for consistency with
            -- the 'Semigroup RelaxDeps' instance
            Just relMod
        | otherwise = Map.lookup (RelaxDepSubjectPkg depName) depsToRelax

-- | Whether 'relaxPackageDeps' may rewrite the description of this release:
-- under @all@, under an entry not scoped to a package, or under one scoped to
-- this package or this release. Whether the release depends on the entry's
-- subject is not looked at, since that needs its description, so an answer of
-- 'True' may be a rewrite that changes nothing. The derived index
-- ("Latti.DerivedIndex") holds the descriptions as their authors wrote them,
-- and answers only where this is 'False'.
relaxesPackage :: RelaxDeps -> PackageId -> Bool
relaxesPackage rd _ | not (isRelaxDeps rd) = False
relaxesPackage RelaxDepsAll _ = True
relaxesPackage (RelaxDepsSome deps) pid = any inScope deps
  where
    inScope (RelaxedDep scope _ _) = case scope of
        RelaxDepScopeAll -> True
        RelaxDepScopePackage p0 -> p0 == packageName pid
        RelaxDepScopePackageId p0 -> p0 == pid

-- | Internal helper for 'relaxPackageDeps'
removeBound :: RelaxKind -> RelaxDepMod -> VersionRange -> VersionRange
removeBound RelaxLower RelaxDepModNone = removeLowerBound
removeBound RelaxUpper RelaxDepModNone = removeUpperBound
removeBound RelaxLower RelaxDepModCaret = transformCaretLower
removeBound RelaxUpper RelaxDepModCaret = transformCaretUpper

-- | A basic solver policy on which all others are built: the constraints
-- the package specifiers carry, and the specific source packages among
-- them in place of any installed instance of the same package id.
basicInstallPolicy ::
    InstalledPackageIndex ->
    SourcePackageDb ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    DepResolverParams
basicInstallPolicy
    installedPkgIndex
    (SourcePackageDb sourcePkgIndex _ _)
    pkgSpecifiers =
        addConstraints
            (concatMap pkgSpecifierConstraints pkgSpecifiers)
            . hideInstalledPackagesSpecificBySourcePackageId
                [packageId pkg | SpecificSourcePackage pkg <- pkgSpecifiers]
            . addSourcePackages
                [pkg | SpecificSourcePackage pkg <- pkgSpecifiers]
            $ basicDepResolverParams
                installedPkgIndex
                sourcePkgIndex

-- ------------------------------------------------------------

-- * Checking the result of the solver

-- ------------------------------------------------------------

-- | Make an install plan from the output of the dep resolver.
-- It checks that the plan is valid, or it's an error in the dep resolver.
validateSolverResult ::
    Platform ->
    CompilerInfo ->
    [ResolverPackage PackageLocation] ->
    Progress String String SolverInstallPlan
validateSolverResult platform comp pkgs =
    case planPackagesProblems platform comp pkgs of
        [] -> case SolverInstallPlan.new graph of
            Right plan -> return plan
            Left problems -> fail (formatPlanProblems problems)
        problems -> fail (formatPkgProblems problems)
  where
    graph :: Graph.Graph (ResolverPackage PackageLocation)
    graph = Graph.fromDistinctList pkgs

    formatPkgProblems :: [PlanPackageProblem] -> String
    formatPkgProblems = formatProblemMessage . map showPlanPackageProblem
    formatPlanProblems :: [SolverInstallPlan.SolverPlanProblem] -> String
    formatPlanProblems = formatProblemMessage . map SolverInstallPlan.showPlanProblem

    formatProblemMessage problems =
        unlines $
            "internal error: could not construct a valid install plan."
                : "The proposed (invalid) plan contained the following problems:"
                : problems
                ++ "Proposed plan:"
                : [SolverInstallPlan.showPlanIndex pkgs]

data PlanPackageProblem
    = InvalidConfiguredPackage
        (SolverPackage PackageLocation)
        [PackageProblem]
    | DuplicatePackageSolverId SolverId [ResolverPackage PackageLocation]

showPlanPackageProblem :: PlanPackageProblem -> String
showPlanPackageProblem (InvalidConfiguredPackage pkg packageProblems) =
    "Package "
        ++ prettyShow (packageId pkg)
        ++ " has an invalid configuration, in particular:\n"
        ++ unlines
            [ "  " ++ showPackageProblem problem
            | problem <- packageProblems
            ]
showPlanPackageProblem (DuplicatePackageSolverId pid dups) =
    "Package "
        ++ prettyShow (packageId pid)
        ++ " has "
        ++ show (length dups)
        ++ " duplicate instances."

planPackagesProblems ::
    Platform ->
    CompilerInfo ->
    [ResolverPackage PackageLocation] ->
    [PlanPackageProblem]
planPackagesProblems platform cinfo pkgs =
    [ InvalidConfiguredPackage pkg packageProblems
    | Configured pkg <- pkgs
    , let packageProblems = configuredPackageProblems platform cinfo pkg
    , not (null packageProblems)
    ]
        ++ [ DuplicatePackageSolverId (Graph.nodeKey aDup) dups
           | dups <- fmap toList $ duplicatesBy (comparing Graph.nodeKey) pkgs
           , aDup <- case dups of
                [] -> []
                (ad : _) -> [ad]
           ]

data PackageProblem
    = DuplicateFlag PD.FlagName
    | MissingFlag PD.FlagName
    | ExtraFlag PD.FlagName
    | DuplicateDeps [PackageId]
    | MissingDep Dependency
    | ExtraDep PackageId
    | InvalidDep Dependency PackageId

showPackageProblem :: PackageProblem -> String
showPackageProblem (DuplicateFlag flag) =
    "duplicate flag in the flag assignment: " ++ PD.unFlagName flag
showPackageProblem (MissingFlag flag) =
    "missing an assignment for the flag: " ++ PD.unFlagName flag
showPackageProblem (ExtraFlag flag) =
    "extra flag given that is not used by the package: " ++ PD.unFlagName flag
showPackageProblem (DuplicateDeps pkgids) =
    "duplicate packages specified as selected dependencies: "
        ++ intercalate ", " (map prettyShow pkgids)
showPackageProblem (MissingDep dep) =
    "the package has a dependency "
        ++ prettyShow dep
        ++ " but no package has been selected to satisfy it."
showPackageProblem (ExtraDep pkgid) =
    "the package configuration specifies "
        ++ prettyShow pkgid
        ++ " but (with the given flag assignment) the package does not actually"
        ++ " depend on any version of that package."
showPackageProblem (InvalidDep dep pkgid) =
    "the package depends on "
        ++ prettyShow dep
        ++ " but the configuration specifies "
        ++ prettyShow pkgid
        ++ " which does not satisfy the dependency."

-- | A solver package is valid if the flag assignment is total and if
-- in the configuration given by the flag assignment, all the package
-- dependencies are satisfied by the specified packages.
configuredPackageProblems ::
    Platform ->
    CompilerInfo ->
    SolverPackage PackageLocation ->
    [PackageProblem]
configuredPackageProblems
    platform
    cinfo
    (SolverPackage pkg specifiedFlags stanzas specifiedDeps0 _specifiedExeDeps') =
        [ DuplicateFlag flag
        | flag <- PD.findDuplicateFlagAssignments specifiedFlags
        ]
            ++ [MissingFlag flag | OnlyInLeft flag <- mergedFlags]
            ++ [ExtraFlag flag | OnlyInRight flag <- mergedFlags]
            ++ [ DuplicateDeps pkgs
               | pkgs <-
                    CD.nonSetupDeps
                        ( fmap
                            (fmap toList . duplicatesBy (comparing packageName))
                            specifiedDeps1
                        )
               ]
            ++ [MissingDep dep | OnlyInLeft dep <- mergedDeps]
            ++ [ExtraDep pkgid | OnlyInRight pkgid <- mergedDeps]
            ++ [ InvalidDep dep pkgid | InBoth dep pkgid <- mergedDeps, not (packageSatisfiesDependency pkgid dep)
               ]
      where
        -- TODO: sanity tests on executable deps

        thisPkgName :: PackageName
        thisPkgName = packageName (srcpkgDescription pkg)

        specifiedDeps1 :: ComponentDeps [PackageId]
        specifiedDeps1 = fmap (map solverSrcId) specifiedDeps0

        mergedFlags :: [MergeResult PD.FlagName PD.FlagName]
        mergedFlags =
            mergeBy
                compare
                (sort $ map PD.flagName (PD.genPackageFlags (srcpkgDescription pkg)))
                (sort $ map fst (PD.unFlagAssignment specifiedFlags)) -- TODO
        packageSatisfiesDependency :: PackageIdentifier -> Dependency -> Bool
        packageSatisfiesDependency
            (PackageIdentifier name version)
            (Dependency name' versionRange _) =
                assert (name == name') $
                    version `withinRange` versionRange

        dependencyName (Dependency name _ _) = name

        mergedDeps :: [MergeResult Dependency PackageId]
        mergedDeps = mergeDeps requiredDeps (fold specifiedDeps1)

        mergeDeps ::
            [Dependency] ->
            [PackageId] ->
            [MergeResult Dependency PackageId]
        mergeDeps required specified =
            let sortNubOn f = nubBy ((==) `on` f) . sortBy (compare `on` f)
             in mergeBy
                    (\dep pkgid -> dependencyName dep `compare` packageName pkgid)
                    (sortNubOn dependencyName required)
                    (sortNubOn packageName specified)

        compSpec = enableStanzas stanzas
        -- TODO: It would be nicer to use ComponentDeps here so we can be more
        -- precise in our checks. In fact, this no longer relies on buildDepends and
        -- thus should be easier to fix. As long as we _do_ use a flat list here, we
        -- have to allow for duplicates when we fold specifiedDeps; once we have
        -- proper ComponentDeps here we should get rid of the `nubOn` in
        -- `mergeDeps`.
        requiredDeps :: [Dependency]
        requiredDeps =
            -- TODO: use something lower level than finalizePD
            case finalizePD
                specifiedFlags
                compSpec
                (const Satisfied)
                platform
                cinfo
                []
                (srcpkgDescription pkg) of
                Right (resolvedPkg, _) ->
                    -- we filter self/internal dependencies. They are still there.
                    -- This is INCORRECT.
                    --
                    -- If we had per-component solver, it would make this unnecessary,
                    -- but no finalizePDs picks components we are not building, eg. exes.
                    -- See #3775
                    --
                    filter
                        ((/= thisPkgName) . dependencyName)
                        (PD.enabledBuildDepends resolvedPkg compSpec)
                        ++ maybe [] PD.setupDepends (PD.setupBuildInfo resolvedPkg)
                Left _ ->
                    error "configuredPackageInvalidDeps internal error"
