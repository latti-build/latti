{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE TypeFamilies #-}

-- | The build information of each component of a unit (DESIGN.md §8):
-- the @ComponentLocalBuildInfo@s the inherited build phases read off the
-- unit's @LocalBuildInfo@ ("Latti.Provider"), and the installed packages
-- its components reach.
--
-- The planner linked the unit's components to find its identity; this
-- links them once more, from the records of the libraries the unit
-- depends on, because a unit that is the package whole (a Custom or
-- Hooks package) carries its identity but no linking of its components.
-- It runs in steps:
--
-- 1. Each component's id: the unit's for a unit of one component, made
--    from it for a unit that is the package whole.
-- 2. Each component's includes ("Latti.ComponentIncludes"), and its
--    mix-in linking ("Latti.MixinLinking"), in the order of the
--    package's component graph.
-- 3. The units the components make ("Latti.Instantiation"): for a unit
--    of one instantiated component, that instance and the instances it
--    needs; otherwise each component, and an indefinite library as
--    itself, type-checked only, and as the instances its includes
--    without holes name.
-- 4. Each unit's build information, and the installed packages the units
--    reach through their dependencies, which must all be in the unit's
--    dependency closure.
--
-- The units are in the order Cabal's Backpack configure gave: by unit
-- id, then topologically, dependencies first.
module Latti.ComponentBuildInfo (
    componentBuildInfos,
    componentIdIn,
) where

import Data.Foldable (toList)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (isNothing)
import qualified Data.Set as Set
import qualified Data.Text as T
import Text.PrettyPrint (Doc, comma, hang, hsep, nest, parens, punctuate, text, vcat, ($$), (<+>))

import Distribution.Backpack (OpenModule (..), OpenUnitId (..), abstractUnitId, openUnitIdFreeHoles)
import Distribution.Backpack.FullUnitId (FullUnitId (..))
import Distribution.Backpack.Id (computeCompatPackageKey, computeComponentId)
import Distribution.Backpack.ModuleShape (ModuleShape (..), shapeInstalledPackage)
import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import qualified Distribution.InstalledPackageInfo as Installed
import Distribution.ModuleName (ModuleName)
import Distribution.Package
import Distribution.PackageDescription (PackageDescription, componentNameStanza, getComponent, libName)
import Distribution.Types.Component (Component (..), componentName)
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Pretty (pretty, prettyShow)
import Distribution.Simple.Compiler (Compiler)
import Distribution.Simple.Flag (pattern Flag, pattern NoFlag)
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Types.AnnotatedId (AnnotatedId (..))
import Distribution.Types.ComponentInclude (ComponentInclude (..), ci_cname, ci_id, ci_pkgid)
import Distribution.Types.ComponentLocalBuildInfo (ComponentLocalBuildInfo (..))
import Distribution.Types.ExposedModule (ExposedModule (..))
import Distribution.Types.ModuleRenaming (ModuleRenaming)
import Distribution.Types.MungedPackageId (MungedPackageId, computeCompatPackageId)
import Distribution.Types.MungedPackageName (MungedPackageName (..))
import Distribution.Utils.Generic (ordNub)
import Distribution.Utils.Graph (IsNode (..))
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.LogProgress (LogProgress, addProgressCtx, dieProgress, warnProgress)
import Distribution.Utils.MapAccum (mapAccumM)

import Latti.ComponentGraph (ComponentGraph, graphComponents)
import Latti.ComponentIncludes (Available, Included (..), extendAvailable, includedName, renderIncludeError, resolveIncludes)
import Latti.Instantiation (Instance (..), Unfilled (..), instances, substModule, substUnitId)
import Latti.MixinLinking (LinkedComponent (..), LinkedMap, extendLinkedMap, linkComponent, linkedComponentId, linkedInstantiation, linkedUnit, renderLinkError)
import qualified Latti.Package.Configure as Model (Validation (..))
import Latti.Unit (Unit, UnitOf (..), unitModel)
import qualified Latti.Unit as Unit

-- | A component's id in a unit: the unit's, for a unit of one component;
-- for a unit that is the package whole, the unit's followed by the
-- component's name, as Backpack's configure makes it from the installed
-- package id cabal-install gives it.
componentIdIn :: Unit -> ComponentName -> ComponentId
componentIdIn unit cname = case unitScope unit of
    Unit.OneComponent _ -> unitComponentId unit
    Unit.WholePackage _ -> computeComponentId False (Flag (prettyShow (unitComponentId unit))) NoFlag (packageId unit) cname Nothing

-- | The build information of each unit a unit's components make, and the
-- installed packages they reach. It fails where Cabal's Backpack
-- configure would: an include that is not available, a component that
-- does not link, a unit its dependency closure lacks.
componentBuildInfos ::
    Compiler ->
    Unit ->
    -- | The package description the components are read from.
    PackageDescription ->
    -- | The components, from the unit's model ("Latti.ComponentGraph").
    ComponentGraph ->
    -- | The records of the libraries the unit depends on.
    [InstalledPackageInfo] ->
    -- | The unit's dependency closure.
    InstalledPackageIndex ->
    LogProgress ([ComponentLocalBuildInfo], InstalledPackageIndex)
componentBuildInfos compiler unit pkgDescr graph deps index = do
    included <- fmap snd (mapAccumM include available [getComponent pkgDescr cname | (cname, _) <- graphComponents graph])
    linked <- fmap snd (mapAccumM link shapes included)
    ready <- either dieProgress return (readyUnits index (Unit.backpackInstantiation (unitBackpack unit)) linked)
    reached <- closure ready
    warnInconsistencies reached
    return (map (buildInfo compiler ready) ready, reached)
  where
    pkgid = packageId unit

    -- Every component of a unit of one component is one an
    -- instantiation of the unit applies to.
    oneComponent = case unitScope unit of
        Unit.OneComponent _ -> True
        Unit.WholePackage _ -> False

    available :: Available
    available =
        Map.fromListWith
            Map.union
            [ (packageName ipi, Map.singleton cname (AnnotatedId{ann_id = Installed.installedComponentId ipi, ann_pid = packageId ipi, ann_cname = cname}))
            | ipi <- deps
            , let cname = CLibName (Installed.sourceLibName ipi)
            ]

    include avail component =
        case resolveIncludes (unitModel unit) pkgid (componentIdIn unit (componentName component)) avail avail component of
            Model.Success i ->
                let i' = i{includedPublic = includedPublic i || oneComponent}
                 in return (extendAvailable i' avail, i')
            Model.Failure errors -> dieProgress (vcat [text (T.unpack (renderIncludeError e)) | e <- toList errors])

    shapes :: LinkedMap
    shapes =
        Map.fromList
            [ (Installed.installedComponentId ipi, (IndefFullUnitId (Installed.installedComponentId ipi) (Map.fromList (Installed.instantiatedWith ipi)), shapeInstalledPackage ipi))
            | ipi <- deps
            ]

    expand d = case PackageIndex.lookupUnitId index (unDefUnitId d) of
        Just ipi -> FullUnitId (Installed.installedComponentId ipi) (Map.fromList (Installed.instantiatedWith ipi))
        Nothing -> error ("componentBuildInfos: no record of " ++ prettyShow d)

    link linkedSoFar i =
        addProgressCtx (text "In the stanza" <+> text (componentNameStanza (includedName i))) $
            case linkComponent expand pkgid linkedSoFar i of
                Model.Success l -> return (extendLinkedMap l linkedSoFar, l)
                Model.Failure errors -> dieProgress (vcat [text (T.unpack l) | e <- toList errors, l <- T.lines (renderLinkError e)])

    -- The installed packages the units reach, each of them with every
    -- unit it depends on.
    closure :: [Ready] -> LogProgress InstalledPackageIndex
    closure ready = case broken of
        [] -> return (PackageIndex.fromList [ipi | Left ipi <- Map.elems reachedNodes])
        _ ->
            dieProgress $
                text "The following packages are broken because other"
                    <+> text "packages they depend on are missing. These broken"
                    <+> text "packages must be rebuilt before they can be used."
                    $$ nest
                        2
                        ( vcat
                            [ hang
                                (text (either (const "installed package") (const "planned package") node) <+> pretty (either packageId readyPackageId node))
                                4
                                (text "is broken due to missing package" <+> hsep (punctuate comma (map pretty missing)))
                            | (node, missing) <- broken
                            ]
                        )
      where
        nodes :: Map UnitId (Either InstalledPackageInfo Ready)
        nodes = Map.union (Map.fromList [(readyUnitId r, Right r) | r <- ready]) (Map.fromList [(Installed.installedUnitId ipi, Left ipi) | ipi <- PackageIndex.allPackages index])
        neighbours = either Installed.depends nodeNeighbors
        reachedNodes = go Map.empty (map readyUnitId ready)
          where
            go seen [] = seen
            go seen (k : ks)
                | Map.member k seen = go seen ks
                | Just node <- Map.lookup k nodes = go (Map.insert k node seen) (neighbours node ++ ks)
                | otherwise = go seen ks
        broken =
            [ (node, missing)
            | node <- Map.elems reachedNodes
            , let missing = filter (isNothing . (`Map.lookup` nodes)) (neighbours node)
            , not (null missing)
            ]

    -- Two versions of one package among what the units reach.
    warnInconsistencies reached =
        case PackageIndex.dependencyInconsistencies (PackageIndex.insert top reached) of
            [] -> return ()
            inconsistencies ->
                warnProgress $
                    hang
                        ( text "This package indirectly depends on multiple versions of the same"
                            <+> text "package. This is very likely to cause a compile failure."
                        )
                        2
                        ( vcat
                            [ text "package"
                                <+> pretty (packageName user)
                                <+> parens (pretty (Installed.installedUnitId user))
                                <+> text "requires"
                                <+> pretty inst
                            | (_, insts) <- inconsistencies
                            , (inst, users) <- insts
                            , user <- users
                            ]
                        )
      where
        -- The package itself, depending on what the unit depends on.
        top =
            Installed.emptyInstalledPackageInfo
                { Installed.installedUnitId = mkLegacyUnitId pkgid
                , Installed.sourcePackageId = pkgid
                , Installed.depends = map Installed.installedUnitId deps
                }

--------------------------------------------------------------------------------
-- The units

-- | A unit the components make.
data Ready = Ready
    { readyId :: AnnotatedId UnitId
    , readyOpenUnit :: OpenUnitId
    -- ^ The unit as linking names it: the instance's definite unit, or an
    -- indefinite library's unit with its holes, which is what its own
    -- modules are exported from.
    , readyLinked :: LinkedComponent
    , readyTools :: [AnnotatedId UnitId]
    , readyForm :: Form
    }

data Form
    = -- | A library with requirements, type-checked only.
      Indefinite
        { indefRequires :: [ModuleName]
        , indefProvides :: Map ModuleName OpenModule
        , indefIncludes :: [ComponentInclude OpenUnitId ModuleRenaming]
        }
    | -- | A component with its requirements filled, if it has any.
      Definite
        { defWith :: [(ModuleName, Module)]
        , defWithDepends :: [(UnitId, MungedPackageId)]
        -- ^ The units of the modules filling its requirements.
        , defProvides :: Map ModuleName Module
        , defIncludes :: [ComponentInclude DefUnitId ModuleRenaming]
        }

readyUnitId :: Ready -> UnitId
readyUnitId = ann_id . readyId

readyPackageId :: Ready -> PackageId
readyPackageId = ann_pid . readyId

readyComponentId :: Ready -> ComponentId
readyComponentId = linkedComponentId . readyLinked

-- | The units it depends on, as its registration record has them.
readyDepends :: Ready -> [(UnitId, MungedPackageId)]
readyDepends r = ordNub $ case readyForm r of
    Indefinite{indefIncludes} -> [(abstractUnitId (ci_id ci), includeMungedId ci) | ci <- indefIncludes]
    Definite{defIncludes, defWithDepends} -> [(unDefUnitId (ci_id ci), includeMungedId ci) | ci <- defIncludes] ++ defWithDepends
  where
    -- An include is of a library ("Latti.ComponentIncludes").
    includeMungedId :: ComponentInclude id rn -> MungedPackageId
    includeMungedId ci = case ci_cname ci of
        CLibName name -> computeCompatPackageId (ci_pkgid ci) name
        cname -> error ("componentBuildInfos: " ++ prettyShow (readyComponentId r) ++ " includes " ++ prettyShow cname ++ ", which is not a library")

instance IsNode Ready where
    type Key Ready = UnitId
    nodeKey = readyUnitId
    nodeNeighbors r =
        -- An instance is built after its component is type-checked.
        [newSimpleUnitId (readyComponentId r) | Definite{defWith = _ : _} <- [readyForm r]]
            ++ ordNub (map fst (readyDepends r))
            ++ map ann_id (readyTools r)

-- | The units the linked components make, dependencies first.
readyUnits :: InstalledPackageIndex -> Map ModuleName Module -> [LinkedComponent] -> Either Doc [Ready]
readyUnits index subst linked = do
    reached <- either unfilled Right reachedE
    definites <- sequence [fmap ((,) uid) (definite uid i lc) | (uid, i) <- Map.toList reached, Just lc <- [Map.lookup (instanceComponent i) byId]]
    indefinites <- sequence [fmap ((,) (newSimpleUnitId (linkedComponentId lc))) (indefinite lc) | lc <- typeChecked]
    return (Graph.revTopSort (Graph.fromDistinctList (Map.elems (Map.union (Map.fromList definites) (Map.fromList indefinites)))))
  where
    byId = Map.fromList [(linkedComponentId lc, lc) | lc <- linked]

    instantiated = not (Map.null subst)

    -- The unit's instance, when the unit is one instantiated library;
    -- otherwise every component, and the includes without holes and the
    -- tools of an indefinite library.
    (roots, typeChecked) = case filter linkedPublic linked of
        [lc] | instantiated -> ([IndefFullUnitId (linkedComponentId lc) (fmap open subst)], [])
        _ ->
            ( concat
                [ if null (linkedInstantiation lc)
                    then [IndefFullUnitId (linkedComponentId lc) Map.empty]
                    else [u | u <- map ci_id (linkedLibraries lc), Set.null (openUnitIdFreeHoles u)] ++ map ann_id (linkedTools lc)
                | lc <- linked
                ]
            , [lc | lc <- linked, not (null (linkedInstantiation lc))]
            )

    open (Module u m) = OpenModule (DefiniteUnitId u) m

    needs cid = case Map.lookup cid byId of
        Just lc ->
            [u | OpenModule u _ <- Map.elems (modShapeProvides (linkedShape lc))]
                ++ map ci_id (linkedLibraries lc)
                ++ map ann_id (linkedTools lc)
        Nothing -> []

    unfilled (Unfilled m) = Left (text "The requirement" <+> pretty m <+> text "is not filled.")

    substituted :: Map ModuleName Module -> OpenUnitId -> Either Doc DefUnitId
    substituted insts u = either unfilled Right (substUnitId insts u)

    definite :: UnitId -> Instance -> LinkedComponent -> Either Doc Ready
    definite uid (Instance _ insts) lc = do
        provides <- either unfilled Right (traverse (substModule insts) (modShapeProvides (linkedShape lc)))
        -- A signature library is left out: it is not needed to build.
        includes <- traverse (\ci -> (\u -> ci{ci_ann_id = (ci_ann_id ci){ann_id = u}}) <$> substituted insts (ci_id ci)) (linkedLibraries lc)
        tools <- traverse (\aid -> (\u -> aid{ann_id = unDefUnitId u}) <$> substituted insts (ann_id aid)) (linkedTools lc)
        withDepends <- traverse (\(Module u _) -> (,) (unDefUnitId u) <$> fillerMungedId (unDefUnitId u)) (Map.elems insts)
        return
            Ready
                { readyId = (linkedId lc){ann_id = uid}
                , readyOpenUnit = DefiniteUnitId (unsafeMkDefUnitId uid)
                , readyLinked = lc
                , readyTools = tools
                , readyForm =
                    Definite
                        { defWith = Map.toList insts
                        , defWithDepends = withDepends
                        , defProvides = provides
                        , defIncludes = includes
                        }
                }

    -- An indefinite library; an include of it without holes is the
    -- instance it names (Cabal issue #5634).
    indefinite :: LinkedComponent -> Either Doc Ready
    indefinite lc = do
        includes <-
            traverse
                ( \ci ->
                    if Set.null (openUnitIdFreeHoles (ci_id ci))
                        then (\u -> ci{ci_ann_id = (ci_ann_id ci){ann_id = DefiniteUnitId u}}) <$> substituted Map.empty (ci_id ci)
                        else return ci
                )
                (linkedLibraries lc)
        tools <- traverse (\aid -> (\u -> aid{ann_id = unDefUnitId u}) <$> substituted Map.empty (ann_id aid)) (linkedTools lc)
        return
            Ready
                { readyId = (linkedId lc){ann_id = newSimpleUnitId (linkedComponentId lc)}
                , readyOpenUnit = linkedUnit lc
                , readyLinked = lc
                , readyTools = tools
                , readyForm =
                    Indefinite
                        { indefRequires = map fst (linkedInstantiation lc)
                        , indefProvides = modShapeProvides (linkedShape lc)
                        , indefIncludes = includes ++ linkedSignatures lc
                        }
                }

    -- The package of a unit that fills a requirement: an installed one,
    -- or one of these components'.
    fillerMungedId :: UnitId -> Either Doc MungedPackageId
    fillerMungedId u
        | Just ipi <- PackageIndex.lookupUnitId index u = Right (mungedId ipi)
        | Just (Instance cid _) <- Map.lookup u reachedInstances
        , Just lc <- Map.lookup cid byId
        , CLib lib <- linkedComponent lc =
            Right (computeCompatPackageId (ann_pid (linkedId lc)) (libName lib))
        | otherwise = Left (text "The unit" <+> pretty u <+> text "fills a requirement, but is not in the unit's dependency closure.")

    reachedE = instances needs roots
    reachedInstances = either (const Map.empty) id reachedE

--------------------------------------------------------------------------------
-- The build information

buildInfo :: Compiler -> [Ready] -> Ready -> ComponentLocalBuildInfo
buildInfo compiler ready r = case linkedComponent (readyLinked r) of
    CLib lib ->
        let compatName = MungedPackageName (pkgName (readyPackageId r)) (libName lib)
         in LibComponentLocalBuildInfo
                { componentPackageDeps = readyDepends r
                , componentUnitId = uid
                , componentComponentId = cid
                , componentInstantiatedWith = instantiatedWith
                , componentIsIndefinite_ = case readyForm r of
                    Indefinite{} -> True
                    Definite{} -> False
                , componentLocalName = cname
                , componentInternalDeps = internalDeps
                , componentExeDeps = exeDeps
                , componentIncludes = includes
                , componentExposedModules = exports
                , componentIsPublic = linkedPublic (readyLinked r)
                , componentCompatPackageKey = computeCompatPackageKey compiler compatName (pkgVersion (readyPackageId r)) uid
                , componentCompatPackageName = compatName
                }
    CFLib _ ->
        FLibComponentLocalBuildInfo
            { componentUnitId = uid
            , componentComponentId = cid
            , componentLocalName = cname
            , componentPackageDeps = readyDepends r
            , componentExeDeps = exeDeps
            , componentInternalDeps = internalDeps
            , componentIncludes = includes
            }
    CExe _ ->
        ExeComponentLocalBuildInfo
            { componentUnitId = uid
            , componentComponentId = cid
            , componentLocalName = cname
            , componentPackageDeps = readyDepends r
            , componentExeDeps = exeDeps
            , componentInternalDeps = internalDeps
            , componentIncludes = includes
            }
    CTest _ ->
        TestComponentLocalBuildInfo
            { componentUnitId = uid
            , componentComponentId = cid
            , componentLocalName = cname
            , componentPackageDeps = readyDepends r
            , componentExeDeps = exeDeps
            , componentInternalDeps = internalDeps
            , componentIncludes = includes
            }
    CBench _ ->
        BenchComponentLocalBuildInfo
            { componentUnitId = uid
            , componentComponentId = cid
            , componentLocalName = cname
            , componentPackageDeps = readyDepends r
            , componentExeDeps = exeDeps
            , componentInternalDeps = internalDeps
            , componentIncludes = includes
            }
  where
    uid = readyUnitId r
    cid = readyComponentId r
    cname = componentName (linkedComponent (readyLinked r))
    exeDeps = map ann_id (readyTools r)
    internal = Set.fromList (map readyUnitId ready)
    internalDeps = filter (`Set.member` internal) (nodeNeighbors r)

    includes = case readyForm r of
        Indefinite{indefIncludes} -> [(ci_id ci, ci_renaming ci) | ci <- indefIncludes]
        Definite{defIncludes} -> [(DefiniteUnitId (ci_id ci), ci_renaming ci) | ci <- defIncludes]

    instantiatedWith = case readyForm r of
        Indefinite{indefRequires} -> [(m, OpenModuleVar m) | m <- indefRequires]
        Definite{defWith} -> [(m, OpenModule (DefiniteUnitId u) m') | (m, Module u m') <- defWith]

    -- A module the library defines is exported as itself; any other is
    -- a re-export of the module it is.
    exports = case readyForm r of
        Indefinite{indefProvides} ->
            [ ExposedModule name (if m == OpenModule (readyOpenUnit r) name then Nothing else Just m)
            | (name, m) <- Map.toList indefProvides
            ]
        Definite{defProvides} ->
            [ ExposedModule name (if u == unsafeMkDefUnitId uid && m == name then Nothing else Just (OpenModule (DefiniteUnitId u) m))
            | (name, Module u m) <- Map.toList defProvides
            ]
