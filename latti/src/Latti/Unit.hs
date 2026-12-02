{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE TypeFamilies #-}

-- | The configured unit (DESIGN.md §8): a component of a package, or a
-- package built whole, with its flag assignment, its Backpack
-- instantiation and the options its build profile gives it, for the
-- compiler and the platform of its plan. It is data: what it is, where
-- its sources come from, how its phases run, what it depends on, and
-- what one invocation asks of it, and its components: their modules,
-- sources and options. Nothing in it is rendered, and
-- nothing in it says where anything is on this machine: that is the
-- concrete plan's ("Latti.ConcretePlan").
--
-- A unit is a function of the resolved plan and the package model
-- configured for it, made by "Latti.Unit.Make". Every reader after
-- planning reads it: the concrete plan, the providers, the analysis, the
-- exports, the build and @plan.json@.
--
-- What a unit has of its package's @.cabal@ file is one field of it
-- ('CabalFile'), and the unit's type is a function of that field's
-- ('UnitOf'): planning keeps a unit without it ("Latti.Unit.Kept"), and
-- everything else of a unit has a serialised form, each type's generic
-- one, so that no field can be left out of it.
module Latti.Unit (
    -- * The configured target graph
    UnitPlan,

    -- * The unit
    Unit,
    UnitOf (..),
    CabalFile (..),
    unitCabalFile,
    unitModel,
    unitDescription,
    Scope (..),
    Parts (..),
    Backpack (..),
    backpackOpen,
    Profile (..),
    TestSettings (..),
    Targets (..),

    -- * Its components
    Component (..),
    Kind (..),
    Build (..),

    -- * Changing it
    setTargets,
    setParts,

    -- * Reading it
    partOrder,
    unitComponent,
    unitMainComponent,
    unitComponentNamed,
    unitStanzas,
    unitHasNoTargets,

    -- * Naming it
    unitDisplayName,
    unitComponentLabel,
    showTarget,
) where

import Data.Binary (Binary)
import Data.Foldable (fold)
import Data.Map.Strict (Map)

import qualified Data.Set as Set

import Distribution.Backpack (OpenModule, OpenUnitId)
import Distribution.Backpack.ModuleShape (ModuleShape (..))
import Distribution.ModuleName (ModuleName)
import Distribution.Package (ComponentId, HasUnitId (..), Module, Package (..), PackageId, UnitId, newSimpleUnitId)
import qualified Distribution.PackageDescription as PD
import Distribution.Pretty (prettyShow)
import qualified Distribution.Simple.BuildTarget as BuildTarget
import Distribution.Simple.InstallDirs (PathTemplate)
import Distribution.Simple.Setup (DumpBuildInfo, TestShowDetails)
import Distribution.Simple.Utils (ordNub)
import Distribution.Solver.Types.ComponentDeps (ComponentDeps)
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.Solver.Types.OptionalStanza (OptionalStanzaMap, OptionalStanzaSet)
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.CabalSpecVersion (CabalSpecVersion)
import Distribution.Types.BenchmarkType (BenchmarkType)
import Distribution.Types.BuildType (BuildType)
import Distribution.Types.ComponentRequestedSpec (ComponentRequestedSpec)
import Distribution.Types.LegacyExeDependency (LegacyExeDependency)
import Distribution.Types.TestType (TestType)
import Distribution.Types.UnqualComponentName (UnqualComponentName)
import Distribution.Types.LibraryName (LibraryName (..))
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Utils.Graph (IsNode (..))
import Distribution.Version (Version)
import GHC.Generics (Generic)
import Language.Haskell.Extension (Extension, Language)

import Distribution.Client.HashValue (HashValue)
import Distribution.Client.InstallPlan (GenericInstallPlan)
import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..), HasConfiguredId (..))
import Distribution.Client.Types.PackageLocation (PackageLocation)

import qualified Data.ByteString.Lazy as LBS

import Latti.PackageDescription (ConfiguredPackage)
import Latti.Path (Rooted)
import Latti.Root (Root)

-- | The configured target graph (DESIGN.md §8): the units, and the
-- packages installed with the compiler that they depend on, with their
-- edges.
type UnitPlan = GenericInstallPlan InstalledPackageInfo Unit

-- | A configured unit.
type Unit = UnitOf CabalFile

-- | A configured unit, with this of its package's @.cabal@ file.
data UnitOf file = Unit
    { unitId :: UnitId
    -- ^ What names it in the plan, on a command line and in a package db.
    , unitComponentId :: ComponentId
    -- ^ Its id before any instantiation: the unit id's, but for an
    -- instantiated unit.
    , unitPackageId :: PackageId
    , unitScope :: Scope
    -- ^ What of the package it builds.
    , unitFlags :: PD.FlagAssignment
    -- ^ A value for every flag of the package.
    , unitFlagDefaults :: PD.FlagAssignment
    -- ^ The flags as the package declares them, for a report of those
    -- that differ.
    , unitBackpack :: Backpack
    , unitWorkspace :: Bool
    -- ^ A workspace package's (DESIGN.md §4).
    , unitLocation :: PackageLocation
    -- ^ Where its sources come from: a directory, or a repository's
    -- tarball.
    , unitSourceHash :: Maybe HashValue
    -- ^ The SHA-256 the plan pins for a tarball.
    , unitCabal :: file
    -- ^ What it has of its package's @.cabal@ file.
    , unitComponents :: [Component]
    -- ^ The components it builds, as 'unitModel' has them, with what the
    -- profile adds: one, or every component of a package built whole,
    -- libraries first, then executables, test suites and benchmarks, each
    -- kind in the order of the file.
    , unitBuildType :: BuildType
    -- ^ The package's @build-type@.
    , unitSpecVersion :: CabalSpecVersion
    -- ^ The @cabal-version@ the package's file is written for, which
    -- its globs are read by.
    , unitRevision :: Int
    -- ^ The metadata revision of the package's file, 0 when it has none.
    , unitHasLibrary :: Bool
    -- ^ The package has a library that is buildable, the main one or
    -- another.
    , unitExecutables :: [UnqualComponentName]
    -- ^ The executables the package declares, in the order of the file.
    , unitDataFiles :: [String]
    -- ^ The package's @data-files@: globs, below its data directory.
    , unitDataDir :: Rooted Root
    , unitSynopsis :: String
    , unitCopyright :: String
    , unitHomepage :: String
    -- ^ The descriptive fields @PackageInfo_\<pkg\>@ holds.
    , unitRequiredPrograms :: [LegacyExeDependency]
    -- ^ The programs the package's components run that the plan does
    -- not build, with the versions they may have: the build tools of
    -- other packages by their executables' names, and what a legacy
    -- @build-tools@ names that is no executable. They are looked for on
    -- the search path when the unit's programs are made.
    , unitAvailable :: ComponentRequestedSpec
    -- ^ The components the package is configured with: its optional
    -- stanzas as the configuration enables them.
    , unitStanzasRequested :: OptionalStanzaMap (Maybe Bool)
    -- ^ The optional stanzas the project's configuration asks for, or
    -- refuses, or leaves alone.
    , unitStanzasAvailable :: OptionalStanzaSet
    -- ^ The optional stanzas the resolution has dependencies for.
    , unitCanonical :: Bool
    -- ^ It is not an instantiation of an indefinite unit: a target names
    -- the indefinite unit, or a unit with no holes, never one of its
    -- instantiations, which are built as dependencies only.
    , unitThroughSetup :: Bool
    -- ^ Its phases run through the package's own Setup executable
    -- (Custom and Hooks packages, DESIGN.md §3), not in the library.
    , unitCabalVersion :: Version
    -- ^ The Cabal whose command line its Setup phases speak.
    , unitProfile :: Profile
    , unitLibraries :: [ConfiguredId]
    -- ^ The libraries it depends on, those of its Setup excepted, in the
    -- order its configuration is given them. For a whole-package unit,
    -- a function of its 'Parts' ('setParts').
    , unitTools :: [ComponentId]
    -- ^ The executables it runs while building: its build tools, on
    -- the search path of every phase. For a whole-package unit, a
    -- function of its 'Parts'.
    , unitSetupLibraries :: [ConfiguredId]
    -- ^ What its Setup executable is compiled against. For a
    -- whole-package unit, a function of its 'Parts'.
    , unitNeighbours :: [UnitId]
    -- ^ Every unit that must be built before it, without repeats: its
    -- edges in the target graph. For a whole-package unit, a function of
    -- its 'Parts'.
    , unitTargets :: Targets
    -- ^ Set with 'setTargets'.
    , unitRegisters :: Bool
    -- ^ It has a library that this invocation builds, and so a record
    -- to register: a function of the targets and the scope.
    }
    deriving (Generic)

instance Binary file => Binary (UnitOf file)

-- | What a unit has of its package's @.cabal@ file, which the units of
-- a package share. The model and the description are functions of the
-- file and of what the unit is configured for.
data CabalFile = CabalFile
    { cabalRevision :: Maybe LBS.ByteString
    -- ^ The @.cabal@ file of the revision the plan chose, which
    -- replaces the tarball's own.
    , cabalModel :: ConfiguredPackage
    -- ^ The package model (DESIGN.md §2) configured for the unit's
    -- flags, the platform and the compiler: every component of the
    -- package.
    , cabalDescription :: PD.PackageDescription
    -- ^ 'cabalModel' as Cabal's description, for the inherited code that
    -- reads one: the @LocalBuildInfo@ of "Latti.Provider" and a Setup
    -- executable's flags.
    }

unitCabalFile :: Unit -> Maybe LBS.ByteString
unitCabalFile = cabalRevision . unitCabal

unitModel :: Unit -> ConfiguredPackage
unitModel = cabalModel . unitCabal

unitDescription :: Unit -> PD.PackageDescription
unitDescription = cabalDescription . unitCabal

-- | What of its package a unit builds.
data Scope
    = -- | One component: a unit is a component, but for the packages below.
      OneComponent ComponentName
    | -- | The package whole, every component in one unit: a package its
      -- Setup builds, or one older than @cabal-version: 1.8@.
      WholePackage Parts
    deriving (Generic)

instance Binary Scope

-- | A whole-package unit's dependencies component by component, and
-- the optional stanzas it is configured with.
data Parts = Parts
    { partLibraries :: ComponentDeps [ConfiguredId]
    , partTools :: ComponentDeps [ConfiguredId]
    , partStanzas :: OptionalStanzaSet
    -- ^ The test suites and the benchmarks, when the unit is configured
    -- with them: those the configuration asks for, those the targets
    -- need, and those whose dependencies are in the plan anyway.
    , partSelfLibrary :: ComponentDeps [()]
    -- ^ The components that depend, directly or not, on a library of
    -- the package itself: building one registers the package.
    }
    deriving (Generic)

instance Binary Parts

-- | What mix-in linking left of a unit: nothing, for a unit without
-- signatures that depends on none.
data Backpack = Backpack
    { backpackInstantiation :: Map ModuleName Module
    -- ^ The modules that fill its holes, for an instantiated unit.
    , backpackRequirements :: Map ModuleName OpenModule
    -- ^ Its holes, as linking left them: filled by a variable for an
    -- indefinite unit.
    , backpackIncludes :: [OpenUnitId]
    -- ^ The libraries it includes as linking left them, before its
    -- instantiation is substituted, the signature-only ones excepted.
    , backpackOrder :: [UnitId]
    -- ^ The libraries built before it: those, instantiated, with the
    -- indefinite units they abstract.
    , backpackShape :: ModuleShape
    -- ^ The modules it provides and its requirements, as linking left
    -- them, before any instantiation: what a dependent links against.
    }
    deriving (Generic)

instance Binary Backpack

-- | It has holes, filled or not.
backpackOpen :: Backpack -> Bool
backpackOpen = not . Set.null . modShapeRequires . backpackShape

-- | The options a unit's build profile and the project's configuration
-- give it (DESIGN.md §12).
data Profile = Profile
    { profileBuildOptions :: LBC.BuildOptions
    -- ^ The ways, the optimisation, the debug information, coverage,
    -- stripping.
    , profileDumpBuildInfo :: DumpBuildInfo
    , profileProgramPaths :: Map String FilePath
    -- ^ The program paths the configuration sets for the package. The
    -- compiler's own are the build environment's.
    , profileProgramArgs :: Map String [String]
    -- ^ The arguments each program is given, the compiler's configured
    -- ones first.
    , profileProgramPathExtra :: [FilePath]
    -- ^ @extra-prog-path@.
    , profileConfigureArgs :: [String]
    -- ^ What a configure script is given.
    , profileExtraLibDirs :: [FilePath]
    , profileExtraLibDirsStatic :: [FilePath]
    , profileExtraFrameworkDirs :: [FilePath]
    , profileExtraIncludeDirs :: [FilePath]
    , profileProgPrefix :: Maybe PathTemplate
    , profileProgSuffix :: Maybe PathTemplate
    , profileTests :: TestSettings
    }
    deriving (Generic)

instance Binary Profile

-- | How a unit's test suites are run.
data TestSettings = TestSettings
    { testsMachineLog :: Maybe PathTemplate
    , testsHumanLog :: Maybe PathTemplate
    , testsShowDetails :: Maybe TestShowDetails
    , testsKeepTix :: Bool
    , testsWrapper :: Maybe FilePath
    , testsFailWhenNone :: Bool
    , testsOptions :: [PathTemplate]
    }
    deriving (Generic)

instance Binary TestSettings

-- | What one invocation asks of a unit: the components to build, the
-- test suites to run and the benchmarks to run. Not part of what the
-- unit is; a unit of a plan that is not pruned to targets has none.
data Targets = Targets
    { buildTargets :: [ComponentName]
    , testTargets :: [ComponentName]
    , benchTargets :: [ComponentName]
    }
    deriving (Generic)

instance Binary Targets

-- | A component of a unit: what it is made of and how it is built, as
-- data (DESIGN.md §8). It is the package model's component configured,
-- its blocks joined: nothing here is an argument of a program yet, and
-- a path is rooted, at the package's sources ('Sources') or, for a
-- directory of the system, nowhere ('Unrooted').
--
-- The analysis adds to it what the plan does not know ("Latti.Unit.Model",
-- 'Latti.Unit.Model.componentsWith'): what @pkg-config@ says, and what a
-- Configure package's script wrote.
data Component = Component
    { componentName :: ComponentName
    , componentBuildable :: Bool
    , componentKind :: Kind
    , componentBuild :: Build
    }
    deriving (Eq, Show, Generic)

instance Binary Component

data Kind
    = -- | A library: its modules beside the other ones.
      Library
        { libraryExposedModules :: [ModuleName]
        , librarySignatures :: [ModuleName]
        , libraryPublic :: Bool
        -- ^ Other packages may depend on it: the main library, or a
        -- sublibrary that says so.
        }
    | -- | A program: an executable, or a test suite or a benchmark that
      -- is one (@exitcode-stdio-1.0@).
      Program
        { programMain :: FilePath
        -- ^ The file of its @Main@ module, below a source directory or
        -- climbing out of one, as the package model renders it; empty
        -- when the component names none.
        }
    | -- | A test suite of a kind Lattice does not build (DESIGN.md §15).
      UnsupportedTestSuite TestType
    | -- | A benchmark of a kind Lattice does not build.
      UnsupportedBenchmark BenchmarkType
    deriving (Eq, Show, Generic)

instance Binary Kind

-- | How a component is built: its modules that no kind names, where its
-- sources are, the language, and the options of each tool. A list the
-- package model joins without repeats (modules, sources, directories,
-- extensions) has none.
data Build = Build
    { buildOtherModules :: [ModuleName]
    , buildSourceDirs :: [Rooted Root]
    -- ^ Where its modules are looked for, in order.
    , buildLanguage :: Maybe Language
    , buildExtensions :: [Extension]
    -- ^ The legacy @extensions@ first, as the compiler is given both.
    , buildGhcOptions :: [String]
    , buildGhcProfOptions :: [String]
    , buildGhcSharedOptions :: [String]
    , buildGhcProfSharedOptions :: [String]
    , buildCppOptions :: [String]
    , buildCcOptions :: [String]
    , buildCxxOptions :: [String]
    , buildAsmOptions :: [String]
    , buildCmmOptions :: [String]
    , buildLdOptions :: [String]
    , buildHsc2hsOptions :: [String]
    , buildCSources :: [Rooted Root]
    , buildCxxSources :: [Rooted Root]
    , buildAsmSources :: [Rooted Root]
    , buildCmmSources :: [Rooted Root]
    , buildIncludeDirs :: [Rooted Root]
    , buildExtraLibraries :: [String]
    -- ^ Names, looked up along the search directories.
    , buildExtraLibrariesStatic :: [String]
    , buildExtraLibDirs :: [Rooted Root]
    , buildExtraLibDirsStatic :: [Rooted Root]
    , buildFrameworks :: [String]
    , buildFrameworkDirs :: [Rooted Root]
    , buildInstallIncludes :: [String]
    -- ^ The headers a library installs for its dependents, by name.
    , buildToolNames :: [String]
    -- ^ The executables it names in @build-tool-depends@, then the
    -- programs a legacy @build-tools@ names.
    }
    deriving (Eq, Show, Generic)

instance Binary Build

instance Package (UnitOf file) where
    packageId = unitPackageId

instance HasUnitId (UnitOf file) where
    installedUnitId = unitId

instance HasConfiguredId (UnitOf file) where
    configuredId unit = ConfiguredId (unitPackageId unit) (Just (unitMainComponent unit)) (unitComponentId unit)

instance IsNode (UnitOf file) where
    type Key (UnitOf file) = UnitId
    nodeKey = unitId
    nodeNeighbors = unitNeighbours

--------------------------------------------------------------------------------
-- Changing it

-- | The unit with what this invocation asks of it, and what follows from
-- that: whether it registers a library.
setTargets :: Targets -> UnitOf file -> UnitOf file
setTargets targets unit = settle unit{unitTargets = targets}

-- | A whole-package unit with these parts, and what follows from them:
-- its dependencies and its edges. A unit that is a component is left as
-- it is.
setParts :: Parts -> UnitOf file -> UnitOf file
setParts parts unit = case unitScope unit of
    WholePackage _ -> settle unit{unitScope = WholePackage parts}
    OneComponent _ -> unit

-- | The fields that follow from the scope and the targets, made again
-- from them. A component's dependencies are its own, and stay.
settle :: UnitOf file -> UnitOf file
settle unit = case unitScope unit of
    OneComponent cname ->
        unit{unitRegisters = isLibrary cname && buildsLibrary}
    WholePackage parts ->
        unit
            { unitLibraries = ordNub (CD.nonSetupDeps (partLibraries parts))
            , unitTools = map confInstId (CD.nonSetupDeps (partTools parts))
            , unitSetupLibraries = CD.setupDeps (partLibraries parts)
            , -- Without repeats, which the plan's graph does not take.
              unitNeighbours = ordNub (fold (partOrder parts))
            , -- A library a target depends on registers the package
              -- too, and some Custom Setups fail to register a library
              -- they did not build, so not every package registers.
              unitRegisters =
                buildsLibrary
                    || any (dependsOnOwnLibrary parts) (buildTargets (unitTargets unit))
            }
  where
    -- No target means every component.
    buildsLibrary = case buildTargets (unitTargets unit) of
        [] -> unitHasLibrary unit
        targets -> any isLibrary targets
    isLibrary CLibName{} = True
    isLibrary _ = False
    dependsOnOwnLibrary parts cname =
        not (null (CD.select (== CD.componentNameToComponent cname) (partSelfLibrary parts)))

--------------------------------------------------------------------------------
-- Reading it

-- | Every unit a whole-package unit's components need built before them,
-- component by component: the libraries, the Setup's included, and the
-- tools.
partOrder :: Parts -> ComponentDeps [UnitId]
partOrder parts =
    fmap (map (newSimpleUnitId . confInstId)) (partLibraries parts)
        <> fmap (map (newSimpleUnitId . confInstId)) (partTools parts)

-- | The component a unit is, when it is one.
unitComponent :: UnitOf file -> Maybe ComponentName
unitComponent unit = case unitScope unit of
    OneComponent cname -> Just cname
    WholePackage _ -> Nothing

-- | The component a dependent names the unit by: its own, or the main
-- library for a package built whole, which may have more.
unitMainComponent :: UnitOf file -> ComponentName
unitMainComponent unit = case unitScope unit of
    OneComponent cname -> cname
    WholePackage _ -> CLibName LMainLibName

-- | The unit's component of this name.
unitComponentNamed :: UnitOf file -> ComponentName -> Maybe Component
unitComponentNamed unit cname =
    case [c | c <- unitComponents unit, componentName c == cname] of
        c : _ -> Just c
        [] -> Nothing

-- | The optional stanzas a whole-package unit is configured with. A
-- unit that is a component has none: its stanza is its component.
unitStanzas :: UnitOf file -> OptionalStanzaSet
unitStanzas unit = case unitScope unit of
    OneComponent _ -> mempty
    WholePackage parts -> partStanzas parts

-- | Nothing is asked of the unit: no build, no test run, no benchmark.
unitHasNoTargets :: UnitOf file -> Bool
unitHasNoTargets unit = null (buildTargets t) && null (testTargets t) && null (benchTargets t)
  where
    t = unitTargets unit

--------------------------------------------------------------------------------
-- Naming it

-- | A unit to a person: its unit id when asked, else its package with
-- its component in front, the main library and a package built whole
-- excepted: @exe:demo from demo-0.1@.
unitDisplayName :: Bool -> UnitOf file -> String
unitDisplayName withUnitId unit
    | withUnitId = prettyShow (unitId unit)
    | otherwise = component ++ prettyShow (unitPackageId unit)
  where
    component = case unitScope unit of
        WholePackage _ -> ""
        OneComponent (CLibName LMainLibName) -> ""
        OneComponent cname -> prettyShow cname ++ " from "

-- | The unit's component as the plan's report shows it, 'Nothing' for a
-- package built whole.
unitComponentLabel :: UnitOf file -> Maybe String
unitComponentLabel = fmap prettyShow . unitComponent

-- | A target as a Setup executable's command line names it.
showTarget :: PackageId -> ComponentName -> String
showTarget pkgid = BuildTarget.showBuildTarget pkgid . BuildTarget.BuildTargetComponent
