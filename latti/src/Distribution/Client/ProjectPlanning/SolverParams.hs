{-# LANGUAGE RecordWildCards #-}

-- | Everything the solver is given, from the project's configuration:
-- the source and installed package indexes and the constraints. Apart from
-- solving, so that a plan made from a lock sees the source packages the
-- solver would see ("Latti.Resolution").
module Distribution.Client.ProjectPlanning.SolverParams (
    solverParams,
) where

import Data.Map (Map)
import qualified Data.Map as Map

import qualified Distribution.PackageDescription as PD
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import Distribution.Types.PackageName (PackageName)

import Distribution.Client.Dependency
import Distribution.Client.ProjectConfig.Types (SolverSettings (..))
import Distribution.Client.Types.PackageLocation (PackageLocation)
import Distribution.Client.Types.PackageSpecifier (pkgSpecifierTarget)
import Distribution.Client.Types.SourcePackageDb (SourcePackageDb)
import Distribution.Client.UserConstraint (userToPackageConstraint)
import Distribution.Solver.Types.ConstraintSource (ConstraintSource (..))
import Distribution.Solver.Types.LabeledPackageConstraint (LabeledPackageConstraint (..))
import Distribution.Solver.Types.OptionalStanza (OptionalStanza)
import Distribution.Solver.Types.SourcePackage (SourcePackage)

-- | Everything the solver is given: the source and installed package
-- indexes and the constraints. Separate from solving so
-- that a plan built from a lock sees the same source packages the solver
-- would ("Latti.Resolution", "Latti.TargetGraph").
solverParams ::
    SolverSettings ->
    InstalledPackageIndex ->
    SourcePackageDb ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    Map PackageName (Map OptionalStanza Bool) ->
    DepResolverParams
solverParams
    SolverSettings{..}
    installedPkgIndex
    sourcePkgDb
    localPackages
    pkgStanzasEnable =
        resolverParams
      where
        resolverParams :: DepResolverParams
        resolverParams =
            removeLowerBounds solverSettingAllowOlder
                . removeUpperBounds solverSettingAllowNewer
                . addConstraints
                    -- version constraints from the config file or command line
                    [ LabeledPackageConstraint (userToPackageConstraint pc) src
                    | (pc, src) <- solverSettingConstraints
                    ]
                . addConstraints
                    -- enable stanza constraints where the user asked to enable
                    [ LabeledPackageConstraint
                        ( PackageConstraint
                            (scopeToplevel pkgname)
                            (PackagePropertyStanzas stanzas)
                        )
                        ConstraintSourceConfigFlagOrTarget
                    | pkg <- localPackages
                    , let pkgname = pkgSpecifierTarget pkg
                          stanzaM = Map.findWithDefault Map.empty pkgname pkgStanzasEnable
                          stanzas =
                            [ stanza | stanza <- [minBound .. maxBound], Map.lookup stanza stanzaM == Just True
                            ]
                    , not (null stanzas)
                    ]
                . addConstraints
                    -- TODO: [nice to have] should have checked at some point that the
                    -- package in question actually has these flags.
                    [ LabeledPackageConstraint
                        ( PackageConstraint
                            (scopeToplevel pkgname)
                            (PackagePropertyFlags flags)
                        )
                        ConstraintSourceConfigFlagOrTarget
                    | (pkgname, flags) <- Map.toList solverSettingFlagAssignments
                    ]
                . addConstraints
                    -- TODO: [nice to have] we have user-supplied flags for unspecified
                    -- local packages (as well as specific per-package flags). For the
                    -- former we just apply all these flags to all local targets which
                    -- is silly. We should check if the flags are appropriate.
                    [ LabeledPackageConstraint
                        ( PackageConstraint
                            (scopeToplevel pkgname)
                            (PackagePropertyFlags flags)
                        )
                        ConstraintSourceConfigFlagOrTarget
                    | let flags = solverSettingFlagAssignment
                    , not (PD.nullFlagAssignment flags)
                    , pkg <- localPackages
                    , let pkgname = pkgSpecifierTarget pkg
                    ]
                $ stdResolverParams

        stdResolverParams :: DepResolverParams
        stdResolverParams =
            basicInstallPolicy
                installedPkgIndex
                sourcePkgDb
                localPackages
