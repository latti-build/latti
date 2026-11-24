{-# LANGUAGE TypeFamilies #-}

-- | What mix-in linking makes of a component: its identity, the units
-- it sees, and its instantiation. Cabal's Backpack configure links a
-- unit's components ("Latti.Provider"), and leaves a
-- 'ComponentLocalBuildInfo' for each; 'linked' reads off it, once, what
-- the analysis renders commands from, so that no step holds the
-- inherited record.
module Latti.Analysis.Linked (
    Linked (..),
    linked,
) where

import Distribution.Backpack (OpenModule, OpenUnitId)
import Distribution.ModuleName (ModuleName)
import Distribution.Package (ComponentId, UnitId)
import Distribution.Types.ComponentLocalBuildInfo (ComponentLocalBuildInfo (..), componentIsIndefinite)
import Distribution.Types.ComponentName (ComponentName)
import Distribution.Types.ModuleRenaming (ModuleRenaming)
import Distribution.Utils.Graph (IsNode (..))

-- | A component as linked.
data Linked = Linked
    { linkedName :: ComponentName
    , linkedUnitId :: UnitId
    -- ^ The unit's id, or for a component of a package built whole, the
    -- id Backpack's configure derives from the unit's.
    , linkedComponentId :: ComponentId
    , linkedCompatKey :: Maybe String
    -- ^ A library's package key: what its modules' symbols are named by.
    , linkedInstantiation :: [(ModuleName, OpenModule)]
    -- ^ A library's holes with what fills them, or with themselves for
    -- an indefinite library.
    , linkedIndefinite :: Bool
    -- ^ A library with holes left open: typechecked, never compiled.
    , linkedSees :: [(OpenUnitId, ModuleRenaming)]
    -- ^ The units its modules may import from, each with the renaming
    -- of its modules, in the order the compiler is told of them.
    , linkedLibraries :: [UnitId]
    -- ^ The units of the libraries it depends on.
    , linkedTools :: [UnitId]
    -- ^ The units of the executables it runs.
    , linkedInternal :: [UnitId]
    -- ^ The components of its own unit it depends on.
    }

-- | A unit's components by unit id, each with those of the unit it
-- depends on: for their order.
instance IsNode Linked where
    type Key Linked = UnitId
    nodeKey = linkedUnitId
    nodeNeighbors = linkedInternal

-- | The component as Backpack's configure linked it.
linked :: ComponentLocalBuildInfo -> Linked
linked clbi =
    Linked
        { linkedName = componentLocalName clbi
        , linkedUnitId = componentUnitId clbi
        , linkedComponentId = componentComponentId clbi
        , linkedCompatKey = case clbi of
            LibComponentLocalBuildInfo{componentCompatPackageKey = key} -> Just key
            _ -> Nothing
        , linkedInstantiation = case clbi of
            LibComponentLocalBuildInfo{componentInstantiatedWith = insts} -> insts
            _ -> []
        , linkedIndefinite = componentIsIndefinite clbi
        , linkedSees = componentIncludes clbi
        , linkedLibraries = map fst (componentPackageDeps clbi)
        , linkedTools = componentExeDeps clbi
        , linkedInternal = componentInternalDeps clbi
        }
