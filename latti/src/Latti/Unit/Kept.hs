{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The configured target graph as planning keeps it between runs
-- (DESIGN.md §8, §11).
--
-- A unit is kept without what it has of its package's @.cabal@ file
-- ("Latti.Unit", 'CabalFile'), which the units of a package share and
-- which is most of a unit's size. A package is kept with its model, as
-- its file reads, and the bytes of the revision the plan chose. The
-- model configured for the unit, and that as Cabal's description, are
-- functions of the model, the unit's flags, the platform and the
-- compiler: they are made when the graph is read ('keptPlan'), once a
-- package, and only when a reader of one of its units asks for them.
--
-- The serialised form is each type's generic one. It is a cache's: a
-- graph is read by the @latti@ that kept it and by no other
-- ("Latti.Planning").
module Latti.Unit.Kept (
    KeptGraph (..),
    KeptPackage (..),
    keepPlan,
    keptPlan,
) where

import Data.Binary (Binary)
import qualified Data.ByteString.Lazy as LBS
import Data.Foldable (toList)
import qualified Data.Map.Strict as Map
import GHC.Generics (Generic)

import Distribution.Compiler (CompilerId)
import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.Package (packageId)
import Distribution.System (Platform)
import qualified Distribution.Utils.Graph as Graph

import Distribution.Client.InstallPlan (GenericPlanPackage (..))
import qualified Distribution.Client.InstallPlan as InstallPlan

import Latti.Namespace (Namespaces)
import qualified Latti.Package as Model
import qualified Latti.Package.Configure as Model (Validation (..))
import Latti.PackageDescription (ConfiguredPackage (configuredPackage), configurePackage, environmentFor, renderConfigureError, toPackageDescription)
import Latti.Unit (CabalFile (..), UnitOf (..), UnitPlan, unitCabalFile, unitModel)

-- | A configured target graph, kept.
data KeptGraph = KeptGraph
    { keptInstalled :: [IPI.InstalledPackageInfo]
    -- ^ The packages installed with the compiler that the units depend
    -- on, in the order of their unit ids.
    , keptPackages :: [KeptPackage]
    -- ^ The packages built from source, in the order of their ids.
    , keptNamespaces :: Namespaces
    -- ^ The namespaces each package built from source was resolved in.
    , keptWarnings :: [String]
    -- ^ What making the units warned of, in the order it did: said on
    -- every run, whether the units were made in it or not.
    }
    deriving (Generic)

instance Binary KeptGraph

-- | A package built from source, with its units.
data KeptPackage = KeptPackage
    { keptModel :: Model.Package
    -- ^ Its model (DESIGN.md §2), not configured.
    , keptRevision :: Maybe LBS.ByteString
    -- ^ The @.cabal@ file of the revision the plan chose.
    , keptUnits :: [UnitOf ()]
    -- ^ Its units, in the order of their ids; never none.
    }
    deriving (Generic)

instance Binary KeptPackage

-- | The graph of a plan, to keep, with the namespaces of its packages
-- and what making it warned of.
keepPlan :: UnitPlan -> Namespaces -> [String] -> KeptGraph
keepPlan plan namespaces warnings =
    KeptGraph
        { keptInstalled = [ipi | PreExisting ipi <- nodes]
        , keptPackages =
            -- A map's elements, in the order of its keys; the units of a
            -- package in the order the plan lists them, which is their
            -- ids'.
            [ KeptPackage
                { keptModel = configuredPackage (unitModel first)
                , keptRevision = unitCabalFile first
                , keptUnits = [unit{unitCabal = ()} | unit <- first : rest]
                }
            | first : rest <- Map.elems (Map.fromListWith (flip (++)) [(packageId unit, [unit]) | Configured unit <- nodes])
            ]
        , keptNamespaces = namespaces
        , keptWarnings = warnings
        }
  where
    nodes = InstallPlan.toList plan

-- | The plan of a kept graph, for the platform and the compiler it was
-- made for.
keptPlan :: Platform -> CompilerId -> KeptGraph -> UnitPlan
keptPlan platform compiler KeptGraph{keptInstalled, keptPackages} =
    InstallPlan.new . Graph.fromDistinctList $
        map PreExisting keptInstalled
            ++ [Configured unit{unitCabal = cabal} | package <- keptPackages, let cabal = cabalFile package, unit <- keptUnits package]
  where
    -- One value a package, which its units share, and nothing of it
    -- made until a unit's reader asks.
    cabalFile KeptPackage{keptModel, keptRevision, keptUnits} =
        CabalFile
            { cabalRevision = keptRevision
            , cabalModel = configured
            , cabalDescription = toPackageDescription configured
            }
      where
        -- A package's units have its flags.
        flags = foldMap unitFlags (take 1 keptUnits)
        configured = case configurePackage (environmentFor platform compiler flags keptModel) keptModel of
            Model.Success c -> c
            -- It was configured for these when its units were made.
            Model.Failure errors ->
                error . unlines $
                    ("Latti.Unit.Kept: a kept package does not configure: " ++ show (Model.packageName keptModel))
                        : map renderConfigureError (toList errors)
