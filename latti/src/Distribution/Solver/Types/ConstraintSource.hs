{-# LANGUAGE DeriveGeneric #-}
module Distribution.Solver.Types.ConstraintSource
    ( ConstraintSource(..)
    ) where

import GHC.Generics (Generic)
import Distribution.Solver.Types.ProjectConfigPath (ProjectConfigPath)

-- | Source of a 'PackageConstraint'. cabal-install has more: its
-- configuration files, the command line, @cabal freeze@, the repl and the
-- Setup interface's Cabal bounds, none of which latti has.
data ConstraintSource =

  -- | Local cabal.project file
    ConstraintSourceProjectConfig ProjectConfigPath

  -- | Target specified by the user, e.g., @cabal install package-0.1.0.0@
  -- implies @package==0.1.0.0@.
  | ConstraintSourceUserTarget

  -- | Constraint specified by a config file, a command line flag, or a user
  -- target, when a more specific source is not known.
  | ConstraintSourceConfigFlagOrTarget

  -- | Constraint introduced by --enable-profiling-shared, which requires features
  -- from Cabal >= 3.13
  | ConstraintSourceProfiledDynamic
  deriving (Show, Eq, Generic)
