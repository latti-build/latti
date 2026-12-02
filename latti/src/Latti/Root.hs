{-# LANGUAGE DeriveGeneric #-}
-- | The roots of a rooted path ("Latti.Path"; DESIGN.md §8): the
-- directories a plan names, whose place the layout decides.
module Latti.Root (
    Root (..),
) where

import GHC.Generics (Generic)
import qualified Data.Binary as Binary
import Distribution.Package (PackageId, UnitId)

-- | Where a path of a plan is rooted (DESIGN.md §8, rooted paths): the
-- project, its build directory, a unit's directory below that, a
-- package's sources, or, for a file of the machine (a tool, the
-- compiler's installation, a directory of the system), the whole path.
--
-- A configured unit ("Latti.Unit") names its sources under 'Sources' and
-- a directory of the system by 'Unrooted'. The edges of the graph are
-- made from absolute paths, and "Latti.Export" roots each by the deepest
-- root it lies under, for the export: the build takes them absolute, and
-- has no use for their roots. Of a component's steps, the paths the
-- graph constructor is given (an output, an artifact, a file a command
-- reads or writes) are rooted by the same rule where they enter its
-- unit's analysis, from the unit's own roots, and resolved for the edge;
-- the others, most of a command's arguments, are only made absolute. An
-- edge of a unit written by hand is rooted the same way where it enters.
-- Rooted paths in the analysis itself are TASK-48 of the backlog.
data Root
    = Project
    | BuildDir
    | UnitDir UnitId
    | Sources PackageId
    | Unrooted FilePath
    deriving (Eq, Ord, Show, Generic)

-- The serialised form planning keeps a configured unit in ("Latti.Unit.Kept"):
-- the generic one.
instance Binary.Binary Root
