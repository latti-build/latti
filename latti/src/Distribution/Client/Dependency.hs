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
) where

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
import qualified Latti.Package as Model
import Latti.Package.Solver (cabalPackageName)
import qualified Latti.Relax as Relax

import Distribution.Package (
    Package (..),
    PackageId,
    PackageName,
    packageName,
 )
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import qualified Distribution.Simple.PackageIndex as InstalledPackageIndex

import Distribution.Solver.Types.LabeledPackageConstraint
import Distribution.Solver.Types.PackageConstraint
import qualified Distribution.Solver.Types.PackageIndex as PackageIndex
import Distribution.Solver.Types.SourcePackage

import qualified Data.Map as Map
import Data.Maybe (mapMaybe)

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

    relaxDeps :: SourcePackage PackageLocation -> SourcePackage PackageLocation
    relaxDeps srcPkg =
        srcPkg{srcpkgModel = relaxModelDeps relKind relDeps (srcpkgPackageId srcPkg) (srcpkgModel srcPkg)}

-- | Relax the dependencies of this release's model if needed
-- ("Latti.Relax"), as cabal-install relaxes its description.
relaxModelDeps :: RelaxKind -> RelaxDeps -> PackageId -> Model.Package -> Model.Package
relaxModelDeps _ rd _ pkg | not (isRelaxDeps rd) = pkg -- subsumed by no-op case in 'removeBounds'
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

-- | Whether 'relaxModelDeps' may rewrite the dependencies of this release:
-- under @all@, under an entry not scoped to a package, or under one scoped to
-- this package or this release. Whether the release depends on the entry's
-- subject is not looked at, since that needs its model, so an answer of
-- 'True' may be a rewrite that changes nothing. The derived index
-- ("Latti.DerivedIndex") holds the dependencies as their authors wrote them,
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
