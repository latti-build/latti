{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE TypeFamilies #-}

-- | Types used while planning how to build everything in a project.
--
-- Primarily this is the 'ElaboratedInstallPlan'.
module Distribution.Client.ProjectPlanning.Types (
    SolverInstallPlan,

    -- * Elaborated install plan types
    ElaboratedInstallPlan,
    SolvedPackage (..),
    PackageConfiguration (..),
    normalisePackageConfiguration,
    normaliseConfiguredPackage,
    ElaboratedConfiguredPackage (..),
    onConfiguration,
    UnitTargets (..),
    noTargets,
    onTargets,
    showElaboratedInstallPlan,

    -- * Flattened views of a plan node
    elabPkgSourceId,
    elabGPkgDescription,
    elabPkgDescriptionOverride,
    elabPkgSourceLocation,
    elabPkgSourceHash,
    elabLocalToProject,
    elabFlagAssignment,
    elabFlagDefaults,
    elabStanzasAvailable,
    elabPkgDescription,
    elabEnabledSpec,
    elabStanzasRequested,
    elabPackageDbs,
    elabBuildOptions,
    elabProgramArgs,
    elabProgramPathExtra,
    elabBuildHaddocks,
    elabHaddockForHackage,
    elabTestWrapper,
    elabSetupScriptStyle,
    elabSetupScriptCliVersion,
    elabBuildTargets,
    elabTestTargets,
    elabBenchTargets,
    elabStanzasEnabled,
    elabLibDependencies,
    elabOrderLibDependencies,
    elabExeDependencies,
    elabOrderExeDependencies,
    elabSetupDependencies,
    elabPkgConfigDependencies,
    elabRequiresRegistration,
    elabPlanPackageName,
    elabConfiguredName,
    elabComponentName,
    ElaboratedPackageOrComponent (..),
    ElaboratedComponent (..),
    ElaboratedPackage (..),
    pkgOrderDependencies,
    ElaboratedPlanPackage,
    ElaboratedSharedConfig (..),
    ElaboratedReadyPackage,
    BuildStyle (..),
    isInplaceBuildStyle,
    CabalFileText,
    NotPerComponentReason (..),
    NotPerComponentBuildType (..),
    whyNotPerComponent,

    -- * Build targets
    ComponentTarget (..),
    showComponentTarget,
    showTestComponentTarget,
    showBenchComponentTarget,
    SubComponentTarget (..),
    isSubLibComponentTarget,
    isForeignLibComponentTarget,
    isExeComponentTarget,
    isTestComponentTarget,
    isBenchComponentTarget,
    componentOptionalStanza,
    componentTargetName,

    -- * Setup script
    SetupScriptStyle (..),
) where

import Distribution.Pretty (Pretty (..), prettyShow)

import Distribution.Client.PackageHash

import Distribution.Client.InstallPlan (
    GenericInstallPlan,
    GenericPlanPackage (..),
 )
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.SolverInstallPlan (
    SolverInstallPlan,
 )
import Distribution.Client.Types.ConfiguredId
    ( ConfiguredId(..),
      HasConfiguredId(..) )
import Distribution.Client.Types.PackageLocation
    ( PackageLocation(..) )
import Distribution.Client.Types.ReadyPackage
    ( GenericReadyPackage )

import Distribution.Backpack
import Distribution.Backpack.ModuleShape

import Distribution.Utils.Graph (IsNode (..))
import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.ModuleName (ModuleName)
import Distribution.Package
import qualified Distribution.PackageDescription as Cabal
import qualified Distribution.Simple.BuildTarget as Cabal
import Distribution.Simple.Compiler
import Distribution.Simple.InstallDirs (PathTemplate)
import Distribution.Simple.LocalBuildInfo (
    ComponentName (..),
    LibraryName (..),
 )
import Distribution.Simple.Setup (
    DumpBuildInfo (..),
    HaddockTarget,
    TestShowDetails,
 )
import Distribution.Simple.Utils (ordNub)
import Distribution.Solver.Types.ComponentDeps (ComponentDeps)
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.Solver.Types.OptionalStanza
import Distribution.System
import Distribution.Types.ComponentRequestedSpec
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.PkgconfigVersion
import Distribution.Version

import Data.Binary (Binary)
import qualified Data.ByteString.Lazy as LBS
import Data.Foldable (fold)
import qualified Data.List.NonEmpty as NE
import Data.Map.Strict (Map)
import qualified Data.Monoid as Mon
import Distribution.Utils.Structured (Structured)
import Distribution.Verbosity
import GHC.Generics (Generic)
import Text.PrettyPrint (hsep, parens, text)

-- | What to build: every policy decision is made, for the compiler and
-- platform of its 'ElaboratedSharedConfig', and nothing about where
-- anything is on this machine. Executing it takes the build environment:
-- "Latti.ConcretePlan" joins the two into the concrete plan the builder
-- runs.
type ElaboratedInstallPlan =
    GenericInstallPlan
        InstalledPackageInfo
        ElaboratedConfiguredPackage

type ElaboratedPlanPackage =
    GenericPlanPackage
        InstalledPackageInfo
        ElaboratedConfiguredPackage

-- | User-friendly display string for an 'ElaboratedPlanPackage'.
elabPlanPackageName :: Verbosity -> ElaboratedPlanPackage -> String
elabPlanPackageName verbosity (PreExisting ipkg)
    | verbosityLevel verbosity <= Normal = prettyShow (packageName ipkg)
    | otherwise = prettyShow (installedUnitId ipkg)
elabPlanPackageName verbosity (Configured elab) =
    elabConfiguredName verbosity elab
elabPlanPackageName verbosity (Installed elab) =
    elabConfiguredName verbosity elab

showElaboratedInstallPlan :: ElaboratedInstallPlan -> String
showElaboratedInstallPlan = InstallPlan.showInstallPlan_gen showNode
  where
    showNode pkg =
        InstallPlan.ShowPlanNode
            { InstallPlan.showPlanHerald = herald
            , InstallPlan.showPlanNeighbours = deps
            }
      where
        herald =
            hsep
                [ text (InstallPlan.showPlanPackageTag pkg)
                , pretty (packageId pkg)
                , parens (pretty (nodeKey pkg))
                ]

        deps = InstallPlan.foldPlanPackage installed_deps local_deps pkg

        installed_deps = map pretty . nodeNeighbors

        local_deps cfg = [pretty (confInstId uid) | uid <- elabLibDependencies cfg]

-- | What the plan is for, shared by every node: the compiler and the
-- platform. Both are inputs of every unit hash. Nothing here says where
-- anything is on this machine: the program paths, the store and the
-- package dbs are the 'Latti.ConcretePlan.BuildEnvironment', which is never
-- part of the plan, and the project's build directory is laid out onto the
-- plan by 'Latti.ConcretePlan.concretise'.
data ElaboratedSharedConfig = ElaboratedSharedConfig
    { pkgConfigPlatform :: Platform
    , pkgConfigCompiler :: Compiler -- TODO: [code cleanup] replace with CompilerInfo
    }
    deriving (Eq, Generic, Show)

instance Binary ElaboratedSharedConfig
instance Structured ElaboratedSharedConfig

-- | What the solver decided about one package: which version, from where,
-- with which flags and which optional stanzas. Nothing here depends on the
-- project configuration, the compiler or the other packages of the plan.
-- It is the first layer attached to a plan node, and it never changes.
data SolvedPackage = SolvedPackage
    { solvedPkgId :: PackageId
    , solvedGPkgDescription :: Cabal.GenericPackageDescription
    -- ^ The 'GenericPackageDescription' as parsed, before the flag
    -- assignment is applied. Used to report errors and warnings.
    , solvedDescriptionOverride :: Maybe CabalFileText
    -- ^ The @.cabal@ file from the index that overrides the one in the
    -- tarball, if any.
    , solvedSourceLocation :: PackageLocation
    -- ^ Where the package comes from, e.g. tarball, local dir etc. This
    --   is not the same as where it may be unpacked to for the build.
    , solvedSourceHash :: Maybe PackageSourceHash
    -- ^ The hash of the source, e.g. the tarball. We don't have this for
    -- local source dir packages.
    , solvedLocalToProject :: Bool
    -- ^ Is this package one of the ones specified by location in the
    -- project file? (As opposed to a dependency, or a named package pulled
    -- in)
    , solvedFlagAssignment :: Cabal.FlagAssignment
    -- ^ A total flag assignment for the package.
    -- TODO: Actually this can be per-component if we drop
    -- all flags that don't affect a component.
    , solvedFlagDefaults :: Cabal.FlagAssignment
    -- ^ The original default flag assignment, used only for reporting.
    , solvedStanzasAvailable :: OptionalStanzaSet
    -- ^ Which optional stanzas (ie testsuites, benchmarks) can be built.
    -- This means the solver produced a plan that has them available.
    -- This doesn't necessary mean we build them by default.
    }
    deriving (Eq, Generic, Show)

instance Binary SolvedPackage
instance Structured SolvedPackage

-- | The project configuration applied to one solved package: the finalised
-- description, the build options, the program settings and the Setup
-- policy. It is the second layer attached to a plan node, computed once per
-- package from the 'SolvedPackage' and the project configuration, and never
-- changed afterwards. Everything the unit hash reads, other than the
-- dependencies, lives here; see @packageHashConfigInputs@.
data PackageConfiguration = PackageConfiguration
    { cfgPkgDescription :: Cabal.PackageDescription
    -- ^ The description with the flag assignment and the enabled stanzas
    -- applied, for this platform and compiler.
    , cfgEnabledSpec :: ComponentRequestedSpec
    -- ^ Another way of phrasing 'solvedStanzasAvailable'.
    , cfgStanzasRequested :: OptionalStanzaMap (Maybe Bool)
    -- ^ Which optional stanzas the user explicitly asked to enable or
    -- to disable. This tells us which ones we build by default, and
    -- helps with error messages when the user asks to build something
    -- they explicitly disabled.
    --
    -- TODO: The 'Bool' here should be refined into an ADT with three
    -- cases: NotRequested, ExplicitlyRequested and
    -- ImplicitlyRequested.  A stanza is explicitly requested if
    -- the user asked, for this *specific* package, that the stanza
    -- be enabled; it's implicitly requested if the user asked for
    -- all global packages to have this stanza enabled.  The
    -- difference between an explicit and implicit request is
    -- error reporting behavior: if a user asks for tests to be
    -- enabled for a specific package that doesn't have any tests,
    -- we should warn them about it, but we shouldn't complain
    -- that a user enabled tests globally, and some local packages
    -- just happen not to have any tests.  (But perhaps we should
    -- warn if ALL local packages don't have any tests.)
    , cfgPackageDbs :: [Maybe PackageDBCWD]
    -- ^ The extra package dbs the project configuration asks for. Part of
    -- the unit's hash. The stack actually used is the concrete unit's
    -- ('Latti.ConcretePlan.unitPackageDBStack').
    , -- TODO: make per-component variants of these flags
      cfgBuildOptions :: LBC.BuildOptions
    , cfgDumpBuildInfo :: DumpBuildInfo
    , cfgProgramPaths :: Map String FilePath
    -- ^ The program paths the project configuration sets for this package.
    -- The compiler's own programs are not here: where they are is a fact
    -- of the build environment, added at configure time.
    , cfgProgramArgs :: Map String [String]
    -- ^ The program arguments the package is configured with: the
    -- compiler's configured arguments plus the project configuration's.
    , cfgProgramArgsNormalised :: Map String [String]
    -- ^ 'cfgProgramArgs' as the unit hash and the file monitors see them:
    -- normalised with 'programNormaliseArgs' for the version of each
    -- program, so that two argument lists that mean the same thing
    -- compare equal. Computed once, when the package is configured, so the
    -- plan carries what its identity needs without the program db.
    , cfgProgramPathExtra :: [FilePath]
    , cfgConfigureScriptArgs :: [String]
    , cfgExtraLibDirs :: [FilePath]
    , cfgExtraLibDirsStatic :: [FilePath]
    , cfgExtraFrameworkDirs :: [FilePath]
    , cfgExtraIncludeDirs :: [FilePath]
    , cfgProgPrefix :: Maybe PathTemplate
    , cfgProgSuffix :: Maybe PathTemplate
    , cfgBuildHaddocks :: Bool
    , cfgHaddockHoogle :: Bool
    , cfgHaddockHtml :: Bool
    , cfgHaddockHtmlLocation :: Maybe String
    , cfgHaddockForeignLibs :: Bool
    , cfgHaddockForHackage :: HaddockTarget
    , cfgHaddockExecutables :: Bool
    , cfgHaddockTestSuites :: Bool
    , cfgHaddockBenchmarks :: Bool
    , cfgHaddockInternal :: Bool
    , cfgHaddockCss :: Maybe FilePath
    , cfgHaddockLinkedSource :: Bool
    , cfgHaddockQuickJump :: Bool
    , cfgHaddockHscolourCss :: Maybe FilePath
    , cfgHaddockContents :: Maybe PathTemplate
    , cfgHaddockIndex :: Maybe PathTemplate
    , cfgHaddockBaseUrl :: Maybe String
    , cfgHaddockResourcesDir :: Maybe String
    , cfgHaddockOutputDir :: Maybe FilePath
    , cfgHaddockUseUnicode :: Bool
    , cfgTestMachineLog :: Maybe PathTemplate
    , cfgTestHumanLog :: Maybe PathTemplate
    , cfgTestShowDetails :: Maybe TestShowDetails
    , cfgTestKeepTix :: Bool
    , cfgTestWrapper :: Maybe FilePath
    , cfgTestFailWhenNoTestSuites :: Bool
    , cfgTestTestOptions :: [PathTemplate]
    , cfgBenchmarkOptions :: [PathTemplate]
    , cfgSetupScriptStyle :: SetupScriptStyle
    -- ^ One of four modes for how we build and interact with the Setup.hs
    -- script, based on whether it's a build-type Custom, with or without
    -- explicit deps and the cabal spec version the .cabal file needs.
    , cfgSetupScriptCliVersion :: Version
    -- ^ The version of the Cabal command line interface that we are using
    -- for this package. This is typically the version of the Cabal lib
    -- that the Setup.hs is built against.
    --
    -- TODO: We might want to turn this into a enum,
    -- yet different enum than 'CabalSpecVersion'.
    }
    deriving (Eq, Generic, Show)

instance Binary PackageConfiguration
instance Structured PackageConfiguration

-- | A node of the elaborated install plan: one unit to build. It is
-- constructed once, after its identity is known, from the layers that come
-- before it: the 'SolvedPackage', the 'PackageConfiguration', and the
-- component dependencies in 'elabPkgOrComp'. The identity (the component
-- and unit ids) is a hash of those layers, so none of them can refer back
-- to the node.
--
-- The targets fields are set later, by 'pruneInstallPlanToTargets', for one
-- invocation of the tool; they are not part of the unit's identity.
data ElaboratedConfiguredPackage = ElaboratedConfiguredPackage
    { elabUnitId :: UnitId
    -- ^ The 'UnitId' which uniquely identifies this item in a build plan
    , elabComponentId :: ComponentId
    , elabInstantiatedWith :: Map ModuleName Module
    , elabLinkedInstantiatedWith :: Map ModuleName OpenModule
    , elabIsCanonical :: Bool
    -- ^ This is true if this is an indefinite package, or this is a
    -- package with no signatures.  (Notably, it's not true for instantiated
    -- packages.)  The motivation for this is if you ask to build
    -- @foo-indef@, this probably means that you want to typecheck
    -- it, NOT that you want to rebuild all of the various
    -- instantiations of it.
    , elabModuleShape :: ModuleShape
    -- ^ Shape of the package/component, for Backpack.
    , elabPackage :: SolvedPackage
    -- ^ What the solver decided.
    , elabConfiguration :: PackageConfiguration
    -- ^ The project configuration applied to it.
    , elabBuildStyle :: BuildStyle
    -- ^ Are we going to build and install this package to the store, or are
    -- we going to build it and register it locally. Instantiation can
    -- change this: a unit instantiated with an inplace unit is inplace.
    , elabPkgOrComp :: ElaboratedPackageOrComponent
    -- ^ Component/package specific information, chiefly the dependencies.
    , elabTargets :: UnitTargets
    -- ^ What the current invocation asks of this unit. The last layer, set
    -- by 'pruneInstallPlanToTargets'.
    }
    deriving (Eq, Generic, Show)

-- | What one invocation of the tool asks of a unit: the components to
-- build, test and benchmark, and for a whole-package unit the optional
-- stanzas to configure it with. Attached by 'pruneInstallPlanToTargets'
-- for that invocation. It is not part of the unit's identity, and the
-- file monitors leave the component lists out of the configure-step key.
data UnitTargets = UnitTargets
    { targetsBuild :: [ComponentTarget]
    , targetsTest :: [ComponentTarget]
    , targetsBench :: [ComponentTarget]
    , targetsStanzasEnabled :: OptionalStanzaSet
    -- ^ Which optional stanzas (ie testsuites, benchmarks) a whole-package
    -- unit will be configured with. Starts as the stanzas the project
    -- configuration requests; the pruning passes add those the targets
    -- need and those whose dependencies are available anyway. Always empty
    -- for a per-component unit: its stanza is its component.
    }
    deriving (Eq, Generic, Show)

instance Binary UnitTargets
instance Structured UnitTargets

-- | Nothing asked of the unit, and no optional stanza enabled.
noTargets :: UnitTargets
noTargets =
    UnitTargets
        { targetsBuild = []
        , targetsTest = []
        , targetsBench = []
        , targetsStanzasEnabled = mempty
        }

-- | Apply a function to the configuration layer of a node.
onConfiguration ::
    (PackageConfiguration -> PackageConfiguration) ->
    ElaboratedConfiguredPackage ->
    ElaboratedConfiguredPackage
onConfiguration f elab = elab{elabConfiguration = f (elabConfiguration elab)}

-- | Apply a function to the targets layer of a node.
onTargets ::
    (UnitTargets -> UnitTargets) ->
    ElaboratedConfiguredPackage ->
    ElaboratedConfiguredPackage
onTargets f elab = elab{elabTargets = f (elabTargets elab)}

-- Flattened views of the layers, for the many readers that want one field
-- of a node without caring which layer it comes from.

elabPkgSourceId :: ElaboratedConfiguredPackage -> PackageId
elabPkgSourceId = solvedPkgId . elabPackage

elabGPkgDescription :: ElaboratedConfiguredPackage -> Cabal.GenericPackageDescription
elabGPkgDescription = solvedGPkgDescription . elabPackage

elabPkgDescriptionOverride :: ElaboratedConfiguredPackage -> Maybe CabalFileText
elabPkgDescriptionOverride = solvedDescriptionOverride . elabPackage

elabPkgSourceLocation :: ElaboratedConfiguredPackage -> PackageLocation
elabPkgSourceLocation = solvedSourceLocation . elabPackage

elabPkgSourceHash :: ElaboratedConfiguredPackage -> Maybe PackageSourceHash
elabPkgSourceHash = solvedSourceHash . elabPackage

elabLocalToProject :: ElaboratedConfiguredPackage -> Bool
elabLocalToProject = solvedLocalToProject . elabPackage

elabFlagAssignment :: ElaboratedConfiguredPackage -> Cabal.FlagAssignment
elabFlagAssignment = solvedFlagAssignment . elabPackage

elabFlagDefaults :: ElaboratedConfiguredPackage -> Cabal.FlagAssignment
elabFlagDefaults = solvedFlagDefaults . elabPackage

elabStanzasAvailable :: ElaboratedConfiguredPackage -> OptionalStanzaSet
elabStanzasAvailable = solvedStanzasAvailable . elabPackage

elabPkgDescription :: ElaboratedConfiguredPackage -> Cabal.PackageDescription
elabPkgDescription = cfgPkgDescription . elabConfiguration

elabEnabledSpec :: ElaboratedConfiguredPackage -> ComponentRequestedSpec
elabEnabledSpec = cfgEnabledSpec . elabConfiguration

elabStanzasRequested :: ElaboratedConfiguredPackage -> OptionalStanzaMap (Maybe Bool)
elabStanzasRequested = cfgStanzasRequested . elabConfiguration

elabPackageDbs :: ElaboratedConfiguredPackage -> [Maybe PackageDBCWD]
elabPackageDbs = cfgPackageDbs . elabConfiguration

elabBuildOptions :: ElaboratedConfiguredPackage -> LBC.BuildOptions
elabBuildOptions = cfgBuildOptions . elabConfiguration

elabProgramArgs :: ElaboratedConfiguredPackage -> Map String [String]
elabProgramArgs = cfgProgramArgs . elabConfiguration

elabProgramPathExtra :: ElaboratedConfiguredPackage -> [FilePath]
elabProgramPathExtra = cfgProgramPathExtra . elabConfiguration

elabBuildHaddocks :: ElaboratedConfiguredPackage -> Bool
elabBuildHaddocks = cfgBuildHaddocks . elabConfiguration

elabHaddockForHackage :: ElaboratedConfiguredPackage -> HaddockTarget
elabHaddockForHackage = cfgHaddockForHackage . elabConfiguration

elabTestWrapper :: ElaboratedConfiguredPackage -> Maybe FilePath
elabTestWrapper = cfgTestWrapper . elabConfiguration

elabSetupScriptStyle :: ElaboratedConfiguredPackage -> SetupScriptStyle
elabSetupScriptStyle = cfgSetupScriptStyle . elabConfiguration

elabSetupScriptCliVersion :: ElaboratedConfiguredPackage -> Version
elabSetupScriptCliVersion = cfgSetupScriptCliVersion . elabConfiguration

elabBuildTargets :: ElaboratedConfiguredPackage -> [ComponentTarget]
elabBuildTargets = targetsBuild . elabTargets

elabTestTargets :: ElaboratedConfiguredPackage -> [ComponentTarget]
elabTestTargets = targetsTest . elabTargets

elabBenchTargets :: ElaboratedConfiguredPackage -> [ComponentTarget]
elabBenchTargets = targetsBench . elabTargets

elabStanzasEnabled :: ElaboratedConfiguredPackage -> OptionalStanzaSet
elabStanzasEnabled = targetsStanzasEnabled . elabTargets

-- | A configuration as the unit hash and the file monitors see it: the
-- program arguments replaced by their normalised form, so that two
-- configurations that mean the same thing compare equal.
normalisePackageConfiguration :: PackageConfiguration -> PackageConfiguration
normalisePackageConfiguration cfg = cfg{cfgProgramArgs = cfgProgramArgsNormalised cfg}

normaliseConfiguredPackage :: ElaboratedConfiguredPackage -> ElaboratedConfiguredPackage
normaliseConfiguredPackage = onConfiguration normalisePackageConfiguration

-- | The package/component contains/is a library and so must be registered
elabRequiresRegistration :: ElaboratedConfiguredPackage -> Bool
elabRequiresRegistration elab =
    case elabPkgOrComp elab of
        ElabComponent comp ->
            case compComponentName comp of
                Just cn -> is_lib cn && build_target
                _ -> False
        ElabPackage pkg ->
            -- Tricky! Not only do we have to test if the user selected
            -- a library as a build target, we also have to test if
            -- the library was TRANSITIVELY depended upon, since we will
            -- also require a register in this case.
            --
            -- NB: It would have been far nicer to just unconditionally
            -- register in all cases, but some Custom Setups will fall
            -- over if you try to do that, ESPECIALLY if there actually is
            -- a library but they hadn't built it.
            --
            -- However, as the case of `cpphs-1.20.8` has shown in
            -- #5379, in cases when a monolithic package gets
            -- installed due to its executable components
            -- (i.e. exe:cpphs) into the store we *have* to register
            -- if there's a buildable public library (i.e. lib:cpphs)
            -- that was built and installed into the same store folder
            -- as otherwise this will cause build failures once a
            -- target actually depends on lib:cpphs.
            build_target
                || ( elabBuildStyle elab == BuildAndInstall
                        && Cabal.hasPublicLib (elabPkgDescription elab)
                   )
                -- the next sub-condition below is currently redundant
                -- (see discussion in #5604 for more details), but it's
                -- being kept intentionally here as a safeguard because if
                -- internal libraries ever start working with
                -- non-per-component builds this condition won't be
                -- redundant anymore.
                || any (depends_on_lib pkg) (elabBuildTargets elab)
  where
    depends_on_lib pkg (ComponentTarget cn _) =
        not
            ( null
                ( CD.select
                    (== CD.componentNameToComponent cn)
                    (pkgDependsOnSelfLib pkg)
                )
            )
    build_target =
        if not (null (elabBuildTargets elab))
            then any is_lib_target (elabBuildTargets elab)
            else -- Empty build targets mean we build /everything/;
            -- that means we have to look more carefully to see
            -- if there is anything to register
                Cabal.hasLibs (elabPkgDescription elab)
    -- NB: this means we DO NOT reregister if you just built a
    -- single file
    is_lib_target (ComponentTarget cn WholeComponent) = is_lib cn
    is_lib_target _ = False
    is_lib (CLibName _) = True
    is_lib _ = False

instance Package ElaboratedConfiguredPackage where
    packageId = elabPkgSourceId

instance HasConfiguredId ElaboratedConfiguredPackage where
    configuredId elab =
        ConfiguredId (packageId elab) (elabComponentName elab) (elabComponentId elab)

instance HasUnitId ElaboratedConfiguredPackage where
    installedUnitId = elabUnitId

instance IsNode ElaboratedConfiguredPackage where
    type Key ElaboratedConfiguredPackage = UnitId
    nodeKey = elabUnitId
    nodeNeighbors = elabOrderDependencies

instance Binary ElaboratedConfiguredPackage
instance Structured ElaboratedConfiguredPackage

data ElaboratedPackageOrComponent
    = ElabPackage ElaboratedPackage
    | ElabComponent ElaboratedComponent
    deriving (Eq, Generic, Show)

instance Binary ElaboratedPackageOrComponent
instance Structured ElaboratedPackageOrComponent

elabComponentName :: ElaboratedConfiguredPackage -> Maybe ComponentName
elabComponentName elab =
    case elabPkgOrComp elab of
        ElabPackage _ -> Just $ CLibName LMainLibName -- there could be more, but default this
        ElabComponent comp -> compComponentName comp

-- | A user-friendly descriptor for an 'ElaboratedConfiguredPackage'.
elabConfiguredName :: Verbosity -> ElaboratedConfiguredPackage -> String
elabConfiguredName verbosity elab
    | verbosityLevel verbosity <= Normal =
        ( case elabPkgOrComp elab of
            ElabPackage _ -> ""
            ElabComponent comp ->
                case compComponentName comp of
                    Nothing -> "setup from "
                    Just (CLibName LMainLibName) -> ""
                    Just cname -> prettyShow cname ++ " from "
        )
            ++ prettyShow (packageId elab)
    | otherwise =
        prettyShow (elabUnitId elab)

-- | The full set of dependencies which dictate what order we
-- need to build things in the install plan: "order dependencies"
-- balls everything together.  This is mostly only useful for
-- ordering; if you are, for example, trying to compute what
-- @--dependency@ flags to pass to a Setup script, you need to
-- use 'elabLibDependencies'.  This method is the same as
-- 'nodeNeighbors'.
--
-- NB: this method DOES include setup deps.
elabOrderDependencies :: ElaboratedConfiguredPackage -> [UnitId]
elabOrderDependencies elab =
    case elabPkgOrComp elab of
        -- Important not to have duplicates: otherwise InstallPlan gets
        -- confused.
        ElabPackage pkg -> ordNub (fold (pkgOrderDependencies pkg))
        ElabComponent comp -> compOrderDependencies comp

-- | Like 'elabOrderDependencies', but only returns dependencies on
-- libraries.
elabOrderLibDependencies :: ElaboratedConfiguredPackage -> [UnitId]
elabOrderLibDependencies elab =
    case elabPkgOrComp elab of
        ElabPackage pkg ->
            map (newSimpleUnitId . confInstId)
                $ ordNub
                $ fold (pkgLibDependencies pkg)
        ElabComponent comp -> compOrderLibDependencies comp

-- | The library dependencies (i.e., the libraries we depend on, NOT
-- the dependencies of the library), NOT including setup dependencies.
-- These are passed to the @Setup@ script via @--dependency@.
elabLibDependencies :: ElaboratedConfiguredPackage -> [ConfiguredId]
elabLibDependencies elab =
    case elabPkgOrComp elab of
        ElabPackage pkg -> ordNub (CD.nonSetupDeps (pkgLibDependencies pkg))
        ElabComponent comp -> compLibDependencies comp

-- | Like 'elabOrderDependencies', but only returns dependencies on
-- executables.  (This coincides with 'elabExeDependencies'.)
elabOrderExeDependencies :: ElaboratedConfiguredPackage -> [UnitId]
elabOrderExeDependencies =
    map newSimpleUnitId . elabExeDependencies

-- | The executable dependencies (i.e., the executables we depend on);
-- these are the executables we must add to the PATH before we invoke
-- the setup script.
elabExeDependencies :: ElaboratedConfiguredPackage -> [ComponentId]
elabExeDependencies elab = map confInstId $
    case elabPkgOrComp elab of
        ElabPackage pkg -> CD.nonSetupDeps (pkgExeDependencies pkg)
        ElabComponent comp -> compExeDependencies comp

-- | The setup dependencies (the library dependencies of the setup executable;
-- note that it is not legal for setup scripts to have executable
-- dependencies at the moment.)
elabSetupDependencies :: ElaboratedConfiguredPackage -> [ConfiguredId]
elabSetupDependencies elab =
    case elabPkgOrComp elab of
        ElabPackage pkg -> CD.setupDeps (pkgLibDependencies pkg)
        -- TODO: Custom setups not supported for components yet.  When
        -- they are, need to do this differently
        ElabComponent _ -> []

elabPkgConfigDependencies :: ElaboratedConfiguredPackage -> [(PkgconfigName, Maybe PkgconfigVersion)]
elabPkgConfigDependencies ElaboratedConfiguredPackage{elabPkgOrComp = ElabPackage pkg} =
    pkgPkgConfigDependencies pkg
elabPkgConfigDependencies ElaboratedConfiguredPackage{elabPkgOrComp = ElabComponent comp} =
    compPkgConfigDependencies comp

-- | Some extra metadata associated with an
-- 'ElaboratedConfiguredPackage' which indicates that the "package"
-- in question is actually a single component to be built.  Arguably
-- it would be clearer if there were an ADT which branched into
-- package work items and component work items, but I've structured
-- it this way to minimize change to the existing code (which I
-- don't feel qualified to rewrite.)
data ElaboratedComponent = ElaboratedComponent
    { compSolverName :: CD.Component
    -- ^ The name of the component to be built according to the solver
    , compComponentName :: Maybe ComponentName
    -- ^ The name of the component to be built.  Nothing if
    -- it's a setup dep.
    , compLibDependencies :: [ConfiguredId]
    -- ^ The *external* library dependencies of this component.  We
    -- pass this to the configure script.
    , compLinkedLibDependencies :: [OpenUnitId]
    -- ^ In a component prior to instantiation, this list specifies
    -- the 'OpenUnitId's which, after instantiation, are the
    -- actual dependencies of this package.  Note that this does
    -- NOT include signature packages, which do not turn into real
    -- ordering dependencies when we instantiate.  This is intended to be
    -- a purely temporary field, to carry some information to the
    -- instantiation phase. It's more precise than
    -- 'compLibDependencies', and also stores information about internal
    -- dependencies.
    , compExeDependencies :: [ConfiguredId]
    -- ^ The executable dependencies of this component (including
    -- internal executables).
    , compPkgConfigDependencies :: [(PkgconfigName, Maybe PkgconfigVersion)]
    -- ^ The @pkg-config@ dependencies of the component
    , compOrderLibDependencies :: [UnitId]
    -- ^ The UnitIds of the libraries (identifying elaborated packages/
    -- components) that must be built before this project.  This
    -- is used purely for ordering purposes.  It can contain both
    -- references to definite and indefinite packages; an indefinite
    -- UnitId indicates that we must typecheck that indefinite package
    -- before we can build this one.
    }
    deriving (Eq, Generic, Show)

instance Binary ElaboratedComponent
instance Structured ElaboratedComponent

-- | See 'elabOrderDependencies'.
compOrderDependencies :: ElaboratedComponent -> [UnitId]
compOrderDependencies comp =
    compOrderLibDependencies comp
        ++ compOrderExeDependencies comp

-- | See 'elabOrderExeDependencies'.
compOrderExeDependencies :: ElaboratedComponent -> [UnitId]
compOrderExeDependencies = map (newSimpleUnitId . confInstId) . compExeDependencies

data ElaboratedPackage = ElaboratedPackage
    { pkgLibDependencies :: ComponentDeps [ConfiguredId]
    -- ^ The exact dependencies (on other plan packages)
    , pkgDependsOnSelfLib :: ComponentDeps [()]
    -- ^ Components which depend (transitively) on an internally
    -- defined library.  These are used by 'elabRequiresRegistration',
    -- to determine if a user-requested build is going to need
    -- a library registration
    , pkgExeDependencies :: ComponentDeps [ConfiguredId]
    -- ^ Dependencies on executable packages.
    , pkgPkgConfigDependencies :: [(PkgconfigName, Maybe PkgconfigVersion)]
    -- ^ Dependencies on @pkg-config@ packages.
    -- NB: this is NOT per-component (although it could be)
    -- because Cabal library does not track per-component
    -- pkg-config depends; it always does them all at once.
    , pkgWhyNotPerComponent :: NE.NonEmpty NotPerComponentReason
    -- ^ Why is this not a per-component build?
    }
    deriving (Eq, Generic, Show)

instance Binary ElaboratedPackage
instance Structured ElaboratedPackage

-- | Why did we fall-back to a per-package build, instead of using
-- a per-component build?
data NotPerComponentReason
    = -- | The build-type does not support per-component builds.
      CuzBuildType !NotPerComponentBuildType
    | -- | The Cabal spec version is too old for per-component builds.
      CuzCabalSpecVersion
    | -- | There are no buildable components, so we fall-back to a per-package
      -- build for error-reporting purposes.
      CuzNoBuildableComponents
    | -- | The user passed @--disable-per-component@.
      CuzDisablePerComponent
    deriving (Eq, Generic, Show)

data NotPerComponentBuildType
    = CuzConfigureBuildType
    | CuzCustomBuildType
    | CuzHooksBuildType
    deriving (Eq, Generic, Show)

instance Binary NotPerComponentBuildType
instance Structured NotPerComponentBuildType

instance Binary NotPerComponentReason
instance Structured NotPerComponentReason

-- | Display the reason we had to fall-back to a per-package build instead
-- of a per-component build.
whyNotPerComponent :: NotPerComponentReason -> String
whyNotPerComponent = \case
    CuzBuildType bt ->
        "build-type is " ++ case bt of
            CuzConfigureBuildType -> "Configure"
            CuzCustomBuildType -> "Custom"
            CuzHooksBuildType -> "Hooks"
    CuzCabalSpecVersion -> "cabal-version is less than 1.8"
    CuzNoBuildableComponents -> "there are no buildable components"
    CuzDisablePerComponent -> "you passed --disable-per-component"

-- | See 'elabOrderDependencies'.  This gives the unflattened version,
-- which can be useful in some circumstances.
pkgOrderDependencies :: ElaboratedPackage -> ComponentDeps [UnitId]
pkgOrderDependencies pkg =
    fmap (map (newSimpleUnitId . confInstId)) (pkgLibDependencies pkg)
        `Mon.mappend` fmap (map (newSimpleUnitId . confInstId)) (pkgExeDependencies pkg)

-- | This is used in the install plan to indicate how the package will be
-- built.
data BuildStyle
    = -- | The classic approach where the package is built, then the files
      -- installed into some location and the result registered in a package db.
      --
      -- If the package came from a tarball then it's built in a temp dir and
      -- the results discarded.
      BuildAndInstall
    | -- | The package is built, but the files are not installed anywhere,
      -- rather the build dir is kept and the package is registered inplace.
      --
      -- Such packages can still subsequently be installed.
      --
      -- Typically 'BuildAndInstall' packages will only depend on other
      -- 'BuildAndInstall' style packages and not on 'BuildInplaceOnly' ones.
      BuildInplaceOnly
    deriving (Eq, Generic, Ord, Show)

-- Note: the order of the 'BuildStyle' constructors matters for the
-- 'Semigroup' / 'Monoid' instances

isInplaceBuildStyle :: BuildStyle -> Bool
isInplaceBuildStyle BuildInplaceOnly = True
isInplaceBuildStyle BuildAndInstall = False

instance Semigroup BuildStyle where
    -- 'BuildAndInstall' i.e. the smallest / first constructor is the unit.
    (<>) = max

instance Monoid BuildStyle where
    mempty = BuildAndInstall

instance Binary BuildStyle
instance Structured BuildStyle

type CabalFileText = LBS.ByteString

type ElaboratedReadyPackage = GenericReadyPackage ElaboratedConfiguredPackage

---------------------------
-- Build targets
--

-- | Either the component as a whole or detail about a file or module target
-- within a component. (Moved here from cabal-install's
-- "Distribution.Client.TargetSelector", which latti does not carry; latti's
-- own target syntax only ever produces 'WholeComponent'.)
data SubComponentTarget
    = -- | The component as a whole
      WholeComponent
    | -- | A specific module within a component.
      ModuleTarget ModuleName
    | -- | A specific file within a component. Note that this does not carry the
      -- file extension.
      FileTarget FilePath
    deriving (Eq, Generic, Ord, Show)

instance Binary SubComponentTarget
instance Structured SubComponentTarget

-- | Specific targets within a package or component to act on e.g. to build,
-- haddock or open a repl.
data ComponentTarget = ComponentTarget ComponentName SubComponentTarget
    deriving (Eq, Generic, Ord, Show)

instance Binary ComponentTarget
instance Structured ComponentTarget

-- | Extract the component name from a 'ComponentTarget'.
componentTargetName :: ComponentTarget -> ComponentName
componentTargetName (ComponentTarget cname _) = cname

-- | Unambiguously render a 'ComponentTarget', e.g., to pass
-- to a Cabal Setup script.
showComponentTarget :: PackageId -> ComponentTarget -> String
showComponentTarget pkgid =
    Cabal.showBuildTarget pkgid . toBuildTarget
  where
    toBuildTarget :: ComponentTarget -> Cabal.BuildTarget
    toBuildTarget (ComponentTarget cname subtarget) =
        case subtarget of
            WholeComponent -> Cabal.BuildTargetComponent cname
            ModuleTarget mname -> Cabal.BuildTargetModule cname mname
            FileTarget fname -> Cabal.BuildTargetFile cname fname

showTestComponentTarget :: PackageId -> ComponentTarget -> Maybe String
showTestComponentTarget _ (ComponentTarget (CTestName n) _) = Just $ prettyShow n
showTestComponentTarget _ _ = Nothing

isTestComponentTarget :: ComponentTarget -> Bool
isTestComponentTarget (ComponentTarget (CTestName _) _) = True
isTestComponentTarget _ = False

showBenchComponentTarget :: PackageId -> ComponentTarget -> Maybe String
showBenchComponentTarget _ (ComponentTarget (CBenchName n) _) = Just $ prettyShow n
showBenchComponentTarget _ _ = Nothing

isBenchComponentTarget :: ComponentTarget -> Bool
isBenchComponentTarget (ComponentTarget (CBenchName _) _) = True
isBenchComponentTarget _ = False

isForeignLibComponentTarget :: ComponentTarget -> Bool
isForeignLibComponentTarget (ComponentTarget (CFLibName _) _) = True
isForeignLibComponentTarget _ = False

isExeComponentTarget :: ComponentTarget -> Bool
isExeComponentTarget (ComponentTarget (CExeName _) _) = True
isExeComponentTarget _ = False

isSubLibComponentTarget :: ComponentTarget -> Bool
isSubLibComponentTarget (ComponentTarget (CLibName (LSubLibName _)) _) = True
isSubLibComponentTarget _ = False

componentOptionalStanza :: CD.Component -> Maybe OptionalStanza
componentOptionalStanza (CD.ComponentTest _) = Just TestStanzas
componentOptionalStanza (CD.ComponentBench _) = Just BenchStanzas
componentOptionalStanza _ = Nothing

---------------------------
-- Setup.hs script policy
--

-- | There are four major cases for Setup.hs handling:
--
--  1. @build-type@ Custom with a @custom-setup@ section
--  2. @build-type@ Custom without a @custom-setup@ section
--  3. @build-type@ not Custom with @cabal-version >  $our-cabal-version@
--  4. @build-type@ not Custom with @cabal-version <= $our-cabal-version@
--
-- It's also worth noting that packages specifying @cabal-version: >= 1.23@
-- or later that have @build-type@ Custom will always have a @custom-setup@
-- section. Therefore in case 2, the specified @cabal-version@ will always be
-- less than 1.23.
--
-- In cases 1 and 2 we obviously have to build an external Setup.hs script,
-- while in case 4 we can use the internal library API. In case 3 we also have
-- to build an external Setup.hs script because the package needs a later
-- Cabal lib version than we can support internally.
data SetupScriptStyle
    = SetupCustomExplicitDeps
    | SetupCustomImplicitDeps
    | SetupNonCustomExternalLib
    | SetupNonCustomInternalLib
    deriving (Eq, Generic, Show)

instance Binary SetupScriptStyle
instance Structured SetupScriptStyle
