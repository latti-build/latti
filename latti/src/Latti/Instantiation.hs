-- | Instantiation of Backpack units (DESIGN.md §8): the units a plan
-- builds once mix-in linking ("Latti.MixinLinking") has left each
-- component a unit with a hole for each of its requirements.
--
-- A unit with holes is instantiated by filling each hole with a module.
-- The result is an instance: the component, built with its requirements
-- filled by those modules, whose unit id is the component's id and a
-- hash of the instantiation. Filling the holes of a unit fills the
-- holes of the units it depends on as well, so an instance needs the
-- instances its dependencies become under the same instantiation: the
-- units a plan builds are the closure of the units it starts from.
--
-- The planner takes the closure over its plan ("Distribution.Client.ProjectPlanning"),
-- and the analysis over the components of one unit
-- ("Latti.ComponentBuildInfo"); each says what a component's instances
-- need.
module Latti.Instantiation (
    Instance (..),
    instanceUnitId,
    Unfilled (..),
    substUnitId,
    substModule,
    instances,
) where

import Control.Monad (unless)
import Control.Monad.Trans.Class (lift)
import Control.Monad.Trans.State.Strict (StateT, execStateT, gets, modify')
import Data.Foldable (traverse_)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map

import Distribution.Backpack (DefUnitId, OpenModule (..), OpenUnitId (..), mkDefUnitId, unDefUnitId)
import Distribution.ModuleName (ModuleName)
import Distribution.Types.ComponentId (ComponentId)
import Distribution.Types.Module (Module (..))
import Distribution.Types.UnitId (UnitId)

-- | A component with every one of its requirements filled.
data Instance = Instance
    { instanceComponent :: ComponentId
    , instanceWith :: Map ModuleName Module
    -- ^ The module filling each requirement. Empty for a component
    -- without requirements, whose instance is the component itself.
    }
    deriving (Eq, Show)

-- | An instance's unit id: the component's id, and for an instance with
-- requirements a hash of what fills them.
instanceUnitId :: Instance -> DefUnitId
instanceUnitId (Instance cid insts) = mkDefUnitId cid insts

-- | A requirement that an instantiation does not fill.
newtype Unfilled = Unfilled ModuleName
    deriving (Eq, Show)

-- | A unit with an instantiation substituted for its holes: the unit
-- itself if it is definite, the instance of its component otherwise.
substUnitId :: Map ModuleName Module -> OpenUnitId -> Either Unfilled DefUnitId
substUnitId _ (DefiniteUnitId uid) = Right uid
substUnitId subst (IndefFullUnitId cid holes) = mkDefUnitId cid <$> traverse (substModule subst) holes

-- | A module with an instantiation substituted: a hole is the module
-- filling it, a module of a unit is that module of the unit substituted.
substModule :: Map ModuleName Module -> OpenModule -> Either Unfilled Module
substModule subst (OpenModuleVar m) = maybe (Left (Unfilled m)) Right (Map.lookup m subst)
substModule subst (OpenModule uid m) = (\uid' -> Module uid' m) <$> substUnitId subst uid

-- | Every instance a set of units reaches, by unit id: each unit's own,
-- the instances the modules filling its holes are of, and, for each
-- instance whose component is known, the instances of the units the
-- component needs under its instantiation.
--
-- The units it starts from have no holes. A component is known when
-- @needs@ says what its instances need; an unknown component's instance
-- needs nothing (a unit a plan does not build, for instance). A definite
-- unit is no instance: it is built as it is.
instances ::
    -- | The units an instance of a component needs, with the component's
    -- holes in them.
    (ComponentId -> [OpenUnitId]) ->
    -- | The units to start from.
    [OpenUnitId] ->
    Either Unfilled (Map UnitId Instance)
instances needs roots = execStateT (traverse_ (unit Map.empty) roots) Map.empty
  where
    unit :: Map ModuleName Module -> OpenUnitId -> StateT (Map UnitId Instance) (Either Unfilled) DefUnitId
    unit _ (DefiniteUnitId uid) = return uid
    unit subst (IndefFullUnitId cid holes) = do
        insts <- traverse (module_ subst) holes
        let i = Instance cid insts
            uid = instanceUnitId i
        seen <- gets (Map.member (unDefUnitId uid))
        unless seen $ do
            modify' (Map.insert (unDefUnitId uid) i)
            traverse_ (unit insts) (needs cid)
        return uid

    module_ :: Map ModuleName Module -> OpenModule -> StateT (Map UnitId Instance) (Either Unfilled) Module
    module_ subst (OpenModuleVar m) = maybe (lift (Left (Unfilled m))) return (Map.lookup m subst)
    module_ subst (OpenModule uid m) = (\uid' -> Module uid' m) <$> unit subst uid
