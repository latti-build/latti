{-# LANGUAGE DeriveFunctor #-}
{-# LANGUAGE DeriveGeneric #-}

module Distribution.Client.Types.PackageSpecifier (
    PackageSpecifier (..),
    pkgSpecifierTarget,
    pkgSpecifierConstraints,
) where

import Distribution.Package (Package (..), packageName, packageVersion)
import Distribution.Types.PackageName (PackageName)
import Distribution.Version (thisVersion)

import Distribution.Solver.Types.ConstraintSource
import Distribution.Solver.Types.LabeledPackageConstraint
import Distribution.Solver.Types.PackageConstraint
import GHC.Generics (Generic)

-- | A fully or partially resolved reference to a package.
data PackageSpecifier pkg
    = -- | A partially specified reference to a package (either source or
      -- installed). It is specified by package name and optionally some
      -- required properties. Use a dependency resolver to pick a specific
      -- package satisfying these properties.
      NamedPackage PackageName [PackageProperty]
    | -- | A fully specified source package.
      SpecificSourcePackage pkg
    deriving (Eq, Generic, Show)


pkgSpecifierTarget :: Package pkg => PackageSpecifier pkg -> PackageName
pkgSpecifierTarget (NamedPackage name _) = name
pkgSpecifierTarget (SpecificSourcePackage pkg) = packageName pkg

pkgSpecifierConstraints ::
    Package pkg =>
    PackageSpecifier pkg ->
    [LabeledPackageConstraint]
pkgSpecifierConstraints (NamedPackage name props) = map toLpc props
  where
    toLpc prop =
        LabeledPackageConstraint
            (PackageConstraint (scopeToplevel name) prop)
            ConstraintSourceUserTarget
pkgSpecifierConstraints (SpecificSourcePackage pkg) =
    [LabeledPackageConstraint pc ConstraintSourceUserTarget]
  where
    pc =
        PackageConstraint
            (ScopeTarget $ packageName pkg)
            (PackagePropertyVersion $ thisVersion (packageVersion pkg))

