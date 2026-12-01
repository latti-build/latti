{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TupleSections #-}

-- | Mix-in linking of a component (DESIGN.md §8): what each module name in
-- scope is, once the requirements of the component and of the libraries
-- it includes are filled by the modules provided under the same name.
-- Its input is the component's includes ("Latti.ComponentIncludes"); its
-- output is the component's unit with its holes, the units of the
-- libraries it includes, and its module shape. Instantiation
-- ("Distribution.Backpack.ReadyComponent") takes it from here.
--
-- It runs in steps:
--
-- 1. Each include is renamed: its provisions by the renaming of its
--    modules, its requirements by its @requires@ renaming.
-- 2. The component's requirements are those of its own signatures and of
--    its includes that no module in scope provides. Its unit is its id
--    with a hole for each.
-- 3. Unification: every module provided under the name of a requirement
--    is unified with the requirement, and with every other module
--    provided under that name.
-- 4. The module shape is read back, and checked: a component that is not
--    a library has no requirement left, and every re-export names one
--    module.
--
-- Unification is Huet's, over a union-find in which a class takes the
-- term of the second of the two it is made from, as Cabal's linker
-- does: a unit unified with a definite unit reads back as the definite
-- one, so the units that come out are the ones Cabal's linker gave.
module Latti.MixinLinking (
    LinkedComponent (..),
    linkedComponentId,
    linkedUnit,
    linkedInstantiation,
    LinkedMap,
    extendLinkedMap,
    linkComponent,
    renderLinked,

    -- * Errors
    LinkError (..),
    Mismatch (..),
    ModuleSource (..),
    renderLinkError,
) where

import Control.Monad (forM, forM_, when)
import Control.Monad.Trans.Class (lift)
import Control.Monad.Trans.Except (ExceptT, runExceptT, throwE)
import Control.Monad.Trans.State.Strict (State, gets, modify', runState)
import Data.Either (partitionEithers)
import qualified Data.IntMap.Strict as IntMap
import qualified Data.IntSet as IntSet
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as NonEmpty
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Semigroup (sconcat)
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T

import Distribution.Backpack (DefUnitId, OpenModule (..), OpenUnitId (..))
import Distribution.ModuleName (ModuleName)
import Distribution.Package (ComponentId, PackageId, PackageName, packageName)
import Distribution.Pretty (Pretty, prettyShow)
import qualified Distribution.Types.BuildInfo as C
import qualified Distribution.Types.Component as C
import Distribution.Types.ComponentInclude (ComponentInclude (..))
import Distribution.Types.ComponentName (ComponentName (..), showComponentName)
import Distribution.Types.AnnotatedId (AnnotatedId (..))
import Distribution.Types.IncludeRenaming (IncludeRenaming (..))
import qualified Distribution.Types.Library as C
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.ModuleReexport (ModuleReexport (..))
import Distribution.Types.ModuleRenaming (ModuleRenaming (..), interpModuleRenaming)

import Distribution.Backpack.FullUnitId (FullDb, FullUnitId (..))
import Distribution.Backpack.ModuleShape (ModuleShape (..))
import Latti.ComponentIncludes (Included (..))
import Latti.Package.Configure (Validation (..))

-- | A component mix-in linked: the record instantiation reads.
data LinkedComponent = LinkedComponent
    { linkedId :: AnnotatedId ComponentId
    , linkedComponent :: C.Component
    , linkedPublic :: Bool
    -- ^ Whether it is the package's main library.
    , linkedTools :: [AnnotatedId OpenUnitId]
    -- ^ The executables it runs, which take no part in linking.
    , linkedLibraries :: [ComponentInclude OpenUnitId ModuleRenaming]
    -- ^ The libraries it includes, each as the unit linking made of it,
    -- with the renaming of its modules; its requirements' renaming is in
    -- the unit. A signature library is here too when the component has
    -- no requirement left, so that the library is checked against what
    -- fills it.
    , linkedSignatures :: [ComponentInclude OpenUnitId ModuleRenaming]
    -- ^ The signature libraries (no module, a requirement) it includes,
    -- when it has requirements left.
    , linkedShape :: ModuleShape
    -- ^ The modules it provides, and its requirements.
    }

linkedComponentId :: LinkedComponent -> ComponentId
linkedComponentId = ann_id . linkedId

-- | Its unit: its id, with a hole for each of its requirements.
linkedUnit :: LinkedComponent -> OpenUnitId
linkedUnit l = IndefFullUnitId (linkedComponentId l) (Map.fromList (linkedInstantiation l))

-- | The holes of its unit: each requirement filled by itself.
linkedInstantiation :: LinkedComponent -> [(ModuleName, OpenModule)]
linkedInstantiation l = [(r, OpenModuleVar r) | r <- Set.toList (modShapeRequires (linkedShape l))]

-- | The unit and the shape of each component linked so far, the
-- dependencies' and the package's own, by component id.
type LinkedMap = Map ComponentId (OpenUnitId, ModuleShape)

extendLinkedMap :: LinkedComponent -> LinkedMap -> LinkedMap
extendLinkedMap l = Map.insert (linkedComponentId l) (linkedUnit l, linkedShape l)

-- | Where a module in scope comes from.
data ModuleSource
    = FromMixins PackageName ComponentName IncludeRenaming
    | FromBuildDepends PackageName ComponentName
    | FromExposedModules ModuleName
    | FromOtherModules ModuleName
    | FromSignatures ModuleName
    deriving (Eq, Show)

-- | Why two modules or units do not unify.
data Mismatch
    = UnitsDiffer DefUnitId DefUnitId
    | ComponentsDiffer ComponentId ComponentId
    | NamesDiffer ModuleName ModuleName
    deriving (Eq, Show)

-- | What stops a component from being linked.
data LinkError
    = -- | An include's @requires@ renaming hides modules.
      RequirementsHidden ModuleSource
    | -- | An include renames one requirement to several names.
      ConflictingRenamings ModuleSource ModuleName [ModuleName]
    | -- | An include renames requirements its library does not have.
      NotRequired ModuleSource PackageId ComponentName (Set ModuleName)
    | -- | An include renames a module its library does not provide.
      NotExposed ModuleSource PackageId ModuleName
    | -- | Two modules provided under one name that is a requirement are
      -- not the same module.
      AmbiguousModule ModuleName (OpenModule, ModuleSource) (OpenModule, ModuleSource) Mismatch [ModuleSource]
    | -- | A requirement would be filled by a module of the component
      -- itself.
      FilledLocally ModuleName ModuleSource ModuleSource
    | -- | The module provided under a requirement's name does not fill it.
      Unfillable ModuleName OpenModule OpenModule Mismatch [ModuleSource]
    | -- | Filling the requirements makes a unit contain itself.
      MutuallyRecursive Text [ModuleName]
    | -- | A component that is not a library has requirements left.
      UnfilledRequirements (NonEmpty (ModuleName, [ModuleSource]))
    | -- | A re-export names no module in scope.
      UnresolvedReexport ModuleReexport
    | -- | A re-export names several modules.
      AmbiguousReexport ModuleReexport (OpenModule, ModuleSource) [(OpenModule, ModuleSource)]
    | -- | Two exports have one name.
      ExportedTwice ModuleName
    deriving (Eq, Show)

-- | Link a component, given the units and shapes of what it includes,
-- the expansion of the definite units they may name, and its package.
linkComponent :: FullDb -> PackageId -> LinkedMap -> Included -> Validation (NonEmpty LinkError) LinkedComponent
linkComponent expand pkgid shapes Included{includedId, includedComponent, includedTools, includedPublic, includedLibraries} =
    case partitionEithers (map (renameInclude shapes) includedLibraries) of
        (e : es, _) -> Failure (sconcat (e :| es))
        ([], renamed) ->
            let requirements = componentRequirements own renamed
                self = IndefFullUnitId (ann_id includedId) (Map.fromList [(r, OpenModuleVar r) | r <- Set.toList requirements])
             in case runState (runExceptT (unifyComponent expand (ann_id includedId) self own renamed)) emptyNodes of
                    (result, nodes) -> case (reverse (nodesErrors nodes), result) of
                        ([], Right scope) -> finish requirements self scope
                        (recorded, Left fatal) -> Failure (NonEmpty.fromList (recorded ++ [fatal]))
                        (e : es, Right _) -> Failure (e :| es)
  where
    own = ownModules includedComponent

    finish requirements self (Scope provided remaining, libraries, signatures) =
        case (unfilled, reexportErrors) of
            (Just u, _) -> Failure (UnfilledRequirements u :| [])
            (Nothing, e : es) -> Failure (e :| es)
            (Nothing, []) -> case twice of
                m : _ -> Failure (ExportedTwice m :| [])
                [] ->
                    Success
                        LinkedComponent
                            { linkedId = includedId
                            , linkedComponent = includedComponent
                            , linkedPublic = includedPublic
                            , linkedTools = map (fmap (`IndefFullUnitId` Map.empty)) includedTools
                            , linkedLibraries = if Set.null requirements then libraries ++ signatures else libraries
                            , linkedSignatures = if Set.null requirements then [] else signatures
                            , linkedShape = ModuleShape (Map.fromList exports) (Map.keysSet remaining)
                            }
      where
        unfilled
            | Set.null requirements || isLibrary includedComponent = Nothing
            | otherwise = Just (NonEmpty.fromList [(r, maybe [] (map fst) (Map.lookup r remaining)) | r <- Set.toList requirements])

        -- What the component exports: never one of its other modules.
        visible = Map.withoutKeys provided (Set.fromList (ownOther own))
        (reexportErrors, reexported) = partitionEithers (map (resolveReexport pkgid visible) (ownReexports own))
        exports = [(m, OpenModule self m) | m <- ownExposed own] ++ reexported
        twice = duplicates (map fst exports)

    isLibrary (C.CLib _) = True
    isLibrary _ = False

-- | The names that occur more than once, each at its second occurrence.
duplicates :: Ord a => [a] -> [a]
duplicates = go Set.empty
  where
    go _ [] = []
    go seen (x : xs)
        | x `Set.member` seen = x : go seen xs
        | otherwise = go (Set.insert x seen) xs

-- * The component's own modules

data Own = Own
    { ownExposed :: [ModuleName]
    , ownOther :: [ModuleName]
    , ownSignatures :: [ModuleName]
    , ownReexports :: [ModuleReexport]
    }

-- | A library's exposed modules, signatures and re-exports; any
-- component's other modules.
ownModules :: C.Component -> Own
ownModules c = case c of
    C.CLib lib -> Own (C.exposedModules lib) other (C.signatures lib) (C.reexportedModules lib)
    _ -> Own [] other [] []
  where
    other = C.otherModules (C.componentBuildInfo c)

-- * Step 1: the includes renamed

-- | An include, renamed.
data Renamed = Renamed
    { renamedInclude :: ComponentInclude ComponentId IncludeRenaming
    , renamedSource :: ModuleSource
    , renamedUnit :: OpenUnitId
    -- ^ The library's unit, its requirements renamed.
    , renamedProvides :: Map ModuleName [OpenModule]
    -- ^ The modules it provides, under their new names. Two renamed to
    -- one name are both there, the later first.
    , renamedRequires :: Set ModuleName
    -- ^ Its requirements, under their new names.
    , renamedModuleRenaming :: ModuleRenaming
    -- ^ The renaming of its modules, a hiding written out as the modules
    -- it leaves.
    , renamedSignature :: Bool
    -- ^ Whether the library is a signature library: no module, and a
    -- requirement.
    , renamedNames :: (Set ModuleName, Set ModuleName)
    -- ^ The names it provides and requires, as the component's
    -- requirements count them, where a module renamed twice provides
    -- the first name only.
    }

renameInclude :: LinkedMap -> ComponentInclude ComponentId IncludeRenaming -> Either (NonEmpty LinkError) Renamed
renameInclude shapes ci@ComponentInclude{ci_ann_id = aid, ci_renaming = renaming@(IncludeRenaming provRenaming reqRenaming), ci_implicit} =
    case hidden ++ conflicts ++ unused ++ unexposed of
        e : es -> Left (e :| es)
        [] ->
            Right
                Renamed
                    { renamedInclude = ci
                    , renamedSource = source
                    , renamedUnit = substituteUnit holes unit
                    , renamedProvides = Map.map (map (substituteModule holes)) (Map.fromListWith (++) [(k, [m]) | (k, m) <- provided])
                    , renamedRequires = Set.map (\k -> Map.findWithDefault k k reqRenames) reqs
                    , renamedModuleRenaming = moduleRenaming
                    , renamedSignature = Map.null provs && not (Set.null reqs)
                    , renamedNames =
                        ( Set.fromList (mapMaybe (interpModuleRenaming provRenaming) (Map.keys provs))
                        , Set.map (\k -> fromMaybe k (interpModuleRenaming reqRenaming k)) reqs
                        )
                    }
  where
    (unit, ModuleShape provs reqs) =
        Map.findWithDefault (error ("Latti.MixinLinking: no shape for " ++ prettyShow (ann_id aid))) (ann_id aid) shapes
    pid = ann_pid aid
    source
        | ci_implicit = FromBuildDepends (packageName pid) (ann_cname aid)
        | otherwise = FromMixins (packageName pid) (ann_cname aid) renaming

    reqRenameList = case reqRenaming of
        ModuleRenaming rns -> rns
        _ -> []
    hidden = [RequirementsHidden source | HidingRenaming _ <- [reqRenaming]]
    -- Each requirement's new names, in the order of the file.
    reqTargets = Map.fromListWith (flip (++)) [(k, [v]) | (k, v) <- reqRenameList]
    conflicts = [ConflictingRenamings source k vs | (k, vs@(_ : _ : _)) <- Map.toList reqTargets]
    -- A requirement renamed twice is renamed to the last of its names.
    reqRenames = Map.map last reqTargets
    holes = Map.map OpenModuleVar reqRenames
    unused =
        [ NotRequired source pid (ann_cname aid) leftover
        | let leftover = Map.keysSet reqRenames `Set.difference` reqs
        , not (Set.null leftover)
        ]

    (provided, unexposed, moduleRenaming) = case provRenaming of
        DefaultRenaming -> (Map.toList provs, [], provRenaming)
        HidingRenaming hides ->
            let kept = [(k, m) | (k, m) <- Map.toList provs, k `notElem` hides]
             in (kept, [], ModuleRenaming [(k, k) | (k, _) <- kept])
        ModuleRenaming rns ->
            ( [(to, m) | (from, to) <- rns, Just m <- [Map.lookup from provs]]
            , [NotExposed source pid from | (from, _) <- rns, not (Map.member from provs)]
            , provRenaming
            )

-- | Fill holes by name; a hole not named stays.
substituteModule :: Map ModuleName OpenModule -> OpenModule -> OpenModule
substituteModule subst m = case m of
    OpenModuleVar name -> Map.findWithDefault m name subst
    OpenModule u name -> OpenModule (substituteUnit subst u) name

substituteUnit :: Map ModuleName OpenModule -> OpenUnitId -> OpenUnitId
substituteUnit subst u = case u of
    IndefFullUnitId cid insts -> IndefFullUnitId cid (Map.map (substituteModule subst) insts)
    DefiniteUnitId _ -> u

-- * Step 2: the component's requirements

-- | The requirements of the component's signatures and of its includes
-- that none of its modules and none of its includes provide.
componentRequirements :: Own -> [Renamed] -> Set ModuleName
componentRequirements own renamed = Set.difference required provided
  where
    provided = Set.unions (Set.fromList (ownExposed own ++ ownOther own) : map (fst . renamedNames) renamed)
    required = Set.unions (Set.fromList (ownSignatures own) : map (snd . renamedNames) renamed)

-- * Step 3: unification

-- | A module or unit term, held in the union-find by reference.
newtype ModuleRef = ModuleRef Int deriving (Eq)

newtype UnitRef = UnitRef Int deriving (Eq)

data ModuleNode
    = Hole ModuleName
    | ModuleOf UnitRef ModuleName

data UnitNode
    = -- | A unit with holes: a unique label, to find a unit that contains
      -- itself, its component and its instantiation.
      Open Int ComponentId (Map ModuleName ModuleRef)
    | Definite DefUnitId

-- | A class's term, at its root, or the reference it was joined to.
data Cell a = Root a | Joined Int

data Nodes = Nodes
    { nodesModules :: IntMap.IntMap (Cell ModuleNode)
    , nodesUnits :: IntMap.IntMap (Cell UnitNode)
    , nodesHoles :: Map ModuleName ModuleRef
    -- ^ The hole of each name: one for the component, shared by every
    -- term that has it.
    , nodesNext :: Int
    , nodesErrors :: [LinkError]
    -- ^ The errors that do not stop linking, the latest first.
    }

emptyNodes :: Nodes
emptyNodes = Nodes IntMap.empty IntMap.empty Map.empty 0 []

-- | Linking: an error here stops it.
type Linking = ExceptT LinkError (State Nodes)

-- | Unifying two terms: a mismatch stops it, and leaves joined what it
-- joined.
type Unifying = ExceptT Mismatch (State Nodes)

fresh :: State Nodes Int
fresh = do
    n <- gets nodesNext
    modify' (\s -> s{nodesNext = n + 1})
    return n

record :: LinkError -> Linking ()
record e = lift (modify' (\s -> s{nodesErrors = e : nodesErrors s}))

newModule :: ModuleNode -> State Nodes ModuleRef
newModule node = do
    n <- fresh
    modify' (\s -> s{nodesModules = IntMap.insert n (Root node) (nodesModules s)})
    return (ModuleRef n)

newUnit :: UnitNode -> State Nodes UnitRef
newUnit node = do
    n <- fresh
    modify' (\s -> s{nodesUnits = IntMap.insert n (Root node) (nodesUnits s)})
    return (UnitRef n)

hole :: ModuleName -> State Nodes ModuleRef
hole name = do
    existing <- gets (Map.lookup name . nodesHoles)
    case existing of
        Just r -> return r
        Nothing -> do
            r <- newModule (Hole name)
            modify' (\s -> s{nodesHoles = Map.insert name r (nodesHoles s)})
            return r

fromModule :: OpenModule -> State Nodes ModuleRef
fromModule (OpenModuleVar name) = hole name
fromModule (OpenModule u name) = do
    ur <- fromUnit u
    newModule (ModuleOf ur name)

fromUnit :: OpenUnitId -> State Nodes UnitRef
fromUnit (DefiniteUnitId d) = newUnit (Definite d)
fromUnit (IndefFullUnitId cid insts) = do
    insts' <- traverse fromModule insts
    label <- fresh
    newUnit (Open label cid insts')

-- | The root of a reference's class, and the class's term.
root :: IntMap.IntMap (Cell a) -> Int -> (Int, a)
root cells n = case IntMap.lookup n cells of
    Just (Root a) -> (n, a)
    Just (Joined m) -> root cells m
    Nothing -> error "Latti.MixinLinking.root: no such node"

moduleTerm :: ModuleRef -> State Nodes ModuleNode
moduleTerm (ModuleRef n) = gets (snd . (`root` n) . nodesModules)

unitTerm :: UnitRef -> State Nodes UnitNode
unitTerm (UnitRef n) = gets (snd . (`root` n) . nodesUnits)

-- | Join the first class to the second, which keeps its term.
joinModules :: ModuleRef -> ModuleRef -> State Nodes ()
joinModules (ModuleRef a) (ModuleRef b) = modify' $ \s ->
    let cells = nodesModules s
        (ra, _) = root cells a
        (rb, _) = root cells b
     in if ra == rb then s else s{nodesModules = IntMap.insert ra (Joined rb) cells}

joinUnits :: UnitRef -> UnitRef -> State Nodes ()
joinUnits (UnitRef a) (UnitRef b) = modify' $ \s ->
    let cells = nodesUnits s
        (ra, _) = root cells a
        (rb, _) = root cells b
     in if ra == rb then s else s{nodesUnits = IntMap.insert ra (Joined rb) cells}

unifyModules :: FullDb -> ModuleRef -> ModuleRef -> Unifying ()
unifyModules expand a b
    | a == b = return ()
    | otherwise = do
        ta <- lift (moduleTerm a)
        tb <- lift (moduleTerm b)
        case (ta, tb) of
            (Hole _, _) -> lift (joinModules a b)
            (_, Hole _) -> lift (joinModules b a)
            (ModuleOf ua na, ModuleOf ub nb) -> do
                when (na /= nb) (throwE (NamesDiffer na nb))
                lift (joinModules a b)
                unifyUnits expand ua ub

unifyUnits :: FullDb -> UnitRef -> UnitRef -> Unifying ()
unifyUnits expand a b
    | a == b = return ()
    | otherwise = do
        ta <- lift (unitTerm a)
        tb <- lift (unitTerm b)
        case (ta, tb) of
            (Definite da, Definite db)
                | da == db -> return ()
                | otherwise -> throwE (UnitsDiffer da db)
            -- The definite unit's class is the second, so that the class
            -- reads back as it.
            (Definite da, Open _ cb ib) -> withDefinite cb ib b da a
            (Open _ ca ia, Definite db) -> withDefinite ca ia a db b
            (Open _ ca ia, Open _ cb ib) -> unifyOpen ca ia a cb ib b
  where
    withDefinite c insts r d dr = do
        let FullUnitId dc dinsts = expand d
        dinsts' <- lift (traverse fromModule dinsts)
        unifyOpen c insts r dc dinsts' dr
    unifyOpen ca ia ra cb ib rb = do
        when (ca /= cb) (throwE (ComponentsDiffer ca cb))
        lift (joinUnits ra rb)
        sequence_ (Map.intersectionWith (unifyModules expand) ia ib)

-- | Read a module back as a term. A unit met again inside itself is a
-- mutual recursion, which GHC cannot build.
readModule :: ModuleRef -> Linking OpenModule
readModule = readModuleIn IntSet.empty

readModuleIn :: IntSet.IntSet -> ModuleRef -> Linking OpenModule
readModuleIn seen r = do
    t <- lift (moduleTerm r)
    case t of
        Hole name -> return (OpenModuleVar name)
        ModuleOf u name -> (`OpenModule` name) <$> readUnitIn seen u (T.pack (prettyShow name))

readUnitIn :: IntSet.IntSet -> UnitRef -> Text -> Linking OpenUnitId
readUnitIn seen u what = do
    t <- lift (unitTerm u)
    case t of
        Definite d -> return (DefiniteUnitId d)
        Open label cid insts
            | label `IntSet.member` seen -> throwE (MutuallyRecursive what (Map.keys insts))
            | otherwise -> IndefFullUnitId cid <$> traverse (readModuleIn (IntSet.insert label seen)) insts

-- | The modules in scope by name, each with where it comes from: those
-- provided, and the requirements.
data Scope a = Scope (Map ModuleName [(ModuleSource, a)]) (Map ModuleName [(ModuleSource, a)])

-- | Unify the component's scope, and read back the modules it provides,
-- its requirements left, and the units of what it includes (the
-- libraries, then the signature libraries).
unifyComponent ::
    FullDb ->
    ComponentId ->
    OpenUnitId ->
    Own ->
    [Renamed] ->
    Linking
        ( Scope OpenModule
        , [ComponentInclude OpenUnitId ModuleRenaming]
        , [ComponentInclude OpenUnitId ModuleRenaming]
        )
unifyComponent expand self selfUnit own renamed = do
    exposed <- lift (forM (ownExposed own) (\m -> provides (FromExposedModules m) m <$> fromModule (OpenModule selfUnit m)))
    other <- lift (forM (ownOther own) (\m -> provides (FromOtherModules m) m <$> fromModule (OpenModule selfUnit m)))
    signatures <- lift (forM (ownSignatures own) (\m -> requires (FromSignatures m) m <$> hole m))
    included <- lift (forM renamed scopeOf)
    let scopes = exposed ++ other ++ signatures ++ map fst included
        provided = Map.unionsWith (++) [p | Scope p _ <- scopes]
        required = Map.unionsWith (++) [r | Scope _ r <- scopes]
    forM_ (Map.toList (Map.intersectionWith (,) provided required)) $ \(name, (ps, rs)) ->
        fill expand self name ps rs
    provided' <- traverse (traverse (traverse readModule)) provided
    remaining <- traverse (traverse (traverse readModule)) (Map.difference required provided)
    let (libraries, sigs) = partitionEithers [if renamedSignature r then Right (r, u) else Left (r, u) | (r, u) <- map snd included]
    libraries' <- traverse readInclude libraries
    sigs' <- traverse readInclude sigs
    return (Scope provided' remaining, libraries', sigs')
  where
    provides source m r = Scope (Map.singleton m [(source, r)]) Map.empty
    requires source m r = Scope Map.empty (Map.singleton m [(source, r)])

    scopeOf r = do
        u <- fromUnit (renamedUnit r)
        reqs <- forM (Set.toList (renamedRequires r)) (\k -> (k,) . (: []) . (renamedSource r,) <$> hole k)
        provs <- traverse (traverse (fmap (renamedSource r,) . fromModule)) (renamedProvides r)
        return (Scope provs (Map.fromList reqs), (r, u))

    readInclude (r, u) = do
        let ci = renamedInclude r
            aid = ci_ann_id ci
        unit <- readUnitIn IntSet.empty u (T.pack (prettyShow (ann_cname aid)))
        return ComponentInclude{ci_ann_id = aid{ann_id = unit}, ci_renaming = renamedModuleRenaming r, ci_implicit = ci_implicit ci}

-- | Fill the requirement of one name: every module provided under it is
-- unified with the first, which is unified with the requirement. Each
-- module is read before it is unified, for the error to show it as it
-- was.
fill :: FullDb -> ComponentId -> ModuleName -> [(ModuleSource, ModuleRef)] -> [(ModuleSource, ModuleRef)] -> Linking ()
fill _ _ _ [] _ = return ()
fill _ _ _ _ [] = return ()
fill expand self name ((source, p) : ps) rs@((reqSource, r) : _) = do
    forM_ ps $ \(source', p') -> do
        m <- readModule p
        m' <- readModule p'
        result <- lift (runExceptT (unifyModules expand p p'))
        case result of
            Right () -> return ()
            Left mismatch -> record (AmbiguousModule name (m, source) (m', source') mismatch (map fst rs))
    m <- readModule p
    rm <- readModule r
    case m of
        OpenModule (IndefFullUnitId cid _) _ | cid == self -> record (FilledLocally name reqSource source)
        _ -> return ()
    result <- lift (runExceptT (unifyModules expand p r))
    case result of
        Right () -> return ()
        Left mismatch -> record (Unfillable name m rm mismatch (map fst rs))

-- * Step 4: the re-exports

-- | The module a re-export names, among those in scope: of the package
-- it names, if it names one.
resolveReexport :: PackageId -> Map ModuleName [(ModuleSource, OpenModule)] -> ModuleReexport -> Either LinkError (ModuleName, OpenModule)
resolveReexport pkgid inScope reexport@(ModuleReexport package from to) =
    case filter (fromPackage . fst) (Map.findWithDefault [] from inScope) of
        [] -> Left (UnresolvedReexport reexport)
        (s, m) : others -> case [(m', s') | (s', m') <- others, m' /= m] of
            [] -> Right (to, m)
            _ -> Left (AmbiguousReexport reexport (m, s) [(m', s') | (s', m') <- others])
  where
    fromPackage source = case package of
        Nothing -> True
        Just pn -> sourcePackage source == pn
    sourcePackage (FromMixins pn _ _) = pn
    sourcePackage (FromBuildDepends pn _) = pn
    sourcePackage _ = packageName pkgid

-- * Rendering

-- | The component as linked, for the log: its unit, what it includes, and
-- the modules it provides.
renderLinked :: LinkedComponent -> [Text]
renderLinked l =
    ("unit " <> pp (linkedUnit l))
        : map
            ("    " <>)
            ( [words' ["include", pp (ci_id i), pp (ci_renaming i)] | i <- linkedLibraries l]
                ++ ["signature include " <> pp (ci_id i) | i <- linkedSignatures l]
                ++ [pp k <> "=" <> pp v | (k, v) <- Map.toList (modShapeProvides (linkedShape l))]
            )
  where
    ci_id = ann_id . ci_ann_id

renderLinkError :: LinkError -> Text
renderLinkError e = T.intercalate "\n" $ case e of
    RequirementsHidden source -> ["Unsupported syntax 'requires hiding (...)'", inSource source]
    ConflictingRenamings source k vs ->
        ["Conflicting renamings of requirement " <> quoted k, "Renamed to: " <> T.intercalate ", " (map pp vs), inSource source]
    NotRequired source pid cname leftover ->
        [ "The " <> T.pack (showComponentName cname) <> " from package " <> quoted pid <> " does not require: " <> T.intercalate ", " (map pp (Set.toList leftover))
        , inSource source
        ]
    NotExposed source pid m -> ["Package " <> quoted pid <> " does not expose the module " <> quoted m, inSource source]
    AmbiguousModule name (m, s) (m', s') mismatch reqs ->
        [ "Ambiguous module " <> quoted name
        , "It could refer to"
        , "    " <> quoted m <> " brought into scope by " <> renderSource s
        , " or " <> quoted m' <> " brought into scope by " <> renderSource s'
        , renderMismatch mismatch
        , fillingOf reqs
        ]
    FilledLocally name reqSource source ->
        [ "Cannot instantiate requirement " <> quoted name <> " brought into scope by " <> renderSource reqSource
        , "with locally defined module brought into scope by " <> renderSource source
        , "as this would create a cyclic dependency, which GHC does not support."
        , "Try moving this module to a separate library, e.g.,"
        , "create a new stanza: library 'sublib'."
        ]
    Unfillable name m rm mismatch reqs ->
        [ "Could not instantiate requirement " <> quoted name
        , "    Expected: " <> pp m
        , "    Actual:   " <> pp rm
        , "(This can occur if an exposed module of a libraries shares a name with another module.)"
        , renderMismatch mismatch
        , fillingOf reqs
        ]
    MutuallyRecursive what names ->
        [ "Cannot instantiate requirement '" <> what <> "'"
        , "Ensure \"build-depends:\" doesn't include any library with signatures: " <> T.intercalate ", " (map quoted names)
        , "as this creates a cyclic dependency, which GHC does not support."
        ]
    UnfilledRequirements reqs ->
        "Non-library component has unfilled requirements:"
            : concat
                [ case sources of
                    [s] -> ["    " <> pp r <> " brought into scope by " <> renderSource s]
                    _ -> ("    " <> pp r) : ["        brought into scope by " <> renderSource s | s <- sources]
                | (r, sources) <- NonEmpty.toList reqs
                ]
    UnresolvedReexport (ModuleReexport (Just pn) from _) ->
        ["Problem with module re-exports:", "The package " <> quoted pn <> " does not export a module " <> quoted from]
    UnresolvedReexport (ModuleReexport Nothing from _) ->
        [ "Problem with module re-exports:"
        , "The module " <> quoted from <> " is not exported by any suitable package."
        , "It occurs in neither the 'exposed-modules' of this package,"
        , "nor any of its 'build-depends' dependencies."
        ]
    AmbiguousReexport (ModuleReexport package from _) (m, s) others ->
        [ "Problem with module re-exports:"
        , "Ambiguous reexport " <> quoted from
        , "It could refer to either:"
        , "    " <> quoted m <> " brought into scope by " <> renderSource s
        ]
            ++ ["or " <> quoted m' <> " brought into scope by " <> renderSource s' | (m', s') <- others]
            ++ case package of
                Nothing ->
                    [ "The ambiguity can be resolved by qualifying the"
                    , "re-export with a package name."
                    , "The syntax is 'packagename:ModuleName [as NewName]'."
                    ]
                Just _ ->
                    [ "The ambiguity can be resolved by using the"
                    , "mixins field to rename one of the module"
                    , "names differently."
                    ]
    ExportedTwice m -> ["Module name " <> pp m <> " is exported multiple times."]
  where
    inSource source = "In " <> renderSource source
    fillingOf reqs = "While filling requirements of " <> T.intercalate ", " (map renderSource reqs)

renderMismatch :: Mismatch -> Text
renderMismatch m = case m of
    UnitsDiffer a b -> "Couldn't match unit IDs: " <> pp a <> " and " <> pp b
    ComponentsDiffer a b -> "Couldn't match component IDs: " <> pp a <> " and " <> pp b
    NamesDiffer a b -> "Cannot match module names: " <> pp a <> " and " <> pp b

renderSource :: ModuleSource -> Text
renderSource s = case s of
    FromMixins pn cn renaming -> words' ["mixins:", component pn cn, pp renaming]
    FromBuildDepends pn cn -> "build-depends: " <> component pn cn
    FromExposedModules m -> "exposed-modules: " <> pp m
    FromOtherModules m -> "other-modules: " <> pp m
    FromSignatures m -> "signatures: " <> pp m
  where
    component pn cn = case cn of
        CLibName LMainLibName -> pp pn
        CLibName (LSubLibName n) -> pp pn <> ":" <> pp n
        _ -> pp pn <> " (" <> pp cn <> ")"

-- | Words joined by spaces, the empty ones left out.
words' :: [Text] -> Text
words' = T.unwords . filter (not . T.null)

pp :: Pretty a => a -> Text
pp = T.pack . prettyShow

quoted :: Pretty a => a -> Text
quoted a = "'" <> pp a <> "'"
