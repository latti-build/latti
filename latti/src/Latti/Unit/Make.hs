{-# LANGUAGE NamedFieldPuns #-}

-- | The configured target graph (DESIGN.md §8), made from the resolved
-- plan: every package's units, and their edges.
--
-- The packages are taken in dependency order, so that a package's
-- dependencies have their units when its own are made. A package's units
-- are made from what the resolution decided for it (its flags, its
-- optional stanzas, the packages each of its components depends on), its
-- model configured for those flags, the project configuration applied to
-- it ("Latti.Unit.Profile"), and its dependencies' units:
--
-- 1. its components are ordered by their dependencies on each other
--    ("Latti.ComponentGraph");
-- 2. each one, in that order, is one unit: what it includes, resolved
--    against its dependencies' units and the components of its package
--    made before it ("Latti.ComponentIncludes"); its id, a hash of the
--    layers above and of its dependencies' ids ("Latti.UnitId"); and its
--    mix-in linking ("Latti.MixinLinking");
-- 3. or, for a package that cannot be built component by component (a
--    Custom or Hooks package, or one older than @cabal-version: 1.8@),
--    the package whole is one unit, whose dependencies are its
--    components', and its Setup executable's.
--
-- Then the units of Backpack instances are made ('instantiate'): every
-- instance of an indefinite unit the others need ("Latti.Instantiation").
module Latti.Unit.Make (
    makeUnits,
    renderUnitPlan,
) where

import Control.Monad (when)
import Data.Foldable (toList)
import qualified Data.List.NonEmpty as NE
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe)
import Data.Set (Set)
import qualified Data.Set as Set
import qualified Data.Text as T
import Data.Traversable (for)
import Text.PrettyPrint (colon, comma, fsep, hang, hsep, parens, punctuate, quotes, text, vcat, ($$), (<+>))
import qualified Text.PrettyPrint as Disp

import Distribution.Backpack (OpenModule (..), OpenUnitId (..), abstractUnitId, openUnitIdFreeHoles)
import Distribution.Backpack.FullUnitId (FullUnitId (..))
import Distribution.Backpack.ModuleShape (ModuleShape (..), emptyModuleShape, shapeInstalledPackage)
import Distribution.CabalSpecVersion (CabalSpecVersion (CabalSpecV1_8), cabalSpecFromVersionDigits)
import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.Package (
    ComponentId,
    Module (..),
    Package (..),
    PackageId,
    PackageName,
    UnitId,
    newSimpleUnitId,
    packageName,
    pkgName,
    unDefUnitId,
 )
import qualified Distribution.PackageDescription as PD
import Distribution.Types.Component (Component, componentName)
import Distribution.Pretty (pretty, prettyShow)
import Distribution.Simple.Compiler (Compiler, compilerAbiTag, compilerId)
import qualified Distribution.Simple.LocalBuildInfo as Cabal
import Distribution.Simple.Program (ProgramDb)
import Distribution.Simple.Utils (ordNub, ordNubBy)
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.Solver.Types.InstSolverPackage (InstSolverPackage (..))
import Distribution.Solver.Types.OptionalStanza (OptionalStanzaMap, enableStanzas, optStanzaKeysFilteredByValue)
import Distribution.Solver.Types.SolverId (SolverId)
import Distribution.Solver.Types.SolverPackage (SolverPackage (..))
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))
import Distribution.System (Platform)
import Distribution.Types.AnnotatedId (AnnotatedId (..))
import Distribution.Types.ComponentInclude (ComponentInclude (..), ci_id)
import Distribution.Types.ComponentName (ComponentName (..), componentNameStanza)
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.PkgconfigName (PkgconfigName)
import Distribution.Types.UnqualComponentName (mkUnqualComponentName)
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.LogProgress (LogProgress, addProgressCtx, dieProgress, infoProgress)
import Distribution.Utils.MapAccum (mapAccumM)
import Distribution.Version (Version)

import Distribution.Client.HashValue (HashValue)
import Distribution.Client.InstallPlan (GenericPlanPackage (..))
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectConfig (PackageConfig, ProjectConfigShared (..))
import Distribution.Client.ProjectPlanning.SetupPolicy (
    NonSetupLibDepSolverPlanPackage (..),
    packageSetupScriptSpecVersion,
    packageSetupScriptStyle,
 )
import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..), SetupScriptStyle (..))
import Distribution.Client.SolverInstallPlan (SolverInstallPlan)
import qualified Distribution.Client.SolverInstallPlan as SolverInstallPlan
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..), HasConfiguredId (..), annotatedIdToConfiguredId)
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.PackageSpecifier (PackageSpecifier (..))
import Distribution.Simple.Setup (fromFlagOrDefault)

import Latti.ComponentGraph (ComponentGraph, graphComponents, needingLibrary, packageComponentGraph, renderComponentCycle, renderComponentGraph)
import Latti.ComponentIncludes (Available, Included (..), extendAvailable, renderIncludeError, renderIncluded, resolveIncludes)
import Latti.Instantiation (Instance (..), Unfilled (..), instances, substUnitId)
import Latti.MixinLinking (LinkedComponent (..), LinkedMap, extendLinkedMap, linkComponent, linkedComponentId, linkedInstantiation, linkedUnit, renderLinkError, renderLinked)
import qualified Latti.Package as Model
import qualified Latti.Package.Configure as Model (Validation (..))
import Latti.Package.Solver (cabalFlagName)
import Latti.PackageDescription (Configured (configuredComponent), ConfiguredPackage (..), cabalSpecVersion, configuredPkgconfigDepends, environmentFor, renderConfigureError, renderPackagePath, requiredPrograms, toPackageDescription)
import qualified Latti.PackageDescription as Model (configurePackage)
import Latti.Unit (Backpack (..), Parts (..), Profile (..), Scope (..), Targets (..), Unit (..), UnitPlan, setTargets)
import Latti.Unit.Model (componentsWith, packagePath)
import qualified Latti.Unit.Model as Model (text)
import Latti.Unit.Profile (Layers (..), PackageProfile (..), Ways, isWorkspacePackage, libraryWays, packageProfile, stanzasRequested)
import Latti.UnitId (UnitIdInputs (..), hashedComponentId)

-- | A node of the plan as the units are made: a unit, or a package
-- installed with the compiler.
type Node = GenericPlanPackage IPI.InstalledPackageInfo Unit

-- | The configured target graph of a resolved plan.
makeUnits ::
    Platform ->
    Compiler ->
    -- | The compiler's programs, configured.
    ProgramDb ->
    SolverInstallPlan ->
    -- | The workspace packages.
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    -- | The hash of each repository tarball.
    Map PackageId HashValue ->
    ProjectConfigShared ->
    -- | The package options for every package, for the workspace
    -- packages, and per package.
    PackageConfig ->
    PackageConfig ->
    Map PackageName PackageConfig ->
    LogProgress UnitPlan
makeUnits platform compiler programs solverPlan workspace hashes shared everyPackage workspaceLayer named = do
    plan <- InstallPlan.fromSolverInstallPlanWithProgress (packageUnits ctx) solverPlan
    either (dieProgress . text) return (instantiate plan)
  where
    ctx = context platform compiler programs solverPlan workspace hashes shared everyPackage workspaceLayer named

--------------------------------------------------------------------------------
-- What every package shares

-- | What making a package's units needs that is the same for every
-- package of the plan.
data Context = Context
    { ctxShared :: ElaboratedSharedConfig
    , ctxPrograms :: ProgramDb
    , ctxSourceHashes :: Map PackageId HashValue
    , ctxPerComponent :: Bool
    -- ^ Packages may be built component by component; nothing in latti
    -- turns it off.
    , ctxLayers :: Layers
    , ctxWays :: Ways
    , ctxLibraryGraph :: Graph.Graph NonSetupLibDepSolverPlanPackage
    -- ^ The plan over library dependencies, for the Cabal a Setup
    -- executable is compiled against.
    , ctxInstalled :: Map UnitId FullUnitId
    -- ^ The definite units installed with the compiler, which linking
    -- may meet in a dependency's instantiation.
    }

context ::
    Platform ->
    Compiler ->
    ProgramDb ->
    SolverInstallPlan ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    Map PackageId HashValue ->
    ProjectConfigShared ->
    PackageConfig ->
    PackageConfig ->
    Map PackageName PackageConfig ->
    Context
context platform compiler programs solverPlan workspace hashes shared everyPackage workspaceLayer named =
    Context
        { ctxShared = ElaboratedSharedConfig{pkgConfigPlatform = platform, pkgConfigCompiler = compiler}
        , ctxPrograms = programs
        , ctxSourceHashes = hashes
        , ctxPerComponent = fromFlagOrDefault True (projectConfigPerComponent shared)
        , ctxLayers = layers
        , ctxWays = libraryWays compiler layers closed
        , ctxLibraryGraph = libraryGraph
        , ctxInstalled =
            Map.fromList
                [ (IPI.installedUnitId ipi, FullUnitId (IPI.installedComponentId ipi) (Map.fromList (IPI.instantiatedWith ipi)))
                | SolverInstallPlan.PreExisting inst <- packages
                , let ipi = instSolverPkgIPI inst
                , not (IPI.indefinite ipi)
                ]
        }
  where
    packages = SolverInstallPlan.toList solverPlan

    layers =
        Layers
            { allPackagesOptions = everyPackage
            , workspaceOptions = workspaceLayer
            , namedOptions = named
            , workspacePackages = Set.fromList [packageId p | SpecificSourcePackage p <- workspace, LocalUnpackedPackage _ <- [srcpkgSource p]]
            }

    libraryGraph = Graph.fromDistinctList (map NonSetupLibDepSolverPlanPackage packages)

    closed property =
        Set.fromList . maybe [] (map packageId) $
            Graph.closure libraryGraph [Graph.nodeKey p | p <- packages, property (packageId p)]

--------------------------------------------------------------------------------
-- A package

-- | What the units of one package share: what the resolution decided
-- for it, its model configured, and its profile.
data PackageLayer = PackageLayer
    { layerSolved :: SolverPackage PackageLocation
    , layerModel :: Model.Package
    , layerConfigured :: ConfiguredPackage
    , layerDescription :: PD.PackageDescription
    -- ^ 'layerConfigured' as Cabal's description, every component in it.
    , layerWorkspace :: Bool
    , layerSourceHash :: Maybe HashValue
    -- ^ The hash of its tarball, from a repository.
    , layerProfile :: PackageProfile
    , layerStanzasRequested :: OptionalStanzaMap (Maybe Bool)
    , layerSetupStyle :: SetupScriptStyle
    , layerCabalVersion :: Version
    -- ^ The Cabal whose command line its Setup phases speak.
    }

layerPackageId :: PackageLayer -> PackageId
layerPackageId = packageId . solverPkgSource . layerSolved

-- | The nodes of one package of the resolved plan. The packages are
-- taken in dependency order, so the nodes of each of its dependencies
-- are known.
packageUnits :: Context -> (SolverId -> [Node]) -> SolverInstallPlan.SolverPlanPackage -> LogProgress [Node]
packageUnits _ _ (SolverInstallPlan.PreExisting inst) = return [PreExisting (instSolverPkgIPI inst)]
packageUnits ctx nodesOf (SolverInstallPlan.Configured spkg) =
    addProgressCtx (text "In the package" <+> quotes (pretty (packageId spkg))) $
        map Configured <$> sourceUnits ctx nodesOf spkg

-- | A package's units: one per component, or the package whole.
sourceUnits :: Context -> (SolverId -> [Node]) -> SolverPackage PackageLocation -> LogProgress [Unit]
sourceUnits ctx nodesOf spkg = do
    configured <- configureModel ctx spkg
    let layer = packageLayer ctx spkg configured
        pkgid = layerPackageId layer
    case packageComponentGraph (enableStanzas (solverPkgStanzas spkg)) configured of
        Left cyclic -> dieProgress (text (T.unpack (renderComponentCycle pkgid cyclic)))
        Right g -> do
            infoProgress $
                hang
                    (text "Component graph for" <+> pretty pkgid Disp.<> colon)
                    4
                    (vcat (map (text . T.unpack) (renderComponentGraph g)))
            (_, comps) <-
                mapAccumM
                    (componentUnit ctx nodesOf layer)
                    (Map.empty, Map.empty)
                    [PD.getComponent (layerDescription layer) cname | (cname, _) <- graphComponents g]
            case NE.nonEmpty (notPerComponentReasons ctx (layerModel layer) g) of
                Nothing -> do
                    profileWarnings (layerProfile layer)
                    return (map madeUnit comps)
                Just reasons -> do
                    -- A sublibrary is built only as a unit of its own.
                    when (any (isSublibrary . madeName) comps) . dieProgress $
                        text "Internal libraries only supported with per-component builds."
                            $$ text "Per-component builds were disabled because"
                                <+> fsep (punctuate comma (map (text . whyNotPerComponent) (toList reasons)))
                    profileWarnings (layerProfile layer)
                    return [wholePackageUnit ctx nodesOf layer g comps]
  where
    isSublibrary (CLibName (LSubLibName _)) = True
    isSublibrary _ = False

-- | The package's model configured for the flags the resolution gave
-- it, the plan's platform and its compiler (DESIGN.md §2): every
-- component, buildable or not.
configureModel :: Context -> SolverPackage PackageLocation -> LogProgress ConfiguredPackage
configureModel ctx spkg =
    case Model.configurePackage env (srcpkgModel (solverPkgSource spkg)) of
        Model.Success configured -> return configured
        Model.Failure errs ->
            dieProgress $
                hang
                    (text "The package cannot be configured for this platform and compiler:")
                    4
                    (vcat (map (text . renderConfigureError) (toList errs)))
  where
    env =
        environmentFor
            (pkgConfigPlatform (ctxShared ctx))
            (compilerId (pkgConfigCompiler (ctxShared ctx)))
            (solverPkgFlags spkg)
            (srcpkgModel (solverPkgSource spkg))

packageLayer :: Context -> SolverPackage PackageLocation -> ConfiguredPackage -> PackageLayer
packageLayer ctx spkg configured =
    PackageLayer
        { layerSolved = spkg
        , layerModel = srcpkgModel (solverPkgSource spkg)
        , layerConfigured = configured
        , layerDescription = description
        , layerWorkspace = isWorkspacePackage (ctxLayers ctx) pkgid
        , layerSourceHash = Map.lookup pkgid (ctxSourceHashes ctx)
        , layerStanzasRequested = stanzasRequested (ctxLayers ctx) pkgid (srcpkgModel (solverPkgSource spkg))
        , layerProfile =
            packageProfile
                (pkgConfigCompiler (ctxShared ctx))
                (ctxPrograms ctx)
                (ctxLayers ctx)
                (ctxWays ctx)
                pkgid
                description
        , layerSetupStyle = style
        , layerCabalVersion = packageSetupScriptSpecVersion style description (ctxLibraryGraph ctx) (solverPkgLibDeps spkg)
        }
  where
    pkgid = packageId spkg
    description = toPackageDescription configured
    style = packageSetupScriptStyle description

--------------------------------------------------------------------------------
-- A component

-- | A component's unit, and what a unit of its whole package takes from
-- it.
data Made = Made
    { madeUnit :: Unit
    , madeName :: ComponentName
    , madeLibraries :: [ConfiguredId]
    , madeTools :: [ConfiguredId]
    , madePkgconfig :: [PkgconfigName]
    , madeShape :: ModuleShape
    }

-- | The unit of one component, from the components of its package made
-- before it, as they are available to it and as they are linked.
componentUnit ::
    Context ->
    (SolverId -> [Node]) ->
    PackageLayer ->
    (Available, LinkedMap) ->
    Component ->
    LogProgress ((Available, LinkedMap), Made)
componentUnit ctx nodesOf layer (available, linkedSoFar) comp =
    addProgressCtx (text "In the stanza" <+> quotes (text (componentNameStanza cname))) $ do
        -- What it includes; its id is known only once these are.
        included0 <-
            case resolveIncludes
                (layerConfigured layer)
                pkgid
                (error "Latti.Unit.Make.componentUnit: the component's id is not known yet")
                (Map.unionWith Map.union (availableIn libraryNodes) available)
                (Map.unionWith Map.union (availableIn toolNodes) available)
                comp of
                Model.Success included -> return included
                Model.Failure errors -> dieProgress (vcat [text (T.unpack (renderIncludeError e)) | e <- toList errors])
        let libraries = ordNub (map (annotatedIdToConfiguredId . ci_ann_id) (includedLibraries included0))
            tools = map annotatedIdToConfiguredId (includedTools included0)
            cid =
                hashedComponentId
                    ( unitIdInputs
                        ctx
                        layer
                        (Just cname)
                        (Set.fromList pkgconfig)
                        (Set.fromList (map confInstId (libraries ++ tools)))
                    )
            included = included0{includedId = fmap (const cid) (includedId included0)}
        infoProgress $ vcat (map (text . T.unpack) (renderIncluded included))

        linked <-
            case linkComponent installedUnit pkgid (Map.union (Map.fromList (map shapeOf linkedNodes)) linkedSoFar) included of
                Model.Success l -> return l
                Model.Failure errors -> dieProgress (vcat [text (T.unpack l) | e <- toList errors, l <- T.lines (renderLinkError e)])
        infoProgress $ vcat (map (text . T.unpack) (renderLinked linked))

        -- An indefinite unit as linking left it; its instances are made
        -- once every unit is ('instantiate').
        let backpack =
                Backpack
                    { backpackInstantiation = Map.empty
                    , backpackRequirements = Map.fromList (linkedInstantiation linked)
                    , backpackIncludes = ordNub (map ci_id (linkedLibraries linked))
                    , backpackOrder = ordNub (map (abstractUnitId . ci_id) (linkedLibraries linked ++ linkedSignatures linked))
                    , backpackShape = linkedShape linked
                    }
            unit =
                withOrder
                    (backpackOrder backpack)
                    (packageUnit layer (abstractUnitId (linkedUnit linked)) (linkedComponentId linked) (OneComponent cname) backpack)
                        { unitLibraries = libraries
                        , unitTools = map confInstId tools
                        }
        return
            ( (extendAvailable included available, extendLinkedMap linked linkedSoFar)
            , Made
                { madeUnit = settled unit
                , madeName = cname
                , madeLibraries = libraries
                , madeTools = tools
                , madePkgconfig = pkgconfig
                , madeShape = linkedShape linked
                }
            )
  where
    pkgid = layerPackageId layer
    cname = componentName comp
    solverName = CD.componentNameToComponent cname
    SolverPackage{solverPkgLibDeps, solverPkgExeDeps} = layerSolved layer

    libraryIds = CD.select (== solverName) solverPkgLibDeps
    toolIds = CD.select (== solverName) solverPkgExeDeps

    libraryNodes = concatMap nodesOf libraryIds
    -- A package's library dependencies are tools too, as cabal-install
    -- has them (its issue #5412), at the version the tools name when
    -- they name one.
    toolNodes = concatMap nodesOf (ordNubBy (pkgName . packageId) (toolIds ++ libraryIds))
    linkedNodes = libraryNodes ++ concatMap nodesOf toolIds

    pkgconfig = configuredPkgconfigDepends (layerConfigured layer) cname

    installedUnit uid = case Map.lookup (unDefUnitId uid) (ctxInstalled ctx) of
        Just full -> full
        Nothing -> error ("Latti.Unit.Make: no installed unit " ++ prettyShow uid)

--------------------------------------------------------------------------------
-- A package whole

-- | Why a package cannot be built component by component; it can if
-- there is no reason.
data NotPerComponentReason
    = CustomBuildType
    | HooksBuildType
    | -- | Its @cabal-version@ is below 1.8, whose dependencies are the
      -- package's, not each component's (cabal issue #4121).
      OldCabalSpecVersion
    | -- | It has no buildable component, and would vanish.
      NoBuildableComponents
    | DisabledPerComponent

whyNotPerComponent :: NotPerComponentReason -> String
whyNotPerComponent r = case r of
    CustomBuildType -> "build-type is Custom"
    HooksBuildType -> "build-type is Hooks"
    OldCabalSpecVersion -> "cabal-version is less than 1.8"
    NoBuildableComponents -> "there are no buildable components"
    DisabledPerComponent -> "you passed --disable-per-component"

notPerComponentReasons :: Context -> Model.Package -> ComponentGraph -> [NotPerComponentReason]
notPerComponentReasons ctx model g =
    buildType
        ++ [OldCabalSpecVersion | cabalSpecFromVersionDigits digits < Just CabalSpecV1_8]
        ++ [NoBuildableComponents | null (graphComponents g)]
        ++ [DisabledPerComponent | not (ctxPerComponent ctx)]
  where
    -- A Configure package builds in-library, per component, like a
    -- Simple one (DESIGN.md §3). The units of its main library and its
    -- executables each run the configure script first, where §3 runs it
    -- once per package (latti/README.md).
    buildType = case Model.packageBuildType model of
        Model.Simple -> []
        Model.Configure -> []
        Model.Custom -> [CustomBuildType]
        Model.Hooks -> [HooksBuildType]
        Model.Make -> error "build-type: Make is no longer supported"
    -- Read as cabal reads the digits, which takes @cabal-version: >= 1.7@
    -- for 1.8.
    Model.SpecVersion digits = Model.packageSpecVersion model

-- | The unit of a package built whole, from the units its components
-- would have been: their dependencies, but those on the package itself,
-- and its Setup executable's. Its id is a hash of these.
wholePackageUnit :: Context -> (SolverId -> [Node]) -> PackageLayer -> ComponentGraph -> [Made] -> Unit
wholePackageUnit ctx nodesOf layer g comps =
    settled (packageUnit layer (newSimpleUnitId cid) cid (WholePackage parts) backpack)
  where
    pkgid = layerPackageId layer

    -- The Setup executable of a Custom or Hooks package is compiled
    -- against the main libraries of its setup dependencies.
    setupLibraries
        | Model.packageBuildType (layerModel layer) `elem` [Model.Custom, Model.Hooks] =
            Just
                [ configuredId node
                | sid <- CD.setupDeps (solverPkgLibDeps (layerSolved layer))
                , node <- nodesOf sid
                , mainLibrary node
                ]
        | otherwise = Nothing

    -- The dependencies on the package's own components are no units.
    external = filter ((/= pkgid) . confSrcId)
    byComponent f setup =
        CD.fromList $
            [(CD.componentNameToComponent (madeName c), f c) | c <- comps]
                ++ [(CD.ComponentSetup, s) | Just s <- [setup]]

    libraries = byComponent (external . madeLibraries) (external <$> setupLibraries)
    tools = byComponent (external . madeTools) ([] <$ setupLibraries)

    parts =
        Parts
            { partLibraries = libraries
            , partTools = tools
            , -- Those the configuration asks for; pruning adds those the
              -- targets need and those whose dependencies are planned.
              partStanzas = optStanzaKeysFilteredByValue (fromMaybe False) (layerStanzasRequested layer)
            , partSelfLibrary =
                CD.fromList [(CD.componentNameToComponent cn, [()]) | cn <- Set.toList (needingLibrary g)]
            }

    backpack =
        Backpack
            { backpackInstantiation = Map.empty
            , backpackRequirements = Map.empty
            , backpackIncludes = []
            , backpackOrder = []
            , backpackShape = maybe emptyModuleShape madeShape (lookupMain comps)
            }
    lookupMain cs = case [c | c <- cs, madeName c == CLibName LMainLibName] of
        c : _ -> Just c
        [] -> Nothing

    -- Its test suites' and benchmarks' dependencies are not installed
    -- with it and do not change what is.
    relevant c = case c of
        CD.ComponentTest _ -> False
        CD.ComponentBench _ -> False
        _ -> True
    cid =
        hashedComponentId
            ( unitIdInputs
                ctx
                layer
                Nothing
                (Set.fromList (concatMap madePkgconfig comps))
                (Set.fromList (map confInstId (CD.select relevant libraries ++ CD.select relevant tools)))
            )

-- | The node is a package's main library: an installed one, a unit
-- that is one, or a package built whole that has one buildable.
mainLibrary :: Node -> Bool
mainLibrary = InstallPlan.foldPlanPackage ((== LMainLibName) . IPI.sourceLibName) (any (== CLibName LMainLibName) . unitComponentNames)

-- | The components a dependent may name a unit by: its own, or each
-- buildable one of a package built whole.
unitComponentNames :: Unit -> [ComponentName]
unitComponentNames unit = case unitScope unit of
    OneComponent cname -> [cname]
    WholePackage _ -> map componentName (Cabal.pkgBuildableComponents (unitDescription unit))

--------------------------------------------------------------------------------
-- What a dependency is to a component

-- | The components of a dependency, by package and name.
availableIn :: [Node] -> Available
availableIn nodes = Map.fromListWith Map.union (map components nodes)
  where
    components = InstallPlan.foldPlanPackage installed unit
    installed ipi =
        ( packageName ipi
        , Map.singleton
            (CLibName (IPI.sourceLibName ipi))
            AnnotatedId
                { ann_id = IPI.installedComponentId ipi
                , ann_pid = packageId ipi
                , ann_cname = IPI.sourceComponentName ipi
                }
        )
    unit u =
        ( packageName u
        , Map.fromList
            [ (cn, AnnotatedId{ann_id = unitComponentId u, ann_pid = packageId u, ann_cname = cn})
            | cn <- unitComponentNames u
            ]
        )

-- | A dependency's unit with a hole for each of its requirements, and
-- its shape.
shapeOf :: Node -> (ComponentId, (OpenUnitId, ModuleShape))
shapeOf node = (cid, (IndefFullUnitId cid (Map.fromList [(r, OpenModuleVar r) | r <- Set.toList (modShapeRequires shape)]), shape))
  where
    (cid, shape) =
        InstallPlan.foldPlanPackage
            (\ipi -> (IPI.installedComponentId ipi, shapeInstalledPackage ipi))
            (\u -> (unitComponentId u, backpackShape (unitBackpack u)))
            node

--------------------------------------------------------------------------------
-- The unit

-- | A unit of the package, of this id and scope.
packageUnit :: PackageLayer -> UnitId -> ComponentId -> Scope -> Backpack -> Unit
packageUnit layer uid cid scope backpack =
    Unit
        { unitId = uid
        , unitComponentId = cid
        , unitPackageId = pkgid
        , unitScope = scope
        , unitFlags = solverPkgFlags spkg
        , unitFlagDefaults =
            PD.mkFlagAssignment
                [(cabalFlagName (Model.flagName flag), Model.flagDefault flag) | flag <- Model.packageFlags model]
        , unitBackpack = backpack
        , unitWorkspace = layerWorkspace layer
        , unitLocation = srcpkgSource src
        , unitSourceHash = layerSourceHash layer
        , unitCabalFile = srcpkgDescrOverride src
        , unitModel = configured
        , unitComponents = componentsWith (\_ fields -> fields) pkgid prof scope configured
        , unitBuildType = case Model.packageBuildType model of
            Model.Simple -> PD.Simple
            Model.Configure -> PD.Configure
            Model.Custom -> PD.Custom
            Model.Hooks -> PD.Hooks
            Model.Make -> PD.Make
        , unitSpecVersion = cabalSpecVersion model
        , unitRevision = Model.packageRevision model
        , unitHasLibrary =
            any
                (Model.buildable . Model.componentBuildFields . configuredComponent)
                (maybe [] pure (configuredLibrary configured) ++ map snd (configuredSublibraries configured))
        , unitExecutables = [mkUnqualComponentName (Model.text n) | (Model.ComponentName n, _) <- configuredExecutables configured]
        , unitDataFiles = map renderPackagePath (Model.packageDataFiles model)
        , unitDataDir = packagePath pkgid (Model.packageDataDir model)
        , unitSynopsis = Model.text (Model.packageSynopsis model)
        , unitCopyright = Model.text (Model.packageCopyright model)
        , unitHomepage = Model.text (Model.packageHomepage model)
        , unitRequiredPrograms = requiredPrograms available configured
        , unitDescription = layerDescription layer
        , unitAvailable = available
        , unitStanzasRequested = layerStanzasRequested layer
        , unitStanzasAvailable = solverPkgStanzas spkg
        , unitCanonical = True
        , unitThroughSetup = layerSetupStyle layer == SetupCustomExplicitDeps
        , unitCabalVersion = layerCabalVersion layer
        , unitProfile = prof
        , -- A component's dependencies are set by its caller; a package
          -- built whole's follow from its parts ('settled').
          unitLibraries = []
        , unitTools = []
        , unitSetupLibraries = []
        , unitNeighbours = []
        , unitTargets = noTargets
        , unitRegisters = False
        }
  where
    spkg = layerSolved layer
    src = solverPkgSource spkg
    pkgid = packageId src
    model = layerModel layer
    configured = layerConfigured layer
    prof = profile (layerProfile layer)
    available = enableStanzas (solverPkgStanzas spkg)

-- | A component's unit with the libraries it is built after, and so its
-- edges: those and its tools.
withOrder :: [UnitId] -> Unit -> Unit
withOrder order unit =
    unit
        { unitBackpack = (unitBackpack unit){backpackOrder = order}
        , unitNeighbours = order ++ map newSimpleUnitId (unitTools unit)
        }

-- | The unit with the fields that follow from its scope and its targets,
-- of which it has none yet.
settled :: Unit -> Unit
settled = setTargets noTargets

noTargets :: Targets
noTargets = Targets{buildTargets = [], testTargets = [], benchTargets = []}

-- | What a unit's id is a hash of ("Latti.UnitId"): the layers below
-- it, and the ids of what it depends on. Nothing here is of the unit
-- itself, which is what lets the id be known before the unit is.
unitIdInputs :: Context -> PackageLayer -> Maybe ComponentName -> Set PkgconfigName -> Set ComponentId -> UnitIdInputs
unitIdInputs ctx layer cname pkgconfig dependencies =
    UnitIdInputs
        { inputsPackage = layerPackageId layer
        , inputsComponent = cname
        , inputsSourceHash = layerSourceHash layer
        , inputsPkgconfigDepends = pkgconfig
        , inputsDependencies = dependencies
        , inputsCompiler = compilerId compiler
        , inputsAbi = compilerAbiTag compiler
        , inputsPlatform = pkgConfigPlatform (ctxShared ctx)
        , inputsFlags = solverPkgFlags (layerSolved layer)
        , inputsConfigureArgs = profileConfigureArgs prof
        , inputsBuildOptions = profileBuildOptions prof
        , inputsProgramArgs = profileProgramArgsNormalised (layerProfile layer)
        , inputsExtraLibDirs = profileExtraLibDirs prof
        , inputsExtraLibDirsStatic = profileExtraLibDirsStatic prof
        , inputsExtraFrameworkDirs = profileExtraFrameworkDirs prof
        , inputsExtraIncludeDirs = profileExtraIncludeDirs prof
        , inputsProgPrefix = profileProgPrefix prof
        , inputsProgSuffix = profileProgSuffix prof
        }
  where
    compiler = pkgConfigCompiler (ctxShared ctx)
    prof = profile (layerProfile layer)

--------------------------------------------------------------------------------
-- Instantiation

-- | The plan with a unit for every instance of an indefinite unit the
-- units need ("Latti.Instantiation").
--
-- Every unit that is not indefinite is built as it is, and an instance
-- of a component is built for every instantiation its dependencies need:
-- if @g@ includes @f[H=containers:Data.Map]@, the plan gains a unit for
-- that instance of @f@, and for the instances @f@'s own includes become
-- once @H@ is filled. An indefinite unit is only type-checked; an
-- include of it without holes is made definite, so that the instance it
-- names is built before it (Cabal issue #5634).
instantiate :: InstallPlan.GenericInstallPlan IPI.InstalledPackageInfo Unit -> Either String UnitPlan
instantiate plan = do
    reached <- either unfilled Right (instances needs roots)
    built <- Map.traverseWithKey instantiated reached
    made <- traverse definiteIncludes indefinites
    -- In the order of the units' ids.
    return (InstallPlan.new (Graph.fromDistinctList (Map.elems (Map.union built (Map.fromList made)))))
  where
    nodes = InstallPlan.toList plan

    byComponent = Map.fromList [(nodeComponentId node, node) | node <- nodes]

    indefinites = [unit | Configured unit <- nodes, isIndefinite unit]

    isIndefinite unit = case unitScope unit of
        OneComponent _ -> not (Map.null (backpackRequirements (unitBackpack unit)))
        WholePackage _ -> False

    -- Every node that is not indefinite, and the includes without holes
    -- of those that are.
    roots =
        [IndefFullUnitId (nodeComponentId node) Map.empty | node <- nodes, not (InstallPlan.foldPlanPackage (const False) isIndefinite node)]
            ++ [uid | unit <- indefinites, uid <- backpackIncludes (unitBackpack unit), Set.null (openUnitIdFreeHoles uid)]

    needs cid = case Map.lookup cid byComponent of
        Just (Configured unit) | OneComponent _ <- unitScope unit -> backpackIncludes (unitBackpack unit)
        _ -> []

    unfilled (Unfilled m) = Left ("the requirement " ++ prettyShow m ++ " is not filled")

    -- The unit of an instance: its component's, with the instantiation
    -- and the unit id, and what it is built after.
    instantiated :: UnitId -> Instance -> Either String Node
    instantiated uid (Instance cid insts) = case Map.lookup cid byComponent of
        Just (Configured unit)
            | OneComponent _ <- unitScope unit -> do
                deps <- either unfilled Right (traverse (substUnitId insts) (backpackIncludes (unitBackpack unit)))
                let backpack = unitBackpack unit
                return . Configured $
                    withOrder
                        ( [newSimpleUnitId cid | not (Map.null insts)]
                            ++ ordNub (map unDefUnitId (deps ++ [dep | Module dep _ <- Map.elems insts]))
                        )
                        unit
                            { unitId = uid
                            , unitComponentId = cid
                            , unitBackpack = backpack{backpackInstantiation = insts}
                            , unitCanonical = Map.null insts
                            }
        Just node -> return node
        Nothing -> Left ("no component " ++ prettyShow cid)

    -- An indefinite unit, with each of its includes without holes made
    -- definite, and built after the instance it now names. The edges to
    -- the indefinite units stay; they are harmless.
    definiteIncludes :: Unit -> Either String (UnitId, Node)
    definiteIncludes unit = do
        let backpack = unitBackpack unit
        includes <- for (backpackIncludes backpack) $ \uid ->
            if Set.null (openUnitIdFreeHoles uid)
                then either unfilled (Right . DefiniteUnitId) (substUnitId Map.empty uid)
                else return uid
        return
            ( newSimpleUnitId (unitComponentId unit)
            , Configured $
                withOrder
                    (ordNub (backpackOrder backpack ++ [unDefUnitId d | DefiniteUnitId d <- includes]))
                    unit{unitBackpack = backpack{backpackIncludes = includes}}
            )

nodeComponentId :: Node -> ComponentId
nodeComponentId = InstallPlan.foldPlanPackage IPI.installedComponentId unitComponentId

--------------------------------------------------------------------------------
-- Rendering

-- | The plan for the debug log: each node, its id, and what it depends on.
renderUnitPlan :: UnitPlan -> String
renderUnitPlan = InstallPlan.showInstallPlan_gen node
  where
    node n =
        InstallPlan.ShowPlanNode
            { InstallPlan.showPlanHerald =
                hsep [text (InstallPlan.showPlanPackageTag n), pretty (packageId n), parens (pretty (Graph.nodeKey n))]
            , InstallPlan.showPlanNeighbours =
                InstallPlan.foldPlanPackage
                    (map pretty . Graph.nodeNeighbors)
                    (\u -> [pretty (confInstId c) | c <- unitLibraries u])
                    n
            }
