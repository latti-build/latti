{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | What a unit's components' GHC options are made from (DESIGN.md §8,
-- "Analysis yields a provider; there is no configure step"): the unit as
-- the plan has it, the build environment, and the providers of its
-- dependencies. 'unitOptions' assembles it; "Latti.Analysis.GhcOptions",
-- "Latti.Analysis.Compile", "Latti.Analysis.ExtraSources" and
-- "Latti.Analysis.Link" read it, and nothing of Cabal's
-- 'Distribution.Simple.LocalBuildInfo.LocalBuildInfo'.
--
-- The unit's components come in as Cabal's Backpack configure made them
-- (their 'ComponentLocalBuildInfo's: unit ids, includes, instantiation),
-- as the rest of the analysis takes them.
module Latti.Analysis.UnitOptions (
    UnitOptions (..),
    unitOptions,

    -- * Directories
    buildDirectory,
    componentBuildDirectory,
    componentAutogenDirectory,
    packageAutogenDirectory,

    -- * Ways
    buildWays,
) where

import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..))
import Latti.ConcretePlan (BuildEnvironment (..), ConcreteUnit (..))
import Latti.Unit (unitDescription)
import Latti.Provider (unitBuildOptions, unitDistDirectory)

import Distribution.Package (PackageId, UnitId, installedDepends, newSimpleUnitId, packageId)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.BuildWay (BuildWay (..))
import Distribution.Simple.Compiler (Compiler, PackageDBStackS)
import qualified Distribution.Simple.InstallDirs as InstallDirs
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.Program (ProgramDb, gccProgram, gppProgram, ldProgram, lookupProgram, programOverrideArgs, programPath)
import Distribution.System (Platform)
import Distribution.Types.ComponentLocalBuildInfo (ComponentLocalBuildInfo (..), componentIsIndefinite)
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Types.TargetInfo (TargetInfo (..))
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.Path
import Distribution.Verbosity (VerbosityLevel)

import qualified Data.Set as Set

-- | Everything a unit's components' GHC options read beyond the
-- component itself.
data UnitOptions = UnitOptions
    { optCompiler :: Compiler
    , optPlatform :: Platform
    , optToolVerbosity :: VerbosityLevel
    -- ^ How chatty the tools are: GHC gets at most 'Normal'.
    , optBuildOptions :: BuildOptions
    -- ^ The plan's build options, less what the compiler cannot do.
    , optPackageDBs :: PackageDBStackS Pkg
    -- ^ The unit's db stack: the environment's, then its dependencies'.
    , optCCompiler :: Maybe FilePath
    -- ^ The C compiler GHC is told to use (@-pgmc@).
    , optCxxCompiler :: Maybe FilePath
    -- ^ The C++ compiler GHC is told to use (@-pgmcxx@).
    , optLinkerArgs :: [String]
    -- ^ The linker's options given on the command line, which an
    -- executable's or foreign library's link passes on.
    , optDistDirectory :: SymbolicPath Pkg (Dir Dist)
    -- ^ The unit's build directory, relative to its sources.
    , optPackageId :: PackageId
    , optInstallDirs :: InstallDirs.InstallDirTemplates
    -- ^ The unit's install directories, which a whole-package unit's
    -- runtime paths name its own libraries by.
    , optComponents :: [TargetInfo]
    -- ^ Every component of the unit: one, or every enabled component of
    -- a package built whole.
    , optDependencies :: InstalledPackageIndex
    -- ^ The records of the libraries the unit's components depend on,
    -- and of theirs, from their providers.
    }

-- | The options of a unit, from its plan node, the build environment,
-- its programs and how chatty its tools are, its components, and the
-- index of its dependency closure ('Latti.Provider.dependencyIndex').
unitOptions ::
    BuildEnvironment ->
    VerbosityLevel ->
    ProgramDb ->
    ConcreteUnit ->
    InstalledPackageIndex ->
    [TargetInfo] ->
    UnitOptions
unitOptions env toolLevel progdb unit@ConcreteUnit{unitConfigured = elab, unitInstallDirs, unitPackageDBStack} index components =
    UnitOptions
        { optCompiler = pkgConfigCompiler (envShared env)
        , optPlatform = pkgConfigPlatform (envShared env)
        , optToolVerbosity = toolLevel
        , optBuildOptions = unitBuildOptions env progdb unit
        , optPackageDBs = map (fmap makeSymbolicPath) unitPackageDBStack
        , optCCompiler = programPath <$> lookupProgram gccProgram progdb
        , optCxxCompiler = programPath <$> lookupProgram gppProgram progdb
        , optLinkerArgs = maybe [] programOverrideArgs (lookupProgram ldProgram progdb)
        , optDistDirectory = unitDistDirectory unit
        , optPackageId = packageId (unitDescription elab)
        , optInstallDirs = fmap InstallDirs.toPathTemplate unitInstallDirs
        , optComponents = components
        , optDependencies = dependencyClosure index (map targetCLBI components)
        }

-- | The records the unit's components reach: from what each depends on
-- (an instantiated library also on its indefinite unit), through the
-- records' own dependencies, leaving out the unit's own components.
-- This is the index Cabal's Backpack configure leaves for the build, the
-- closure of its ready components in the records it was given. A unit id
-- the index lacks is left out: Cabal's closure fails there, and the
-- dependency's analysis fails first.
dependencyClosure :: InstalledPackageIndex -> [ComponentLocalBuildInfo] -> InstalledPackageIndex
dependencyClosure index clbis = go mempty (filter (`Set.notMember` internal) (concatMap dependencies clbis))
  where
    internal = Set.fromList (map componentUnitId clbis)
    dependencies clbi =
        [ newSimpleUnitId (componentComponentId clbi)
        | LibComponentLocalBuildInfo{componentInstantiatedWith = insts} <- [clbi]
        , not (componentIsIndefinite clbi)
        , not (null insts)
        ]
            ++ map fst (componentPackageDeps clbi)
            ++ componentExeDeps clbi
    go :: InstalledPackageIndex -> [UnitId] -> InstalledPackageIndex
    go done [] = done
    go done (uid : rest)
        | Just _ <- PackageIndex.lookupUnitId done uid = go done rest
        | Just ipi <- PackageIndex.lookupUnitId index uid =
            go (PackageIndex.insert ipi done) (installedDepends ipi ++ rest)
        | otherwise = go done rest

--------------------------------------------------------------------------------
-- Directories

-- | @build/@ under the unit's build directory.
buildDirectory :: UnitOptions -> SymbolicPath Pkg (Dir Build)
buildDirectory opts = optDistDirectory opts </> makeRelativePathEx "build"

-- | A component's directory under 'buildDirectory': none for the main
-- library, the component's name for any other, and the unit id for an
-- instantiated library.
componentBuildDirectory :: UnitOptions -> ComponentLocalBuildInfo -> SymbolicPath Pkg (Dir Build)
componentBuildDirectory opts clbi =
    (buildDirectory opts </>) $
        makeRelativePathEx $
            case componentLocalName clbi of
                CLibName LMainLibName ->
                    if prettyShow (componentUnitId clbi) == prettyShow (componentComponentId clbi)
                        then ""
                        else prettyShow (componentUnitId clbi)
                CLibName (LSubLibName s) ->
                    if prettyShow (componentUnitId clbi) == prettyShow (componentComponentId clbi)
                        then unUnqualComponentName s
                        else prettyShow (componentUnitId clbi)
                CFLibName s -> unUnqualComponentName s
                CExeName s -> unUnqualComponentName s
                CTestName s -> unUnqualComponentName s
                CBenchName s -> unUnqualComponentName s

-- | Where a component's generated modules and header are.
componentAutogenDirectory :: UnitOptions -> ComponentLocalBuildInfo -> SymbolicPath Pkg (Dir Source)
componentAutogenDirectory opts clbi = componentBuildDirectory opts clbi </> makeRelativePathEx "autogen"

-- | Where the modules generated for the whole package are.
packageAutogenDirectory :: UnitOptions -> SymbolicPath Pkg (Dir Source)
packageAutogenDirectory opts = buildDirectory opts </> makeRelativePathEx "global-autogen"

--------------------------------------------------------------------------------
-- Ways

-- | The ways the build options want: a library's, given whether it is
-- indefinite, in the order they are built; a foreign library's, given
-- whether it is linked dynamically; an executable's.
buildWays :: BuildOptions -> (Bool -> [BuildWay], Bool -> BuildWay, BuildWay)
buildWays opts = (wantedLibWays, wantedFLibWay, wantedExeWay)
  where
    wantedLibWays isIndef =
        [ProfDynWay | withProfLibShared opts && not isIndef]
            <> [ProfWay | withProfLib opts]
            <> [DynWay | withSharedLib opts && not isIndef]
            <> [StaticWay | withVanillaLib opts || withStaticLib opts]

    wantedFLibWay isDynFLib =
        case (isDynFLib, withProfExe opts) of
            (True, True) -> ProfDynWay
            (False, True) -> ProfWay
            (True, False) -> DynWay
            (False, False) -> StaticWay

    wantedExeWay =
        case (withDynExe opts, withProfExe opts) of
            (True, True) -> ProfDynWay
            (True, False) -> DynWay
            (False, True) -> ProfWay
            (False, False) -> StaticWay
