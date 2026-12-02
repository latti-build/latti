{-# LANGUAGE LambdaCase #-}

-- | The project configuration applied to one package (DESIGN.md §12):
-- the options its units are built with, their 'Profile'.
--
-- The configuration has three layers of package options: one for every
-- package, one for the workspace packages, and one per package named in
-- it, merged in that order ('Layers'). Most options of a package are its
-- own layers' values, or a default; the library ways are not. A package
-- is built with shared, profiling or profiling-shared libraries when it
-- asks for them, or when a package that depends on it does, since a
-- library built one way can link only with libraries built that way
-- ('Ways'). And what the configuration asks for is then adjusted to
-- what the compiler can do, with a warning for each adjustment.
module Latti.Unit.Profile (
    -- * The configuration's layers
    Layers (..),
    isWorkspacePackage,

    -- * The library ways
    Ways,
    libraryWays,

    -- * A package's profile
    PackageProfile (..),
    packageProfile,
    stanzasRequested,
) where

import Control.Monad (when)
import Data.Foldable (toList)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Set (Set)
import qualified Data.Set as Set
import Text.PrettyPrint (text)

import qualified Distribution.PackageDescription as PD
import Distribution.Package (Package (..), PackageId, PackageName, packageName)
import Distribution.Simple.BuildWay (BuildWay (..))
import Distribution.Simple.Compiler (
    Compiler,
    CompilerFlavor (GHC),
    DebugInfoLevel (NoDebugInfo),
    OptimisationLevel (NormalOptimisation),
    ProfDetailLevel (ProfDetailDefault),
    compilerFlavor,
    dynamicSupported,
    profilingDynamicSupported,
    profilingDynamicSupportedOrUnknown,
    profilingVanillaSupported,
 )
import qualified Distribution.Simple.Configure as Cabal
import qualified Distribution.Simple.GHC as GHC
import Distribution.Simple.Program (
    ConfiguredProgram (..),
    Program,
    ProgramDb,
    addKnownPrograms,
    builtinPrograms,

    lookupKnownProgram,
    lookupProgram,
    programNormaliseArgs,
    programVersion,
 )
import Distribution.Simple.Program.Db (configuredPrograms)
import Distribution.Simple.Setup (DumpBuildInfo (NoDumpBuildInfo), Flag, flagToMaybe, fromFlagOrDefault)
import Distribution.Solver.Types.OptionalStanza (OptionalStanza (..), OptionalStanzaMap, optStanzaTabulate)
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Utils.LogProgress (LogProgress, warnProgress)
import Distribution.Utils.NubList (NubList, fromNubList)
import Distribution.Version (Version)

import Distribution.Client.ProjectConfig.Types (MapLast (..), MapMappend (..), PackageConfig (..))

import qualified Latti.Package as Model
import Latti.Unit (Profile (..), TestSettings (..))

-- | The package options of the project configuration, by layer.
data Layers = Layers
    { allPackagesOptions :: PackageConfig
    , workspaceOptions :: PackageConfig
    -- ^ Applies to the workspace packages at a path.
    , namedOptions :: Map PackageName PackageConfig
    , workspacePackages :: Set PackageId
    -- ^ The packages the workspace layer applies to.
    }

-- | The package is one the workspace layer applies to.
isWorkspacePackage :: Package pkg => Layers -> pkg -> Bool
isWorkspacePackage layers pkg = Set.member (packageId pkg) (workspacePackages layers)

-- | An option of a package: its layers merged.
option :: (Monoid m, Package pkg) => Layers -> pkg -> (PackageConfig -> m) -> m
option layers pkg f = everyPackage <> workspace <> named
  where
    everyPackage = f (allPackagesOptions layers)
    workspace
        | isWorkspacePackage layers pkg = f (workspaceOptions layers)
        | otherwise = mempty
    named = maybe mempty f (Map.lookup (packageName pkg) (namedOptions layers))

optionFlag :: Layers -> PackageId -> a -> (PackageConfig -> Flag a) -> a
optionFlag layers pkgid def f = fromFlagOrDefault def (option layers pkgid f)

optionMaybe :: Layers -> PackageId -> (PackageConfig -> Flag a) -> Maybe a
optionMaybe layers pkgid f = flagToMaybe (option layers pkgid f)

optionNubList :: Ord a => Layers -> PackageId -> (PackageConfig -> NubList a) -> [a]
optionNubList layers pkgid f = fromNubList (option layers pkgid f)

optionMapLast :: Ord k => Layers -> PackageId -> (PackageConfig -> MapLast k v) -> Map k v
optionMapLast layers pkgid f = getMapLast (option layers pkgid f)

optionMapMappend :: (Ord k, Monoid v) => Layers -> PackageId -> (PackageConfig -> MapMappend k v) -> Map k v
optionMapMappend layers pkgid f = getMapMappend (option layers pkgid f)

-- | An option with a variant for executables and libraries both, and a
-- variant for libraries alone, which takes both into account: the
-- executables' value and the libraries'.
optionLibExe :: Layers -> PackageId -> a -> (PackageConfig -> Flag a) -> (PackageConfig -> Flag a) -> (a, a)
optionLibExe layers pkgid def both lib =
    ( fromFlagOrDefault def bothFlag
    , fromFlagOrDefault def (bothFlag <> option layers pkgid lib)
    )
  where
    bothFlag = option layers pkgid both

--------------------------------------------------------------------------------
-- The library ways

-- | The packages built with shared, profiling and profiling-shared
-- libraries.
data Ways = Ways
    { waysShared :: Set PackageId
    , waysProfiling :: Set PackageId
    , waysProfilingShared :: Set PackageId
    }

-- | The packages of a plan built with each library way: those that ask
-- for it, and every package they depend on.
libraryWays ::
    Compiler ->
    Layers ->
    -- | The plan's packages that have a property, and those they depend
    -- on through library dependencies.
    ((PackageId -> Bool) -> Set PackageId) ->
    Ways
libraryWays compiler layers closed =
    -- A package that turns a way off while one depending on it asks for
    -- it gets it anyway.
    Ways
        { waysShared = closed (needsSharedLib compiler layers)
        , waysProfiling = closed (needsProfilingLib compiler layers)
        , waysProfilingShared = closed (needsProfilingSharedLib compiler layers)
        }

-- | The compiler can build libraries this way; when it does not say, it
-- is taken to.
canBuild :: (Compiler -> Maybe Bool) -> Compiler -> Bool
canBuild supported = fromMaybe True . supported

canBuildShared, canBuildProfiling, canBuildProfilingShared :: Compiler -> Bool
canBuildShared = canBuild dynamicSupported
canBuildProfiling = canBuild profilingVanillaSupported
canBuildProfilingShared = canBuild profilingDynamicSupported

-- | The way a GHC builds by default, when it can.
defaultWay :: BuildWay -> (Compiler -> Bool) -> Compiler -> Bool
defaultWay way can compiler = case compilerFlavor compiler of
    GHC -> GHC.compilerBuildWay compiler == way && can compiler
    _ -> False

needsSharedLib :: Compiler -> Layers -> PackageId -> Bool
needsSharedLib compiler layers pkgid =
    fromMaybe (defaultWay DynWay canBuildShared compiler) $ case optionMaybe layers pkgid packageConfigSharedLib of
        -- Asked for, or refused.
        Just v -> Just v
        Nothing -> case optionMaybe layers pkgid packageConfigDynExe of
            -- A dynamic executable needs shared libraries, but for a
            -- profiled one, which needs profiling-shared ones when the
            -- compiler can build them.
            Just True -> case optionMaybe layers pkgid packageConfigProf of
                Just True | canBuildProfilingShared compiler -> Nothing
                _ -> Just True
            -- A static executable does not turn them off: something
            -- else may need them.
            _ -> Nothing

needsProfilingLib :: Compiler -> Layers -> PackageId -> Bool
needsProfilingLib compiler layers pkgid =
    fromFlagOrDefault
        (defaultWay ProfWay canBuildProfiling compiler)
        (option layers pkgid packageConfigProf <> option layers pkgid packageConfigProfLib)

needsProfilingSharedLib :: Compiler -> Layers -> PackageId -> Bool
needsProfilingSharedLib compiler layers pkgid =
    fromMaybe (defaultWay ProfDynWay canBuildProfilingShared compiler) $ case optionMaybe layers pkgid packageConfigProfShared of
        Just v -> Just v
        -- A profiled dynamic executable needs them.
        Nothing -> case (optionMaybe layers pkgid packageConfigDynExe, optionMaybe layers pkgid packageConfigProf) of
            (Just True, Just True) | canBuildProfilingShared compiler -> Just True
            _ -> Nothing

--------------------------------------------------------------------------------
-- A package's profile

-- | What the configuration makes of one package.
data PackageProfile = PackageProfile
    { profile :: Profile
    , profileProgramArgsNormalised :: Map String [String]
    -- ^ The programs' arguments normalised for the programs' versions
    -- ('programNormaliseArgs'), so that two lists that mean the same
    -- compare equal: what the unit id hashes. The programs are given
    -- them as written.
    , profileWarnings :: LogProgress ()
    -- ^ A library way the compiler cannot build, and each option the
    -- compiler made the configuration give up.
    }

-- | The profile of a package's units.
packageProfile ::
    Compiler ->
    -- | The compiler's programs, configured.
    ProgramDb ->
    Layers ->
    Ways ->
    PackageId ->
    -- | The package as Cabal's description has it, for the programs'
    -- normalisation of their arguments.
    PD.PackageDescription ->
    PackageProfile
packageProfile compiler programs layers ways pkgid description =
    PackageProfile
        { profile =
            Profile
                { profileBuildOptions = buildOptions
                , profileDumpBuildInfo = optFlag NoDumpBuildInfo packageConfigDumpBuildInfo
                , -- The configuration's program paths only: where the
                  -- compiler's programs are is the build environment's,
                  -- whose paths override these.
                  profileProgramPaths = optionMapLast layers pkgid packageConfigProgramPaths
                , profileProgramArgs = programArgs
                , profileProgramPathExtra = optionNubList layers pkgid packageConfigProgramPathExtra
                , profileConfigureArgs = optList packageConfigConfigureArgs
                , profileExtraLibDirs = optList packageConfigExtraLibDirs
                , profileExtraLibDirsStatic = optList packageConfigExtraLibDirsStatic
                , profileExtraFrameworkDirs = optList packageConfigExtraFrameworkDirs
                , profileExtraIncludeDirs = optList packageConfigExtraIncludeDirs
                , profileProgPrefix = optMaybe packageConfigProgPrefix
                , profileProgSuffix = optMaybe packageConfigProgSuffix
                , profileTests =
                    TestSettings
                        { testsMachineLog = optMaybe packageConfigTestMachineLog
                        , testsHumanLog = optMaybe packageConfigTestHumanLog
                        , testsShowDetails = optMaybe packageConfigTestShowDetails
                        , testsKeepTix = optFlag False packageConfigTestKeepTix
                        , testsWrapper = optMaybe packageConfigTestWrapper
                        , testsFailWhenNone = optFlag False packageConfigTestFailWhenNoTestSuites
                        , testsOptions = optList packageConfigTestTestOptions
                        }
                }
        , profileProgramArgsNormalised = normaliseProgramArgs programs description programArgs
        , profileWarnings = do
            wayWarnings compiler layers pkgid
            mapM_ (warnProgress . text) (Cabal.buildOptionsAdjustmentWarnings compiler asked buildOptions)
        }
  where
    optFlag :: a -> (PackageConfig -> Flag a) -> a
    optFlag = optionFlag layers pkgid
    optMaybe :: (PackageConfig -> Flag a) -> Maybe a
    optMaybe = optionMaybe layers pkgid
    optList :: (PackageConfig -> [a]) -> [a]
    optList = option layers pkgid

    (asked, buildOptions) = packageBuildOptions compiler programs layers ways pkgid

    workspace = isWorkspacePackage layers pkgid

    -- The compiler's configured arguments, then the configuration's.
    -- Every GHC invocation starts from @-hide-all-packages@, a Setup's
    -- own too (cabal issue #4010), and a dependency's ends with @-w@
    -- (DESIGN.md §12): after every other option of the unit, which the
    -- program's override arguments are, so that neither its
    -- @ghc-options@ nor the project's turn its warnings back on. In
    -- Setup mode it is the last @--ghc-option@.
    programArgs =
        capWarnings . Map.insertWith (++) "ghc" ["-hide-all-packages"] $
            Map.unionWith
                (++)
                ( Map.fromList
                    [ (programId prog, args)
                    | prog <- configuredPrograms programs
                    , let args = programOverrideArgs (withHaddock prog)
                    , not (null args)
                    ]
                )
                (optionMapMappend layers pkgid packageConfigProgramArgs)
    capWarnings
        | workspace = id
        | otherwise = Map.insertWith (flip (++)) "ghc" ["-w"]

    -- @documentation: True@ compiles with @-haddock@.
    withHaddock prog
        | programId prog == "ghc" && optFlag False packageConfigDocumentation =
            prog{programOverrideArgs = "-haddock" : programOverrideArgs prog}
        | otherwise = prog

-- | The build options a package's configuration asks for, and those the
-- compiler and its programs can give it ('Cabal.adjustBuildOptions').
packageBuildOptions :: Compiler -> ProgramDb -> Layers -> Ways -> PackageId -> (LBC.BuildOptions, LBC.BuildOptions)
packageBuildOptions compiler programs layers ways pkgid = (asked, Cabal.adjustBuildOptions compiler programs asked)
  where
    optFlag :: a -> (PackageConfig -> Flag a) -> a
    optFlag = optionFlag layers pkgid

    asked =
        LBC.BuildOptions
            { withVanillaLib = optFlag True packageConfigVanillaLib
            , withSharedLib = canBuildShared compiler && Set.member pkgid (waysShared ways)
            , withStaticLib = optFlag False packageConfigStaticLib
            , -- Not when the executable is profiled and the compiler
              -- cannot build profiled dynamic code.
              withDynExe = optFlag False packageConfigDynExe && (profilingDynamicSupportedOrUnknown compiler || not profExe)
            , withFullyStaticExe = optFlag False packageConfigFullyStaticExe
            , withGHCiLib = optFlag False packageConfigGHCiLib
            , withProfExe = profExe
            , withProfLib = canBuildProfiling compiler && Set.member pkgid (waysProfiling ways)
            , withProfLibShared = canBuildProfilingShared compiler && Set.member pkgid (waysProfilingShared ways)
            , withBytecodeLib = optFlag False packageConfigBytecodeLib
            , exeCoverage = optFlag False packageConfigCoverage
            , libCoverage = optFlag False packageConfigCoverage
            , withOptimization = optFlag NormalOptimisation packageConfigOptimization
            , splitObjs = optFlag False packageConfigSplitObjs
            , splitSections = optFlag False packageConfigSplitSections
            , stripLibs = optFlag False packageConfigStripLibs
            , stripExes = optFlag False packageConfigStripExes
            , withDebugInfo = optFlag NoDebugInfo packageConfigDebugInfo
            , relocatable = optFlag False packageConfigRelocatable
            , -- Crossed, as cabal-install has them: the libraries get the
              -- executables' detail and the other way round.
              withProfLibDetail = profExeDetail
            , withProfExeDetail = profLibDetail
            }
    profExe = optFlag False packageConfigProf
    (profExeDetail, profLibDetail) =
        optionLibExe layers pkgid ProfDetailDefault packageConfigProfDetail packageConfigProfLibDetail

-- | A warning for each library way the package asks for that the
-- compiler cannot build.
wayWarnings :: Compiler -> Layers -> PackageId -> LogProgress ()
wayWarnings compiler layers pkgid = do
    when
        (needsProfilingLib compiler layers pkgid && not (canBuildProfiling compiler))
        (warnProgress (text "Compiler does not support building p libraries, profiling is disabled"))
    when
        (needsSharedLib compiler layers pkgid && not (canBuildShared compiler))
        (warnProgress (text "Compiler does not support building dyn libraries, dynamic libraries are disabled"))
    when
        (needsProfilingSharedLib compiler layers pkgid && not (canBuildProfilingShared compiler))
        (warnProgress (text "Compiler does not support building p_dyn libraries, profiling dynamic libraries are disabled."))

-- | Each program's arguments normalised for its version as configured.
-- A program whose arguments normalise to none is left out.
normaliseProgramArgs :: ProgramDb -> PD.PackageDescription -> Map String [String] -> Map String [String]
normaliseProgramArgs programs description = Map.mapMaybeWithKey normalise
  where
    known = addKnownPrograms builtinPrograms programs

    normalise :: String -> [String] -> Maybe [String]
    normalise name args = nonEmpty $ case lookupKnownProgram name known of
        Just prog -> programNormaliseArgs prog (version prog) description args
        Nothing -> args

    nonEmpty [] = Nothing
    nonEmpty xs = Just xs

    version :: Program -> Maybe Version
    version prog = lookupProgram prog known >>= programVersion

-- | The test suites and the benchmarks the configuration asks for, or
-- refuses, or leaves alone. A package without one of the kind is asked
-- for none.
stanzasRequested :: Layers -> PackageId -> Model.Package -> OptionalStanzaMap (Maybe Bool)
stanzasRequested layers pkgid model = optStanzaTabulate $ \case
    TestStanzas -> listToMaybe [v | v <- toList tests, _ <- Model.packageTestSuites model]
    BenchStanzas -> listToMaybe [v | v <- toList benchmarks, _ <- Model.packageBenchmarks model]
  where
    tests = optionMaybe layers pkgid packageConfigTests
    benchmarks = optionMaybe layers pkgid packageConfigBenchmarks
