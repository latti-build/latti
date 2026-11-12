{-# LANGUAGE OverloadedStrings #-}

-- | Where the package model (@latti-package@, @DESIGN.md@ §2) becomes
-- @Cabal-syntax@'s 'PackageDescription': for resolution, the lock and the
-- check of a plan, which read a package configured
-- ('configuredDescription'), and for the inherited code that still reads
-- one, Cabal's Backpack configure and the @LocalBuildInfo@ that
-- "Latti.Provider" projects. A Configure package's @.buildinfo@ is read
-- by the model too ('readBuildInfo'), and becomes Cabal's
-- 'C.HookedBuildInfo', which Cabal's merge adds to that description.
--
-- A package is configured for one environment, every component of every
-- kind, and the configured package is rendered as the description
-- @finalizePD@ makes of the same file for the same flags, platform and
-- compiler. Unit ids and the exports are made from that description, so
-- the two must agree on every field the model holds;
-- @description-differential@ checks that they do.
--
-- This module and that check are the only places that turn the model into
-- @Cabal-syntax@'s description.
module Latti.PackageDescription (
    -- * Configuring
    ConfiguredPackage (..),
    Configured (..),
    configurePackage,
    environmentFor,
    configuredDescription,
    renderConfigureError,
    configuredPkgconfigDepends,
    configuredFields,
    requiredPrograms,
    cabalSpecVersion,

    -- * Cabal's description
    toPackageDescription,
    joinedDependencies,
    cabalMixin,
    cabalPackageName,
    renderPackagePath,
    renderSourceFile,

    -- * A Configure package's @.buildinfo@
    readBuildInfo,
    hookedBuildInfo,
) where

import Data.Bifunctor (first)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.ByteString.Short (ShortByteString)
import qualified Data.ByteString.Short as SBS
import Data.List (intercalate)
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (fromMaybe)
import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Map.Strict as Map
import Data.String (fromString)
import qualified Data.Set as Set

import Distribution.CabalSpecVersion (CabalSpecVersion, cabalSpecFromVersionDigits)
import Distribution.Compiler (CompilerId (..), PerCompilerFlavor (..))
import qualified Distribution.Compat.NonEmptySet as NES
import qualified Distribution.License as CL
import Distribution.Parsec (Parsec, parsec, runParsecParser', simpleParsec)
import Distribution.Parsec.FieldLineStream (fieldLineStreamFromBS)
import Distribution.Pretty (prettyShow)
import qualified Distribution.SPDX as SPDX
import Distribution.System (Platform (..))
import qualified Distribution.Types.Benchmark as C
import qualified Distribution.Types.ComponentName as C
import qualified Distribution.Types.ComponentRequestedSpec as C
import qualified Distribution.Types.BenchmarkInterface as C
import qualified Distribution.Types.BenchmarkType as C
import qualified Distribution.Types.BuildInfo as C
import qualified Distribution.Types.BuildType as C
import qualified Distribution.Types.Dependency as C
import Distribution.Types.DependencyMap (fromDepMap, toDepMap)
import qualified Distribution.Types.ExeDependency as C
import qualified Distribution.Types.Executable as C
import qualified Distribution.Types.ExecutableScope as C
import Distribution.Types.Flag (FlagAssignment, lookupFlagAssignment, mkFlagName)
import qualified Distribution.Types.HookedBuildInfo as C
import qualified Distribution.Types.IncludeRenaming as C
import qualified Distribution.Types.LegacyExeDependency as C
import qualified Distribution.Types.Library as C
import qualified Distribution.Types.LibraryName as C
import qualified Distribution.Types.LibraryVisibility as C
import qualified Distribution.Types.Mixin as C
import qualified Distribution.Types.ModuleReexport as C
import qualified Distribution.Types.ModuleRenaming as C
import qualified Distribution.Types.PackageDescription as C
import qualified Distribution.Types.PackageId as C
import qualified Distribution.Types.PackageName as C
import qualified Distribution.Types.PkgconfigDependency as C
import qualified Distribution.Types.PkgconfigName as C
import qualified Distribution.Types.PkgconfigVersion as C
import qualified Distribution.Types.PkgconfigVersionRange as C
import qualified Distribution.Types.SetupBuildInfo as C
import qualified Distribution.Types.TestSuite as C
import qualified Distribution.Types.TestSuiteInterface as C
import qualified Distribution.Types.TestType as C
import qualified Distribution.Types.UnqualComponentName as C
import Distribution.Utils.Generic (fromUTF8BS, toUTF8BS)
import Distribution.Utils.Path (SymbolicPathX, unsafeMakeSymbolicPath)
import Distribution.Utils.ShortText (ShortText, toShortText)
import qualified Distribution.Version as C
import qualified Distribution.ModuleName as C (ModuleName)
import Language.Haskell.Extension (classifyExtension, classifyLanguage)

import Latti.Package
import Latti.Package.Configure
import Latti.Package.Parse (latestSpec)
import qualified Latti.Package.Parse as Parse (readBuildInfo)

-- | Every component of a package, of every kind, configured for one
-- environment, by kind and in the order of the file. A component that
-- is not buildable there is kept, with 'buildable' false, as
-- @finalizePD@ keeps it.
--
-- There are no requested components. @finalizePD@ takes them, but only
-- to narrow the dependencies whose satisfiability it checks; latti calls
-- it with every dependency satisfiable, so its description has every
-- component, enabled or not, and the readers ask whether one is enabled.
data ConfiguredPackage = ConfiguredPackage
    { configuredPackage :: Package
    -- ^ The package configured, for its own fields.
    , configuredLibrary :: Maybe (Configured LibraryFields)
    , configuredSublibraries :: [(ComponentName, Configured LibraryFields)]
    , configuredExecutables :: [(ComponentName, Configured ExecutableFields)]
    , configuredTestSuites :: [(ComponentName, Configured TestFields)]
    , configuredBenchmarks :: [(ComponentName, Configured TestFields)]
    }
    deriving (Eq, Show)

-- | A component configured: its blocks that hold, joined, and the build
-- fields of each of those blocks, in order. @finalizePD@ joins the
-- dependencies of the blocks in a way of its own (see
-- 'toPackageDescription'), which needs them block by block.
data Configured a = Configured
    { configuredComponent :: Component a
    , configuredBlocks :: [BuildFields]
    }
    deriving (Eq, Show)

-- | The package for the environment, or everything wrong with it, each
-- error with its component.
configurePackage :: Environment -> Package -> Validation (NonEmpty (ComponentKind, ConfigureError)) ConfiguredPackage
configurePackage env pkg =
    ConfiguredPackage pkg
        <$> traverse (component (Library MainLibrary)) (packageLibrary pkg)
        <*> byName (Library . SubLibrary) (packageSublibraries pkg)
        <*> byName Executable (packageExecutables pkg)
        <*> byName TestSuite (packageTestSuites pkg)
        <*> byName Benchmark (packageBenchmarks pkg)
  where
    byName :: ComponentFields a => (ComponentName -> ComponentKind) -> [(ComponentName, [Guarded (Component a)])] -> Validation (NonEmpty (ComponentKind, ConfigureError)) [(ComponentName, Configured a)]
    byName kind = traverse (\(n, blocks) -> (,) n <$> component (kind n) blocks)
    component :: ComponentFields a => ComponentKind -> [Guarded (Component a)] -> Validation (NonEmpty (ComponentKind, ConfigureError)) (Configured a)
    component kind blocks = first (fmap ((,) kind)) $ case configure env blocks of
        Failure es -> Failure es
        -- Every condition is known to hold or not once the component is
        -- configured.
        Success c -> Success (Configured c [componentBuildFields x | Guarded cond x <- blocks, holds env cond == Success True])

-- | The environment @finalizePD@ configures for: the platform, the
-- compiler, and every flag the package declares, at its value in the
-- assignment or else at its default. A flag the package does not declare
-- is not in it, as @finalizePD@ does not assign one.
environmentFor :: Platform -> CompilerId -> FlagAssignment -> Package -> Environment
environmentFor (Platform arch os) (CompilerId flavor compilerVersion) assignment pkg =
    Environment
        { environmentOS = text (prettyShow os)
        , environmentArch = text (prettyShow arch)
        , environmentCompiler = text (prettyShow flavor)
        , environmentCompilerVersion = Version (C.versionNumbers compilerVersion)
        , environmentFlags =
            Map.fromList
                [ (name, fromMaybe (flagDefault f) (lookupFlagAssignment (mkFlagName (string n)) assignment))
                | f <- packageFlags pkg
                , let name@(FlagName n) = flagName f
                ]
        }

-- | The description @finalizePD@ makes of a package for a flag
-- assignment, platform and compiler: the package configured for
-- 'environmentFor' them, rendered by 'toPackageDescription'. Or why the
-- model cannot configure it, a line for each error with its component.
--
-- Resolution and the lock read it where they need a package's components
-- configured: which are buildable, and what each depends on.
configuredDescription :: Platform -> CompilerId -> FlagAssignment -> Package -> Either String C.PackageDescription
configuredDescription platform compiler assignment pkg =
    case configurePackage (environmentFor platform compiler assignment pkg) pkg of
        Success cp -> Right (toPackageDescription cp)
        Failure errors -> Left (intercalate "\n" (map renderConfigureError (NonEmpty.toList errors)))

-- | What is wrong with a component, in cabal's words for the component:
-- @executable foo: main-is ../foo.hs is outside the package@.
renderConfigureError :: (ComponentKind, ConfigureError) -> String
renderConfigureError (kind, e) = stanza ++ ": " ++ problem
  where
    stanza = case kind of
        Library MainLibrary -> "library"
        Library (SubLibrary n) -> "library " ++ name n
        Executable n -> "executable " ++ name n
        TestSuite n -> "test-suite " ++ name n
        Benchmark n -> "benchmark " ++ name n
    name (ComponentName n) = string n
    problem = case e of
        UnassignedFlag (FlagName f) -> "a condition names the flag " ++ string f ++ ", which the package does not declare"
        MainOutsidePackage f -> "main-is: " ++ renderSourceFile f ++ " is outside the package from every source directory"

-- | The @pkgconfig-depends@ names of a component configured, by cabal's
-- name for the component, in order: what @finalizePD@'s description has
-- in the component's 'C.pkgconfigDepends'. A foreign library, which the
-- model does not hold, has none.
configuredPkgconfigDepends :: ConfiguredPackage -> C.ComponentName -> [C.PkgconfigName]
configuredPkgconfigDepends cp cname =
    [ C.mkPkgconfigName (string n)
    | Just (fs, _) <- [configuredFields cp cname]
    , PkgconfigDependency n _ <- pkgconfigDepends fs
    ]

-- | The build fields of a component configured, by cabal's name for the
-- component: its blocks that hold joined, and each of those blocks. A
-- foreign library, which the model does not hold, has none.
configuredFields :: ConfiguredPackage -> C.ComponentName -> Maybe (BuildFields, [BuildFields])
configuredFields cp cname = case cname of
    C.CLibName C.LMainLibName -> fields <$> configuredLibrary cp
    C.CLibName (C.LSubLibName n) -> byName n (configuredSublibraries cp)
    C.CFLibName _ -> Nothing
    C.CExeName n -> byName n (configuredExecutables cp)
    C.CTestName n -> byName n (configuredTestSuites cp)
    C.CBenchName n -> byName n (configuredBenchmarks cp)
  where
    fields :: Configured a -> (BuildFields, [BuildFields])
    fields c = (componentBuildFields (configuredComponent c), configuredBlocks c)
    byName :: C.UnqualComponentName -> [(ComponentName, Configured a)] -> Maybe (BuildFields, [BuildFields])
    byName n cs = fields <$> lookup n [(componentName m, c) | (m, c) <- cs]

-- | The programs a package's components run that its plan does not
-- build, with the versions they may have: for each buildable component
-- the request enables, the build tools of other packages by their
-- executables' names, then what a legacy @build-tools@ names that is no
-- executable. What Cabal's configure requires on the search path.
requiredPrograms :: C.ComponentRequestedSpec -> ConfiguredPackage -> [C.LegacyExeDependency]
requiredPrograms requested cp =
    concat
        [ [ C.LegacyExeDependency (C.unUnqualComponentName (componentName e)) (versionRange r)
          | ExeDependency p e r <- buildToolDepends fields
          , p /= packageName (configuredPackage cp)
          ]
            ++ [C.LegacyExeDependency (string n) (versionRange r) | ProgramDependency n r <- buildToolPrograms fields]
        | (cname, fields) <- every
        , buildable fields
        , C.componentNameRequested requested cname
        ]
  where
    every =
        concat
            [ [(C.CLibName C.LMainLibName, build c) | Just c <- [configuredLibrary cp]]
            , [(C.CLibName (C.LSubLibName (componentName n)), build c) | (n, c) <- configuredSublibraries cp]
            , [(C.CExeName (componentName n), build c) | (n, c) <- configuredExecutables cp]
            , [(C.CTestName (componentName n), build c) | (n, c) <- configuredTestSuites cp]
            , [(C.CBenchName (componentName n), build c) | (n, c) <- configuredBenchmarks cp]
            ]
    build :: Configured a -> BuildFields
    build = componentBuildFields . configuredComponent

-- | The @cabal-version@ a package's file is written for, as cabal names
-- it.
cabalSpecVersion :: Package -> CabalSpecVersion
cabalSpecVersion pkg = fromMaybe (error ("cabal-version " ++ show spec)) (cabalSpecFromVersionDigits digits)
  where
    spec@(SpecVersion digits) = packageSpecVersion pkg

-------------------------------------------------------------------------------
-- Cabal's description
-------------------------------------------------------------------------------

-- | The description @finalizePD@ makes of the same file for the same
-- environment, on every field the model holds.
--
-- The fields the model does not hold are left as
-- 'C.emptyPackageDescription' has them: of the package, @license-files@,
-- @bug-reports@, @tested-with@, @source-repository@,
-- @extra-source-files@, @extra-doc-files@, @extra-tmp-files@,
-- @extra-files@ and the @x-@ fields but @x-revision@; an executable's
-- @scope@, which is public; a test suite's @code-generators@; the
-- @foreign-library@ stanzas; and of the build fields, @other-languages@,
-- @other-extensions@, @js-sources@, @jspp-options@, the options of other
-- compilers and the @x-@ fields.
--
-- How the model's values become cabal's:
--
-- * The descriptive fields are the model's text, which is cabal's.
-- * @license@ is the model's text read by @Cabal-syntax@'s parser at the
--   file's @cabal-version@, as an SPDX expression or as one of cabal's own
--   names, as the model says; a file without one is SPDX @NONE@, as cabal
--   has it. Text the parser refuses, in a file cabal refuses, is an
--   unknown licence of that name.
-- * @x-revision@ is in 'C.customFieldsPD' as a decimal number, where the
--   revision is not 0: its readers read the first @x-revision@ as a number
--   and take 0 without one, and the model reads a decimal value, the only
--   kind Hackage writes, as they do. A value they read otherwise
--   (@0x10@, @1.5@) is 0 to the model.
-- * A legacy @build-tools@ entry that names no executable is in
--   'C.buildTools', in the order of the file; one that names an executable
--   is in 'C.buildToolDepends', after the field's own entries, as cabal's
--   @getAllToolDependencies@ orders them. That is cabal's description with
--   each entry desugared once, against every executable the package
--   declares (@description-differential@ compares it so).
-- * @build-type@ is the model's, which has cabal's default rules applied,
--   so 'C.buildType' gives what it gives for the file.
-- * @build-depends@ is joined as @finalizePD@ joins it, not as the model
--   does: each block's into a map by package name, a name given twice in
--   one block or in two blocks with the ranges intersected and the
--   libraries joined, and the result in the order of the names. In a
--   component that is not buildable there are none.
-- * A path is rendered in the model's form, its segments joined by @/@,
--   with @.@ for the package's directory: what cabal holds for a file that
--   spells it that way. A file that spells it otherwise (@src/@, @./src@,
--   @a\\b@) has it as written in cabal's description.
-- * A list cabal joins without repeats (modules, sources, directories,
--   headers, frameworks, extensions) has none, since the model's
--   configured component is always joined; cabal keeps what one block
--   repeats when no other block holds.
-- * Legacy @extensions@ are in 'C.defaultExtensions', before the block's
--   own, and 'C.oldExtensions' is empty; the readers take the two together
--   ('C.usedExtensions').
-- * A @detailed-0.9@ test suite is 'C.TestSuiteUnsupported', since the
--   model does not hold its @test-module@; latti refuses to build either.
-- * Before @cabal-version: 3.0@ a @pkgconfig-depends@ range is read as a
--   version range and kept as intervals, as cabal keeps it.
toPackageDescription :: ConfiguredPackage -> C.PackageDescription
toPackageDescription cp =
    C.emptyPackageDescription
        { C.specVersion = cabalSpec
        , C.package = C.PackageIdentifier (packageName' (packageName pkg)) (version (packageVersion pkg))
        , C.buildTypeRaw = Just (buildType (packageBuildType pkg))
        , C.setupBuildInfo = (\deps -> C.SetupBuildInfo (map dependency deps) False) <$> packageSetupDepends pkg
        , C.library = library C.LMainLibName <$> configuredLibrary cp
        , C.subLibraries = [library (C.LSubLibName (componentName n)) c | (n, c) <- configuredSublibraries cp]
        , C.executables = [executable n c | (n, c) <- configuredExecutables cp]
        , C.testSuites = [testSuite n c | (n, c) <- configuredTestSuites cp]
        , C.benchmarks = [benchmark n c | (n, c) <- configuredBenchmarks cp]
        , C.dataFiles = map packagePath' (packageDataFiles pkg)
        , C.dataDir = packagePath' (packageDataDir pkg)
        , C.licenseRaw = licenseRaw cabalSpec (packageLicense pkg)
        , C.copyright = shortText (packageCopyright pkg)
        , C.maintainer = shortText (packageMaintainer pkg)
        , C.author = shortText (packageAuthor pkg)
        , C.stability = shortText (packageStability pkg)
        , C.homepage = shortText (packageHomepage pkg)
        , C.pkgUrl = shortText (packageUrl pkg)
        , C.synopsis = shortText (packageSynopsis pkg)
        , C.description = shortText (packageDescription pkg)
        , C.category = shortText (packageCategory pkg)
        , C.customFieldsPD = [("x-revision", show (packageRevision pkg)) | packageRevision pkg /= 0]
        }
  where
    pkg = configuredPackage cp
    spec@(SpecVersion digits) = packageSpecVersion pkg
    cabalSpec = fromMaybe (error ("cabal-version " ++ show spec)) (cabalSpecFromVersionDigits digits)
    -- In a component that is not buildable there are no dependencies.
    buildInfo' build blocks =
        buildInfo spec build $
            if buildable build
                then joinedDependencies blocks
                else []

    library name (Configured (Component fs build) blocks) =
        C.emptyLibrary
            { C.libName = name
            , C.exposedModules = map moduleName (exposedModules fs)
            , C.reexportedModules = [C.ModuleReexport (packageName' <$> p) (moduleName m) (moduleName m') | ModuleReexport p m m' <- reexportedModules fs]
            , C.signatures = map moduleName (signatures fs)
            , -- @finalizePD@ makes no sublibrary exposed.
              C.libExposed = name == C.LMainLibName && exposed fs
            , C.libVisibility = case (name, visibility fs) of
                (C.LMainLibName, _) -> C.LibraryVisibilityPublic
                (_, Public) -> C.LibraryVisibilityPublic
                (_, Private) -> C.LibraryVisibilityPrivate
            , C.libBuildInfo = buildInfo' build blocks
            }

    executable n (Configured (Component fs build) blocks) =
        C.emptyExecutable
            { C.exeName = componentName n
            , C.modulePath = maybe (unsafeMakeSymbolicPath "") sourceFile' (executableMainIs fs)
            , C.exeScope = C.ExecutablePublic
            , C.buildInfo = buildInfo' build blocks
            }

    testSuite n (Configured (Component fs build) blocks) =
        C.emptyTestSuite
            { C.testName = componentName n
            , C.testInterface = case (interface fs, testMainIs fs) of
                (Just ExitcodeStdio, f) -> C.TestSuiteExeV10 (C.mkVersion [1, 0]) (maybe (unsafeMakeSymbolicPath "") sourceFile' f)
                (Just Detailed, _) -> C.TestSuiteUnsupported (C.TestTypeLib (C.mkVersion [0, 9]))
                (Just (OtherInterface name v), _) -> C.TestSuiteUnsupported $ case name of
                    "exitcode-stdio" -> C.TestTypeExe (version v)
                    "detailed" -> C.TestTypeLib (version v)
                    _ -> C.TestTypeUnknown (string name) (version v)
                (Nothing, _) -> mempty
            , C.testBuildInfo = buildInfo' build blocks
            }

    benchmark n (Configured (Component fs build) blocks) =
        C.emptyBenchmark
            { C.benchmarkName = componentName n
            , C.benchmarkInterface = case (interface fs, testMainIs fs) of
                (Just ExitcodeStdio, f) -> C.BenchmarkExeV10 (C.mkVersion [1, 0]) (maybe (unsafeMakeSymbolicPath "") sourceFile' f)
                (Just Detailed, _) -> C.BenchmarkUnsupported (C.BenchmarkTypeUnknown "detailed" (C.mkVersion [0, 9]))
                (Just (OtherInterface name v), _) -> C.BenchmarkUnsupported $ case name of
                    "exitcode-stdio" -> C.BenchmarkTypeExe (version v)
                    _ -> C.BenchmarkTypeUnknown (string name) (version v)
                (Nothing, _) -> mempty
            , C.benchmarkBuildInfo = buildInfo' build blocks
            }

-- | Build fields as cabal's 'C.BuildInfo', for a file of this
-- @cabal-version@, with these dependencies: how cabal joins them depends
-- on where the fields come from.
buildInfo :: SpecVersion -> BuildFields -> [C.Dependency] -> C.BuildInfo
buildInfo spec fs depends =
    C.emptyBuildInfo
        { C.buildable = buildable fs
        , C.buildToolDepends = [C.ExeDependency (packageName' p) (componentName e) (versionRange r) | ExeDependency p e r <- buildToolDepends fs]
        , C.buildTools = [C.LegacyExeDependency (string n) (versionRange r) | ProgramDependency n r <- buildToolPrograms fs]
        , C.cppOptions = map string (cppOptions fs)
        , C.asmOptions = map string (asmOptions fs)
        , C.cmmOptions = map string (cmmOptions fs)
        , C.ccOptions = map string (ccOptions fs)
        , C.cxxOptions = map string (cxxOptions fs)
        , C.ldOptions = map string (ldOptions fs)
        , C.hsc2hsOptions = map string (hsc2hsOptions fs)
        , C.pkgconfigDepends = [C.PkgconfigDependency (C.mkPkgconfigName (string n)) (pkgconfigRange spec r) | PkgconfigDependency n r <- pkgconfigDepends fs]
        , C.frameworks = map (unsafeMakeSymbolicPath . string) (frameworks fs)
        , C.extraFrameworkDirs = map searchDir' (extraFrameworkDirs fs)
        , C.asmSources = map packagePath' (asmSources fs)
        , C.cmmSources = map packagePath' (cmmSources fs)
        , C.cSources = map packagePath' (cSources fs)
        , C.cxxSources = map packagePath' (cxxSources fs)
        , C.hsSourceDirs = map packagePath' (hsSourceDirs fs)
        , C.otherModules = map moduleName (otherModules fs)
        , C.virtualModules = map moduleName (virtualModules fs)
        , C.autogenModules = map moduleName (autogenModules fs)
        , C.defaultLanguage = (\(Language l) -> classifyLanguage (string l)) <$> defaultLanguage fs
        , C.defaultExtensions = [classifyExtension (string e) | Extension e <- defaultExtensions fs]
        , C.extraLibs = map string (extraLibraries fs)
        , C.extraLibsStatic = map string (extraLibrariesStatic fs)
        , C.extraGHCiLibs = map string (extraGhciLibraries fs)
        , C.extraBundledLibs = map string (extraBundledLibraries fs)
        , C.extraLibFlavours = map string (extraLibraryFlavours fs)
        , C.extraDynLibFlavours = map string (extraDynamicLibraryFlavours fs)
        , C.extraLibDirs = map searchDir' (extraLibDirs fs)
        , C.extraLibDirsStatic = map searchDir' (extraLibDirsStatic fs)
        , C.includeDirs = map searchDir' (includeDirs fs)
        , C.includes = map (unsafeMakeSymbolicPath . string) (includes fs)
        , C.autogenIncludes = map (unsafeMakeSymbolicPath . string) (autogenIncludes fs)
        , C.installIncludes = map (unsafeMakeSymbolicPath . string) (installIncludes fs)
        , C.options = ghc ghcOptions
        , C.profOptions = ghc ghcProfOptions
        , C.sharedOptions = ghc ghcSharedOptions
        , C.profSharedOptions = ghc ghcProfSharedOptions
        , C.targetBuildDepends = depends
        , C.mixins = map cabalMixin (mixins fs)
        }
  where
    ghc f = PerCompilerFlavor (map string (f fs)) []

-- | A component's @build-depends@ as @finalizePD@ joins the blocks that
-- hold: one dependency per package, in the order of the packages' names,
-- its ranges intersected and its libraries joined.
joinedDependencies :: [BuildFields] -> [C.Dependency]
joinedDependencies blocks = fromDepMap (foldl (<>) mempty [toDepMap (map dependency (buildDepends b)) | b <- blocks])

-- | A package's name as cabal holds it.
cabalPackageName :: PackageName -> C.PackageName
cabalPackageName = packageName'

-- | A @mixins@ entry as cabal holds it.
cabalMixin :: Mixin -> C.Mixin
cabalMixin (Mixin p l provides requires) = C.Mixin (packageName' p) (libraryName l) (C.IncludeRenaming (renaming provides) (renaming requires))
  where
    renaming r = case r of
        DefaultRenaming -> C.DefaultRenaming
        ModuleRenaming rns -> C.ModuleRenaming [(moduleName a, moduleName b) | (a, b) <- rns]
        HidingRenaming ms -> C.HidingRenaming (map moduleName ms)

-- | A licence as cabal reads the model's text for a file of this
-- @cabal-version@.
licenseRaw :: CabalSpecVersion -> Maybe License -> Either SPDX.License CL.License
licenseRaw spec l = case l of
    Nothing -> Left SPDX.NONE
    Just (SPDXLicense t) -> either (const (unknown t)) Left (parse t)
    Just (LegacyLicense t) -> either (const (unknown t)) Right (parse t)
  where
    parse :: Parsec a => ShortByteString -> Either String a
    parse t = first show (runParsecParser' spec parsec "<license>" (fieldLineStreamFromBS (SBS.fromShort t)))
    unknown = Right . CL.UnknownLicense . string

-------------------------------------------------------------------------------
-- A Configure package's .buildinfo
-------------------------------------------------------------------------------

-- | A Configure package's @.buildinfo@ (@DESIGN.md@ §3), read by the
-- model for the package this description is of; or everything wrong
-- with it.
readBuildInfo :: C.PackageDescription -> B.ByteString -> Validation (NonEmpty String) BuildInfo
readBuildInfo pd = Parse.readBuildInfo package
  where
    -- The reading takes the package's name and its executables' names, for
    -- a legacy @build-tools@ entry naming one of them, and nothing else of
    -- it.
    package =
        Package
            { packageName = PackageName (utf8 (C.unPackageName (C.pkgName (C.package pd))))
            , packageVersion = Version []
            , packageSpecVersion = latestSpec
            , packageBuildType = Configure
            , packageSetupDepends = Nothing
            , packageFlags = []
            , packageLibrary = Nothing
            , packageSublibraries = []
            , packageExecutables = [(ComponentName (utf8 (C.unUnqualComponentName (C.exeName e))), []) | e <- C.executables pd]
            , packageTestSuites = []
            , packageBenchmarks = []
            , packageDataFiles = []
            , packageDataDir = PackagePath []
            , packageRevision = 0
            , packageLicense = Nothing
            , packageSynopsis = mempty
            , packageDescription = mempty
            , packageAuthor = mempty
            , packageMaintainer = mempty
            , packageCopyright = mempty
            , packageStability = mempty
            , packageHomepage = mempty
            , packageUrl = mempty
            , packageCategory = mempty
            }
    utf8 = SBS.toShort . toUTF8BS

-- | A @.buildinfo@ as the 'C.HookedBuildInfo' @Cabal-syntax@'s
-- @parseHookedBuildInfo@ makes of it, on every field the model holds.
-- Cabal's @updatePackageDescription@ merges it into the main library and
-- the executables.
--
-- Each block of fields is rendered as 'toPackageDescription' renders a
-- component's, at the latest @cabal-version@, which is the one the file
-- is read at, but for its @build-depends@: cabal keeps them as the file
-- lists them, buildable or not, and joins them to the component's after
-- @finalizePD@, so they are not joined by package name. Legacy
-- @extensions@ are in 'C.defaultExtensions', as there, so where the
-- component has legacy @extensions@ of its own, 'C.usedExtensions' of the
-- merge lists the @.buildinfo@'s default extensions before the
-- component's legacy ones, which cabal lists after them.
hookedBuildInfo :: BuildInfo -> C.HookedBuildInfo
hookedBuildInfo info =
    ( fields <$> buildInfoLibrary info
    , [(componentName n, fields fs) | (n, fs) <- buildInfoExecutables info]
    )
  where
    fields fs = buildInfo latestSpec fs (map dependency (buildDepends fs))

-- | A @pkg-config@ range as cabal holds it for a file of this
-- @cabal-version@: before 3.0 cabal reads a version range and keeps its
-- intervals.
pkgconfigRange :: SpecVersion -> PkgconfigVersionRange -> C.PkgconfigVersionRange
pkgconfigRange spec r
    | spec < SpecVersion [3, 0], Just range <- asVersionRange r = C.versionRangeToPkgconfigVersionRange range
    | otherwise = asPkgconfig r
  where
    asPkgconfig x = case x of
        PcAnyVersion -> C.PcAnyVersion
        PcThisVersion v -> C.PcThisVersion (pcVersion v)
        PcLaterVersion v -> C.PcLaterVersion (pcVersion v)
        PcEarlierVersion v -> C.PcEarlierVersion (pcVersion v)
        PcOrLaterVersion v -> C.PcOrLaterVersion (pcVersion v)
        PcOrEarlierVersion v -> C.PcOrEarlierVersion (pcVersion v)
        PcUnionVersionRanges a b -> C.PcUnionVersionRanges (asPkgconfig a) (asPkgconfig b)
        PcIntersectVersionRanges a b -> C.PcIntersectVersionRanges (asPkgconfig a) (asPkgconfig b)
    pcVersion = C.PkgconfigVersion . SBS.fromShort
    asVersionRange x = case x of
        PcAnyVersion -> Just C.anyVersion
        PcThisVersion v -> C.thisVersion <$> numeric v
        PcLaterVersion v -> C.laterVersion <$> numeric v
        PcEarlierVersion v -> C.earlierVersion <$> numeric v
        PcOrLaterVersion v -> C.orLaterVersion <$> numeric v
        PcOrEarlierVersion v -> C.orEarlierVersion <$> numeric v
        PcUnionVersionRanges a b -> C.unionVersionRanges <$> asVersionRange a <*> asVersionRange b
        PcIntersectVersionRanges a b -> C.intersectVersionRanges <$> asVersionRange a <*> asVersionRange b
    numeric :: ShortByteString -> Maybe C.Version
    numeric = simpleParsec . string

dependency :: Dependency -> C.Dependency
dependency (Dependency p r libs) =
    C.Dependency (packageName' p) (versionRange r) $ case NonEmpty.nonEmpty (Set.toList libs) of
        Just ls -> NES.fromNonEmpty (fmap libraryName ls)
        Nothing -> NES.singleton C.LMainLibName

-- | A range as cabal holds it, which has no @-any@, @-none@ or @.*@ of
-- its own.
versionRange :: VersionRange -> C.VersionRange
versionRange r = case r of
    AnyVersion -> C.anyVersion
    NoVersion -> C.noVersion
    ThisVersion v -> C.thisVersion (version v)
    LaterVersion v -> C.laterVersion (version v)
    OrLaterVersion v -> C.orLaterVersion (version v)
    EarlierVersion v -> C.earlierVersion (version v)
    OrEarlierVersion v -> C.orEarlierVersion (version v)
    MajorBoundVersion v -> C.majorBoundVersion (version v)
    WithinVersion v -> C.withinVersion (version v)
    UnionVersionRanges a b -> C.unionVersionRanges (versionRange a) (versionRange b)
    IntersectVersionRanges a b -> C.intersectVersionRanges (versionRange a) (versionRange b)

buildType :: BuildType -> C.BuildType
buildType t = case t of
    Simple -> C.Simple
    Configure -> C.Configure
    Custom -> C.Custom
    Hooks -> C.Hooks
    Make -> C.Make

libraryName :: LibraryName -> C.LibraryName
libraryName l = case l of
    MainLibrary -> C.LMainLibName
    SubLibrary n -> C.LSubLibName (componentName n)

version :: Version -> C.Version
version (Version ds) = C.mkVersion ds

packageName' :: PackageName -> C.PackageName
packageName' (PackageName n) = C.mkPackageName (string n)

componentName :: ComponentName -> C.UnqualComponentName
componentName (ComponentName n) = C.mkUnqualComponentName (string n)

moduleName :: ModuleName -> C.ModuleName
moduleName (ModuleName m) = fromString (string m)

packagePath' :: PackagePath -> SymbolicPathX allowAbs from to
packagePath' = unsafeMakeSymbolicPath . renderPackagePath

sourceFile' :: SourceFile -> SymbolicPathX allowAbs from to
sourceFile' = unsafeMakeSymbolicPath . renderSourceFile

searchDir' :: SearchDir -> SymbolicPathX allowAbs from to
searchDir' d = unsafeMakeSymbolicPath $ case d of
    PackageDir p -> renderPackagePath p
    SystemDir s -> string s

-- | A path of the package as cabal holds it when a file spells it in the
-- model's form: its segments joined by @/@, and @.@ for the package's
-- directory itself, as cabal fills in a missing @hs-source-dirs@ and
-- @data-dir@.
renderPackagePath :: PackagePath -> FilePath
renderPackagePath (PackagePath segments) = case segments of
    [] -> "."
    _ -> intercalate "/" (map string segments)

-- | A @main-is@ as cabal holds it when a file spells it in the model's
-- form: a @..@ for each directory it climbs, then its segments, joined by
-- @/@.
renderSourceFile :: SourceFile -> FilePath
renderSourceFile (SourceFile up segments) = intercalate "/" (replicate up ".." ++ map string segments)

-- | Free text as cabal holds it.
shortText :: ShortByteString -> ShortText
shortText = toShortText . string

-- | Bytes of the file as cabal decodes them.
string :: ShortByteString -> String
string = fromUTF8BS . SBS.fromShort

text :: String -> ShortByteString
text = SBS.toShort . B8.pack
