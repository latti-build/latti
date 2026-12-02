{-# LANGUAGE NamedFieldPuns #-}

-- | What a unit's commands are rendered in (DESIGN.md §8, "Analysis
-- yields a provider; there is no configure step"): the configured unit
-- with what its analysis knows that the plan does not. The compiler and
-- the programs of the build environment, the unit's directories and
-- package dbs, the records of its dependencies from their providers, and
-- its components as linked, each with what @pkg-config@ says and what a
-- Configure package's script wrote joined to its fields.
--
-- 'unitSetting' assembles it; "Latti.Analysis.Ghc",
-- "Latti.Analysis.Compile", "Latti.Analysis.ExtraSources" and
-- "Latti.Analysis.Link" read it. A path here is spelled as the steps of
-- a component spell theirs: relative to the package's sources, or
-- absolute ("Latti.Analysis.Component").
module Latti.Analysis.Setting (
    Setting (..),
    Target (..),
    unitSetting,
    spell,

    -- * Directories
    buildDirectory,
    componentBuildDirectory,
    componentAutogenDirectory,
    packageAutogenDirectory,

    -- * Ways
    buildWays,
    isLibrary,
) where

import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..))
import Latti.Analysis.Linked (Linked (..), linked)
import Latti.ConcretePlan (BuildEnvironment (..), ConcreteUnit (..))
import qualified Latti.Package as Model
import Latti.Path (Rooted (..), pathText, segments)
import Latti.Provider (unitBuildOptions, unitDistDirectory)
import Latti.Root (Root (..))
import Latti.Unit (Unit, UnitOf (..), unitModel)
import qualified Latti.Unit as Unit
import Latti.Unit.Model (componentsWith, searchDirs)

import Distribution.Package (PackageId, UnitId, installedDepends, newSimpleUnitId, packageId)
import qualified Distribution.PackageDescription as PD
import Distribution.Pretty (prettyShow)
import Distribution.Simple.BuildWay (BuildWay (..))
import Distribution.Simple.Compiler (Compiler, PackageDBStackCWD, compilerExtensions)
import qualified Distribution.Simple.InstallDirs as InstallDirs
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.Program (ProgramDb, gccProgram, gppProgram, ldProgram, lookupProgram, programOverrideArgs, programPath)
import Distribution.Simple.Utils (ordNub)
import Distribution.System (Platform)
import Distribution.Types.ComponentLocalBuildInfo (ComponentLocalBuildInfo)
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Types.PkgconfigName (PkgconfigName, mkPkgconfigName)
import Distribution.Types.UnqualComponentName (mkUnqualComponentName, unUnqualComponentName)
import Distribution.Utils.Generic (fromUTF8BS, toUTF8BS)
import Distribution.Utils.Path (getSymbolicPath)
import Distribution.Verbosity (VerbosityLevel)

import qualified Data.ByteString.Short as SBS
import Language.Haskell.Extension (Extension)
import Data.List (intercalate)
import Data.Map (Map)
import qualified Data.Map as Map
import qualified Data.Set as Set
import System.FilePath ((</>))

-- | Everything a unit's commands read beyond the action itself.
data Setting = Setting
    { settingCompiler :: Compiler
    , settingPlatform :: Platform
    , settingExtensions :: Map Extension (Maybe String)
    -- ^ The compiler's flag for each extension it knows, or none for one
    -- that is always on.
    , settingToolVerbosity :: VerbosityLevel
    -- ^ How chatty the tools are: GHC gets at most 'Normal'.
    , settingBuildOptions :: BuildOptions
    -- ^ The profile's build options, less what the compiler cannot do.
    , settingPackageDBs :: PackageDBStackCWD
    -- ^ The unit's db stack: the environment's, then its dependencies'.
    , settingCCompiler :: Maybe FilePath
    -- ^ The C compiler GHC is told to use (@-pgmc@).
    , settingCxxCompiler :: Maybe FilePath
    -- ^ The C++ compiler GHC is told to use (@-pgmcxx@).
    , settingLinkerArgs :: [String]
    -- ^ The linker's options given on the command line, which a
    -- program's link passes on.
    , settingDistDirectory :: FilePath
    -- ^ The unit's build directory, relative to its sources where it is
    -- below them.
    , settingPackageId :: PackageId
    , settingInstallDirs :: InstallDirs.InstallDirTemplates
    -- ^ The unit's install directories, which a whole-package unit's
    -- runtime paths name its own libraries by.
    , settingTargets :: [Target]
    -- ^ Every component of the unit the model holds: one, or every
    -- enabled component of a package built whole.
    , settingDependencies :: InstalledPackageIndex
    -- ^ The records of the libraries the unit's components depend on,
    -- and of theirs, from their providers.
    }

-- | A component of the unit as its commands are rendered: what the unit
-- holds of it, with what the analysis joins, and how it is linked.
data Target = Target
    { targetComponent :: Unit.Component
    , targetLinked :: Linked
    }

-- | Whether the target is a library.
isLibrary :: Target -> Bool
isLibrary target = case Unit.componentKind (targetComponent target) of
    Unit.Library{} -> True
    _ -> False

-- | The setting of a unit, from the build environment, how chatty its
-- tools are and its programs, the index of its dependency closure
-- ('Latti.Provider.dependencyIndex'), what its configure script wrote,
-- if it has one, and its components as Cabal's Backpack configure
-- linked them.
--
-- A component's fields are the unit's, then what @pkg-config@ says of
-- its @pkgconfig-depends@, as Cabal's configure adds it; a Configure
-- package's @.buildinfo@ goes before the main library's and each
-- executable's, as Cabal's @updatePackageDescription@ puts it.
unitSetting ::
    BuildEnvironment ->
    VerbosityLevel ->
    ProgramDb ->
    ConcreteUnit ->
    InstalledPackageIndex ->
    Maybe Model.BuildInfo ->
    [ComponentLocalBuildInfo] ->
    Setting
unitSetting env toolLevel progdb concrete@ConcreteUnit{unitConfigured = unit, unitInstallDirs, unitPackageDBStack} index buildinfo clbis =
    Setting
        { settingCompiler = pkgConfigCompiler (envShared env)
        , settingPlatform = pkgConfigPlatform (envShared env)
        , settingExtensions = Map.fromList (compilerExtensions (pkgConfigCompiler (envShared env)))
        , settingToolVerbosity = toolLevel
        , settingBuildOptions = unitBuildOptions env progdb concrete
        , settingPackageDBs = unitPackageDBStack
        , settingCCompiler = programPath <$> lookupProgram gccProgram progdb
        , settingCxxCompiler = programPath <$> lookupProgram gppProgram progdb
        , settingLinkerArgs = maybe [] programOverrideArgs (lookupProgram ldProgram progdb)
        , settingDistDirectory = getSymbolicPath (unitDistDirectory concrete)
        , settingPackageId = packageId unit
        , settingInstallDirs = fmap InstallDirs.toPathTemplate unitInstallDirs
        , settingTargets = targets
        , settingDependencies = dependencyClosure index (map targetLinked targets)
        }
  where
    targets =
        [ Target{targetComponent = component, targetLinked = l}
        | l <- map linked clbis
        , component <- [c | c <- components, Unit.componentName c == linkedName l]
        ]
    components = componentsWith joined (packageId unit) (unitProfile unit) (unitScope unit) (unitModel unit)

    joined :: ComponentName -> Model.BuildFields -> Model.BuildFields
    joined cname fields = configured cname (fields <> pkgConfigFields (envPkgConfigBuildInfo env) fields)

    configured :: ComponentName -> Model.BuildFields -> Model.BuildFields
    configured cname fields = case (buildinfo, cname) of
        (Just info, CLibName LMainLibName) -> maybe fields (<> fields) (Model.buildInfoLibrary info)
        (Just info, CExeName name) ->
            foldr
                (\(n, more) rest -> if exeName n == name then more <> rest else rest)
                fields
                (Model.buildInfoExecutables info)
        _ -> fields
    exeName (Model.ComponentName n) = mkUnqualComponentName (fromUTF8BS (SBS.fromShort n))

-- | What @pkg-config@ says about a component's @pkgconfig-depends@, as
-- build fields: the include and library directories, the libraries and
-- the options its flags give ('Latti.ConcretePlan.queryPkgConfig').
-- Nothing for a component that names none.
pkgConfigFields :: Map [PkgconfigName] PD.BuildInfo -> Model.BuildFields -> Model.BuildFields
pkgConfigFields table fields
    | null key = mempty
    | Just bi <- Map.lookup key table =
        mempty
            { Model.includeDirs = searchDirs (map getSymbolicPath (PD.includeDirs bi))
            , Model.extraLibraries = map bytes (PD.extraLibs bi)
            , Model.extraLibDirs = searchDirs (map getSymbolicPath (PD.extraLibDirs bi))
            , Model.extraLibrariesStatic = map bytes (PD.extraLibsStatic bi)
            , Model.extraLibDirsStatic = searchDirs (map getSymbolicPath (PD.extraLibDirsStatic bi))
            , Model.ccOptions = map bytes (PD.ccOptions bi)
            , Model.ldOptions = map bytes (PD.ldOptions bi)
            }
    -- The unit's projection fails first, with what is missing
    -- ("Latti.Provider").
    | otherwise = mempty
  where
    -- 'Latti.ConcretePlan.pkgConfigKey', of the model's fields.
    key = ordNub [mkPkgconfigName (fromUTF8BS (SBS.fromShort n)) | Model.PkgconfigDependency n _ <- Model.pkgconfigDepends fields]
    bytes = SBS.toShort . toUTF8BS

-- | The records the unit's components reach: from what each depends on
-- (an instantiated library also on its indefinite unit), through the
-- records' own dependencies, leaving out the unit's own components.
-- This is the index Cabal's Backpack configure leaves for the build, the
-- closure of its ready components in the records it was given. A unit id
-- the index lacks is left out: Cabal's closure fails there, and the
-- dependency's analysis fails first.
dependencyClosure :: InstalledPackageIndex -> [Linked] -> InstalledPackageIndex
dependencyClosure index components = go mempty (filter (`Set.notMember` internal) (concatMap dependencies components))
  where
    internal = Set.fromList (map linkedUnitId components)
    dependencies l =
        [ newSimpleUnitId (linkedComponentId l)
        | not (linkedIndefinite l)
        , not (null (linkedInstantiation l))
        ]
            ++ linkedLibraries l
            ++ linkedTools l
    go :: InstalledPackageIndex -> [UnitId] -> InstalledPackageIndex
    go done [] = done
    go done (uid : rest)
        | Just _ <- PackageIndex.lookupUnitId done uid = go done rest
        | Just ipi <- PackageIndex.lookupUnitId index uid =
            go (PackageIndex.insert ipi done) (installedDepends ipi ++ rest)
        | otherwise = go done rest

-- | A path of the unit as a step spells it: one of the package's
-- sources relative to them, its segments joined by @/@ and @.@ for the
-- directory itself, as the package model renders it; a directory of the
-- system as written.
spell :: Rooted Root -> FilePath
spell (Rooted root rel) = case root of
    Unrooted path -> path
    _ -> case segments rel of
        [] -> "."
        parts -> intercalate "/" (map pathText parts)

--------------------------------------------------------------------------------
-- Directories

-- | @build/@ under the unit's build directory.
buildDirectory :: Setting -> FilePath
buildDirectory setting = settingDistDirectory setting </> "build"

-- | A component's directory under 'buildDirectory': none for the main
-- library, the component's name for any other, and the unit id for an
-- instantiated library.
componentBuildDirectory :: Setting -> Linked -> FilePath
componentBuildDirectory setting l =
    (buildDirectory setting </>) $
        case linkedName l of
            CLibName LMainLibName
                | instantiated -> prettyShow (linkedUnitId l)
                | otherwise -> ""
            CLibName (LSubLibName s)
                | instantiated -> prettyShow (linkedUnitId l)
                | otherwise -> unUnqualComponentName s
            CFLibName s -> unUnqualComponentName s
            CExeName s -> unUnqualComponentName s
            CTestName s -> unUnqualComponentName s
            CBenchName s -> unUnqualComponentName s
  where
    instantiated = prettyShow (linkedUnitId l) /= prettyShow (linkedComponentId l)

-- | Where a component's generated modules and header are.
componentAutogenDirectory :: Setting -> Linked -> FilePath
componentAutogenDirectory setting l = componentBuildDirectory setting l </> "autogen"

-- | Where the modules generated for the whole package are.
packageAutogenDirectory :: Setting -> FilePath
packageAutogenDirectory setting = buildDirectory setting </> "global-autogen"

--------------------------------------------------------------------------------
-- Ways

-- | The ways the build options want: a library's, given whether it is
-- indefinite, in the order they are built; a program's.
buildWays :: BuildOptions -> (Bool -> [BuildWay], BuildWay)
buildWays opts = (wantedLibWays, wantedExeWay)
  where
    wantedLibWays isIndef =
        [ProfDynWay | withProfLibShared opts && not isIndef]
            <> [ProfWay | withProfLib opts]
            <> [DynWay | withSharedLib opts && not isIndef]
            <> [StaticWay | withVanillaLib opts || withStaticLib opts]

    wantedExeWay =
        case (withDynExe opts, withProfExe opts) of
            (True, True) -> ProfDynWay
            (True, False) -> DynWay
            (False, True) -> ProfWay
            (False, False) -> StaticWay
