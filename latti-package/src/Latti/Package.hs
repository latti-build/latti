{-# LANGUAGE DeriveGeneric #-}

-- | Lattice's package model (DESIGN.md §2): what a @.cabal@ file says, of
-- the fields Lattice acts on, and nothing else.
--
-- A 'Package' is the file as written, normalised: common stanzas are
-- expanded into the components that import them, and nothing here is read
-- by @cabal-version@. Each component is in guarded blocks, each with the
-- conjunction of the conditions on its path in the file, and each holding
-- the fields of the component's kind and the build fields every component
-- has. Configuring a component takes the blocks whose guards hold and
-- joins them.
--
-- The model has no positions: it can be compared, hashed and stored. A
-- 'Package' has a serialised form ('Binary'), what planning keeps of a
-- file it has read (DESIGN.md §11); it is the form of this version of
-- the model, for a cache, and no format to exchange.
module Latti.Package
  ( -- * Names
    PackageName (..)
  , ComponentName (..)
  , FlagName (..)
  , ModuleName (..)
  , Language (..)
  , Extension (..)

    -- * Paths
  , PackagePath (..)
  , SourceFile (..)
  , SearchDir (..)

    -- * Versions
  , Version (..)
  , VersionRange (..)
  , SpecVersion (..)

    -- * Dependencies
  , LibraryName (..)
  , Dependency (..)
  , ExeDependency (..)
  , PkgconfigDependency (..)
  , PkgconfigVersionRange (..)
  , ProgramDependency (..)
  , Mixin (..)
  , ModuleRenaming (..)

    -- * Conditions
  , Condition (..)
  , conjunction
  , Guarded (..)

    -- * Packages
  , Package (..)
  , components
  , mapBuildFields
  , BuildType (..)
  , License (..)
  , FlagDeclaration (..)

    -- * Components
  , Component (..)
  , ComponentKind (..)
  , LibraryFields (..)
  , Visibility (..)
  , ModuleReexport (..)
  , ExecutableFields (..)
  , TestFields (..)
  , Interface (..)
  , BuildFields (..)

    -- * A Configure package's @.buildinfo@
  , BuildInfo (..)
  ) where

import Data.Binary (Binary)
import Data.ByteString.Short (ShortByteString)
import Data.Set (Set)
import qualified Data.Set as Set
import GHC.Generics (Generic)

newtype PackageName = PackageName ShortByteString
  deriving (Eq, Ord, Show, Generic)

-- | The name of a sublibrary, an executable, a test suite or a benchmark.
newtype ComponentName = ComponentName ShortByteString
  deriving (Eq, Ord, Show, Generic)

-- | A flag's name, in lower case: flags are named without regard to case.
newtype FlagName = FlagName ShortByteString
  deriving (Eq, Ord, Show, Generic)

-- | A module's name, dotted.
newtype ModuleName = ModuleName ShortByteString
  deriving (Eq, Ord, Show, Generic)

-- | A language, as @default-language@ names it: @Haskell2010@, @GHC2021@.
newtype Language = Language ShortByteString
  deriving (Eq, Ord, Show, Generic)

-- | A language extension as written, @NoCPP@ included. Lattice passes it
-- to GHC as @-X@ and keeps no table of the ones GHC knows (DESIGN.md §2).
newtype Extension = Extension ShortByteString
  deriving (Eq, Ord, Show, Generic)

-- | A path below the package's directory, as its segments: none is
-- empty, @.@ or @..@, so it is never absolute and never climbs out of
-- the package. No segments is the package's directory itself. It carries
-- no separator; a file may spell one with @/@ or @\\@.
newtype PackagePath = PackagePath [ShortByteString]
  deriving (Eq, Ord, Show, Generic)

-- | A file below a source directory, as @main-is@ names it: the number
-- of @..@ it starts with, climbing out of the directory, and the segments
-- below that, none empty, @.@ or @..@. It is never absolute. Joined with
-- one of the component's source directories it is a path of the package,
-- or climbs out of the package.
data SourceFile = SourceFile Int [ShortByteString]
  deriving (Eq, Ord, Show, Generic)

-- | A directory the C compiler or the linker searches: one of the
-- package, or a directory of the system, absolute, as written. A system
-- directory is not an input Lattice tracks (DESIGN.md §2).
data SearchDir = PackageDir PackagePath | SystemDir ShortByteString
  deriving (Eq, Ord, Show, Generic)

newtype Version = Version [Int]
  deriving (Eq, Ord, Show, Generic)

-- | A version range, as written: @==1.2.*@ and @^>=1.2@ are not expanded,
-- because @allow-newer:@ and @allow-older:@ relax a bound by its form
-- (DESIGN.md §4).
data VersionRange
  = AnyVersion
  | NoVersion
  | ThisVersion Version
  | LaterVersion Version
  | OrLaterVersion Version
  | EarlierVersion Version
  | OrEarlierVersion Version
  | -- | @^>= v@
    MajorBoundVersion Version
  | -- | @== v.*@
    WithinVersion Version
  | UnionVersionRanges VersionRange VersionRange
  | IntersectVersionRanges VersionRange VersionRange
  deriving (Eq, Ord, Show, Generic)

-- | The @cabal-version@ a file declares, as the version of the
-- specification it stands for: 1.0, 1.2, …, 1.24, 2.0, …. It is data, for
-- Setup mode (DESIGN.md §3); nothing in the model is read by it.
newtype SpecVersion = SpecVersion [Int]
  deriving (Eq, Ord, Show, Generic)

data LibraryName = MainLibrary | SubLibrary ComponentName
  deriving (Eq, Ord, Show, Generic)

-- | A dependency on libraries of a package. The set is never empty.
data Dependency = Dependency PackageName VersionRange (Set LibraryName)
  deriving (Eq, Ord, Show, Generic)

-- | A dependency on an executable of a package: a build tool.
data ExeDependency = ExeDependency PackageName ComponentName VersionRange
  deriving (Eq, Ord, Show, Generic)

-- | A dependency on a library @pkg-config@ knows, by its name there.
data PkgconfigDependency = PkgconfigDependency ShortByteString PkgconfigVersionRange
  deriving (Eq, Ord, Show, Generic)

-- | A range of @pkg-config@ versions, which are not numbers and dots
-- only: a version is kept as its bytes.
data PkgconfigVersionRange
  = PcAnyVersion
  | PcThisVersion ShortByteString
  | PcLaterVersion ShortByteString
  | PcEarlierVersion ShortByteString
  | PcOrLaterVersion ShortByteString
  | PcOrEarlierVersion ShortByteString
  | PcUnionVersionRanges PkgconfigVersionRange PkgconfigVersionRange
  | PcIntersectVersionRanges PkgconfigVersionRange PkgconfigVersionRange
  deriving (Eq, Ord, Show, Generic)

-- | A program found on the search path, by its name, and the versions it
-- may have: a legacy @build-tools@ entry that names none of the package's
-- executables and no tool known to be the executable of a package. Nothing
-- builds it; the build needs it where it is (DESIGN.md §8).
data ProgramDependency = ProgramDependency ShortByteString VersionRange
  deriving (Eq, Ord, Show, Generic)

-- | A library brought into scope with its modules renamed or hidden: the
-- package, its library, the modules it provides and those it requires.
data Mixin = Mixin PackageName LibraryName ModuleRenaming ModuleRenaming
  deriving (Eq, Ord, Show, Generic)

data ModuleRenaming
  = -- | Every module, under its own name.
    DefaultRenaming
  | -- | These modules, each under the second name.
    ModuleRenaming [(ModuleName, ModuleName)]
  | -- | Every module but these.
    HidingRenaming [ModuleName]
  deriving (Eq, Ord, Show, Generic)

-- | A condition of an @if@. An operating system and an architecture are
-- named as cabal names them, in lower case, with its aliases resolved
-- (@mingw32@ is @windows@); a name cabal does not know is kept as written.
data Condition
  = Lit Bool
  | Not Condition
  | And Condition Condition
  | Or Condition Condition
  | Flag FlagName
  | OS ShortByteString
  | Arch ShortByteString
  | -- | A compiler, named like an operating system is, and its versions.
    Impl ShortByteString VersionRange
  deriving (Eq, Ord, Show, Generic)

-- | The conjunction of the conditions on a path, the outermost first.
conjunction :: [Condition] -> Condition
conjunction [] = Lit True
conjunction cs = foldr1 And cs

-- | A value that holds where its condition does.
data Guarded a = Guarded Condition a
  deriving (Eq, Show, Generic)

data Package = Package
  { packageName :: PackageName
  , packageVersion :: Version
  , packageSpecVersion :: SpecVersion
  , packageBuildType :: BuildType
  -- ^ As the file says, or what cabal takes a file that does not say to
  -- be: Custom before @cabal-version: 2.2@ and with a @custom-setup@
  -- stanza, Simple otherwise.
  , packageSetupDepends :: Maybe [Dependency]
  -- ^ The @setup-depends@ of the @custom-setup@ stanza, if there is one.
  , packageFlags :: [FlagDeclaration]
  , packageLibrary :: Maybe [Guarded (Component LibraryFields)]
  , packageSublibraries :: [(ComponentName, [Guarded (Component LibraryFields)])]
  -- ^ By name, in the order of the file, as are the components of every
  -- kind: cabal keeps that order, and readers that list a package's
  -- components see it.
  , packageExecutables :: [(ComponentName, [Guarded (Component ExecutableFields)])]
  , packageTestSuites :: [(ComponentName, [Guarded (Component TestFields)])]
  , packageBenchmarks :: [(ComponentName, [Guarded (Component TestFields)])]
  , packageDataFiles :: [PackagePath]
  -- ^ Globs, below the data directory.
  , packageDataDir :: PackagePath
  -- ^ The package's directory itself when the file names none.
  , packageRevision :: Int
  -- ^ The metadata revision Hackage writes as @x-revision@, read as cabal
  -- reads it: the first such field, a decimal number; 0 when there is
  -- none or it is no number.
  , packageLicense :: Maybe License
  -- ^ The last @license@ field, if it has a value. A file without one is
  -- SPDX @NONE@ to cabal, whatever its @cabal-version@.
  , -- The descriptive fields, as cabal reads each: the last of the field,
    -- and empty when there is none. A value on one line is as written; on
    -- more, the lines are joined as cabal joins them at the file's
    -- @cabal-version@. Each is UTF-8, a byte that starts no well-formed
    -- sequence replaced by U+FFFD, as cabal's decoding replaces it.
    packageSynopsis :: ShortByteString
  , packageDescription :: ShortByteString
  , packageAuthor :: ShortByteString
  , packageMaintainer :: ShortByteString
  , packageCopyright :: ShortByteString
  , packageStability :: ShortByteString
  , packageHomepage :: ShortByteString
  , packageUrl :: ShortByteString
  -- ^ @package-url@.
  , packageCategory :: ShortByteString
  }
  deriving (Eq, Show, Generic)

-- | A @license@ field as written, without the white space around it, and
-- how cabal reads it, which the file's @cabal-version@ settles.
data License
  = -- | From @cabal-version: 2.2@: an SPDX license expression. Its
    -- identifiers are those of the SPDX license list that @cabal-version@
    -- names, so the package's 'SpecVersion' reads it.
    SPDXLicense ShortByteString
  | -- | Before it: one of cabal's own names, with a version or none
    -- (@BSD3@, @GPL-2@), or a name cabal does not know.
    LegacyLicense ShortByteString
  deriving (Eq, Ord, Show, Generic)

-- | Every component, by its kind, with the build fields of its blocks:
-- what a reader that takes every component alike reads. The fields of
-- each kind are left out.
components :: Package -> [(ComponentKind, [Guarded BuildFields])]
components pkg =
  concat
    [ [(Library MainLibrary, build bs) | Just bs <- [packageLibrary pkg]]
    , kind (Library . SubLibrary) (packageSublibraries pkg)
    , kind Executable (packageExecutables pkg)
    , kind TestSuite (packageTestSuites pkg)
    , kind Benchmark (packageBenchmarks pkg)
    ]
  where
    kind :: (ComponentName -> ComponentKind) -> [(ComponentName, [Guarded (Component a)])] -> [(ComponentKind, [Guarded BuildFields])]
    kind f m = [(f n, build bs) | (n, bs) <- m]
    build bs = [Guarded c (componentBuildFields x) | Guarded c x <- bs]

-- | The package with every component's build fields changed alike.
mapBuildFields :: (BuildFields -> BuildFields) -> Package -> Package
mapBuildFields f pkg =
  pkg
    { packageLibrary = map block <$> packageLibrary pkg
    , packageSublibraries = blocks (packageSublibraries pkg)
    , packageExecutables = blocks (packageExecutables pkg)
    , packageTestSuites = blocks (packageTestSuites pkg)
    , packageBenchmarks = blocks (packageBenchmarks pkg)
    }
  where
    blocks :: [(ComponentName, [Guarded (Component a)])] -> [(ComponentName, [Guarded (Component a)])]
    blocks = map (fmap (map block))
    block :: Guarded (Component a) -> Guarded (Component a)
    block (Guarded c x) = Guarded c x{componentBuildFields = f (componentBuildFields x)}

data BuildType = Simple | Configure | Custom | Hooks | Make
  deriving (Eq, Ord, Show, Generic)

data FlagDeclaration = FlagDeclaration
  { flagName :: FlagName
  , flagDefault :: Bool
  , flagManual :: Bool
  }
  deriving (Eq, Show, Generic)

-- | A block of a component: the fields of its kind and its build fields.
-- A component as the file says it is a list of guarded blocks, in cabal's
-- order: a stanza's own fields, with those of the common stanzas it
-- imports before them, then its conditionals, each the same way. A block
-- without fields is left out. Configured, it is one: the blocks that
-- hold, joined.
data Component a = Component
  { componentFields :: a
  , componentBuildFields :: BuildFields
  }
  deriving (Eq, Show, Generic)

instance Semigroup a => Semigroup (Component a) where
  Component a x <> Component b y = Component (a <> b) (x <> y)

instance Monoid a => Monoid (Component a) where
  mempty = Component mempty mempty

-- | A component's name as a target: its kind and its name.
data ComponentKind
  = Library LibraryName
  | Executable ComponentName
  | TestSuite ComponentName
  | Benchmark ComponentName
  deriving (Eq, Ord, Show, Generic)

-- | The fields of a library. A common stanza and a @.buildinfo@ have
-- none of them.
data LibraryFields = LibraryFields
  { visibility :: Visibility
  -- ^ Of a sublibrary: 'Public' if a block says so. The main library is
  -- public, and this is 'Private' there.
  , exposed :: Bool
  -- ^ Whether the library is registered exposed, its modules in scope
  -- without a @-package@ flag naming it: unless a block says
  -- @exposed: False@.
  , exposedModules :: [ModuleName]
  , reexportedModules :: [ModuleReexport]
  , signatures :: [ModuleName]
  }
  deriving (Eq, Show, Generic)

-- | Joined as cabal joins them: the lists append, a sublibrary is public
-- if a block says so, and a library is exposed unless one says otherwise.
instance Semigroup LibraryFields where
  a <> b =
    LibraryFields
      { visibility = max (visibility a) (visibility b)
      , exposed = exposed a && exposed b
      , exposedModules = exposedModules a ++ exposedModules b
      , reexportedModules = reexportedModules a ++ reexportedModules b
      , signatures = signatures a ++ signatures b
      }

instance Monoid LibraryFields where
  mempty = LibraryFields Private True [] [] []

-- | The fields of an executable.
newtype ExecutableFields = ExecutableFields
  { executableMainIs :: Maybe SourceFile
  -- ^ The file of its @Main@ module.
  }
  deriving (Eq, Show, Generic)

-- | The later @main-is@ wins.
instance Semigroup ExecutableFields where
  a <> b = ExecutableFields (later executableMainIs a b)

instance Monoid ExecutableFields where
  mempty = ExecutableFields Nothing

-- | The fields of a test suite or a benchmark.
data TestFields = TestFields
  { interface :: Maybe Interface
  -- ^ The @type@ it gives, or the one cabal infers from @main-is@ from
  -- @cabal-version: 3.8@ and from @test-module@.
  , testMainIs :: Maybe SourceFile
  -- ^ Where the interface is 'ExitcodeStdio': the file of its @Main@
  -- module.
  }
  deriving (Eq, Show, Generic)

-- | The later @main-is@ wins, and so does the later interface, but for
-- one cabal does not know after another.
instance Semigroup TestFields where
  a <> b =
    TestFields
      { interface = case (interface a, interface b) of
          (Just x, Just OtherInterface{}) -> Just x
          (x, y) -> maybe x Just y
      , testMainIs = later testMainIs a b
      }

instance Monoid TestFields where
  mempty = TestFields Nothing Nothing

-- | The second value, where it has one.
later :: (r -> Maybe x) -> r -> r -> Maybe x
later f a b = maybe (f a) Just (f b)

-- | Whether a sublibrary may be depended on from other packages.
data Visibility = Private | Public
  deriving (Eq, Ord, Show, Generic)

-- | How a test suite or a benchmark is run, as its @type@ says. Lattice
-- runs @exitcode-stdio-1.0@ only (DESIGN.md §2).
data Interface
  = -- | @exitcode-stdio-1.0@: a program whose exit code is the result.
    ExitcodeStdio
  | -- | @detailed-0.9@, of a test suite: a library cabal's test runner
    -- calls.
    Detailed
  | -- | A type cabal does not know for the component: its name, in lower
    -- case, and its version.
    OtherInterface ShortByteString Version
  deriving (Eq, Ord, Show, Generic)

-- | A module of a library's dependencies that the library exposes: from
-- the package named, or from any, and under the second name.
data ModuleReexport = ModuleReexport (Maybe PackageName) ModuleName ModuleName
  deriving (Eq, Ord, Show, Generic)

-- | The fields every component has that say how it is built, and all a
-- common stanza and a @.buildinfo@ have.
--
-- A field that holds below a @cabal-version@ only is empty in a file
-- older than that, as cabal ignores it there. A header, a framework and a
-- library are names, looked up along the search directories; an option
-- is passed on as it is.
data BuildFields = BuildFields
  { buildable :: Bool
  , -- Dependencies
    buildDepends :: [Dependency]
  , buildToolDepends :: [ExeDependency]
  -- ^ With the tools the legacy @build-tools@ names, after them: one of
  -- the package's own executables, or one of the few tools known to be
  -- the executable of a package of the same name.
  , buildToolPrograms :: [ProgramDependency]
  -- ^ Any other name the legacy @build-tools@ gives: a program on the
  -- search path.
  , pkgconfigDepends :: [PkgconfigDependency]
  , mixins :: [Mixin]
  , -- Modules and sources
    otherModules :: [ModuleName]
  , autogenModules :: [ModuleName]
  , virtualModules :: [ModuleName]
  , hsSourceDirs :: [PackagePath]
  -- ^ With the legacy @hs-source-dir@ after them.
  , cSources :: [PackagePath]
  , cxxSources :: [PackagePath]
  , asmSources :: [PackagePath]
  , cmmSources :: [PackagePath]
  , includeDirs :: [SearchDir]
  , includes :: [ShortByteString]
  , installIncludes :: [ShortByteString]
  , autogenIncludes :: [ShortByteString]
  , -- Languages and extensions
    defaultLanguage :: Maybe Language
  , defaultExtensions :: [Extension]
  -- ^ With the legacy @extensions@ before them, as cabal passes both to
  -- the compiler.
  , -- Options
    ghcOptions :: [ShortByteString]
  , ghcProfOptions :: [ShortByteString]
  , ghcSharedOptions :: [ShortByteString]
  , ghcProfSharedOptions :: [ShortByteString]
  , cppOptions :: [ShortByteString]
  , ccOptions :: [ShortByteString]
  , cxxOptions :: [ShortByteString]
  , asmOptions :: [ShortByteString]
  , cmmOptions :: [ShortByteString]
  , ldOptions :: [ShortByteString]
  , hsc2hsOptions :: [ShortByteString]
  , -- Libraries
    extraLibraries :: [ShortByteString]
  , extraLibrariesStatic :: [ShortByteString]
  , extraGhciLibraries :: [ShortByteString]
  , extraBundledLibraries :: [ShortByteString]
  , extraLibraryFlavours :: [ShortByteString]
  , extraDynamicLibraryFlavours :: [ShortByteString]
  , extraLibDirs :: [SearchDir]
  , extraLibDirsStatic :: [SearchDir]
  , frameworks :: [ShortByteString]
  , extraFrameworkDirs :: [SearchDir]
  }
  deriving (Eq, Show, Generic)

-- | What a Configure package's configure script writes,
-- @<package>.buildinfo@ (DESIGN.md §3): build fields for the main library,
-- and for executables by name. cabal joins them before a component's own,
-- once that is configured, and to no other component.
data BuildInfo = BuildInfo
  { buildInfoLibrary :: Maybe BuildFields
  , buildInfoExecutables :: [(ComponentName, BuildFields)]
  -- ^ In the order of the file; an executable named twice has both.
  }
  deriving (Eq, Show, Generic)

-- | Blocks join as cabal joins them, field by field: options, libraries
-- and some dependencies append; module, source and directory lists and
-- @build-depends@ drop what they already hold, the first of each kept;
-- the later @default-language@ wins. A dependency is held already if
-- cabal's form of it is (see 'cabalForm'). That is when two blocks join, and
-- not within one: a field that names a module twice keeps both until its
-- block meets another.
instance Semigroup BuildFields where
  a <> b =
    BuildFields
      { buildable = buildable a && buildable b
      , buildDepends = distinctOn dependencyForm (buildDepends a ++ buildDepends b)
      , buildToolDepends = append buildToolDepends
      , buildToolPrograms = append buildToolPrograms
      , pkgconfigDepends = append pkgconfigDepends
      , mixins = append mixins
      , otherModules = nub otherModules
      , autogenModules = nub autogenModules
      , virtualModules = nub virtualModules
      , hsSourceDirs = nub hsSourceDirs
      , cSources = nub cSources
      , cxxSources = nub cxxSources
      , asmSources = nub asmSources
      , cmmSources = nub cmmSources
      , includeDirs = nub includeDirs
      , includes = nub includes
      , installIncludes = nub installIncludes
      , autogenIncludes = nub autogenIncludes
      , defaultLanguage = later defaultLanguage a b
      , defaultExtensions = nub defaultExtensions
      , ghcOptions = append ghcOptions
      , ghcProfOptions = append ghcProfOptions
      , ghcSharedOptions = append ghcSharedOptions
      , ghcProfSharedOptions = append ghcProfSharedOptions
      , cppOptions = append cppOptions
      , ccOptions = append ccOptions
      , cxxOptions = append cxxOptions
      , asmOptions = append asmOptions
      , cmmOptions = append cmmOptions
      , ldOptions = append ldOptions
      , hsc2hsOptions = append hsc2hsOptions
      , extraLibraries = append extraLibraries
      , extraLibrariesStatic = append extraLibrariesStatic
      , extraGhciLibraries = append extraGhciLibraries
      , extraBundledLibraries = append extraBundledLibraries
      , extraLibraryFlavours = append extraLibraryFlavours
      , extraDynamicLibraryFlavours = append extraDynamicLibraryFlavours
      , extraLibDirs = nub extraLibDirs
      , extraLibDirsStatic = nub extraLibDirsStatic
      , frameworks = nub frameworks
      , extraFrameworkDirs = nub extraFrameworkDirs
      }
    where
      append :: (BuildFields -> [x]) -> [x]
      append f = f a ++ f b
      nub :: Ord x => (BuildFields -> [x]) -> [x]
      nub f = distinct (f a ++ f b)

-- | The list without the later of two equal elements.
distinct :: Ord a => [a] -> [a]
distinct = distinctOn id

-- | The list without the later of two elements with one key.
distinctOn :: Ord k => (a -> k) -> [a] -> [a]
distinctOn key = go Set.empty
  where
    go _ [] = []
    go seen (x : xs)
      | k `Set.member` seen = go seen xs
      | otherwise = x : go (Set.insert k seen) xs
      where
        k = key x

-- | A dependency as cabal tells it from another when it joins blocks.
dependencyForm :: Dependency -> Dependency
dependencyForm (Dependency name range libs) = Dependency name (cabalForm range) libs

-- | A range in the form @Cabal-syntax@ keeps it, which has no @-any@,
-- @-none@ or @.*@: it reads @foo@ and @foo -any@ as @foo >= 0@, and
-- @foo == 1.4.*@ as @foo >= 1.4 && < 1.5@. cabal's join compares
-- dependencies in that form, so @time >= 1.4 && < 1.5@ and
-- @time == 1.4.*@ are one dependency to it (@haxl-facebook@ 0.1.0.0 has
-- both); the model keeps each range as written, and compares in cabal's
-- form where it joins.
cabalForm :: VersionRange -> VersionRange
cabalForm range = case range of
  AnyVersion -> OrLaterVersion (Version [0])
  NoVersion -> EarlierVersion (Version [0])
  WithinVersion v@(Version ds) -> IntersectVersionRanges (OrLaterVersion v) (EarlierVersion (Version (wildcardUpper ds)))
  UnionVersionRanges x y -> UnionVersionRanges (cabalForm x) (cabalForm y)
  IntersectVersionRanges x y -> IntersectVersionRanges (cabalForm x) (cabalForm y)
  _ -> range
  where
    wildcardUpper ds = case ds of
      [] -> [1]
      _ -> init ds ++ [last ds + 1]

instance Monoid BuildFields where
  mempty =
    BuildFields
      { buildable = True
      , buildDepends = []
      , buildToolDepends = []
      , buildToolPrograms = []
      , pkgconfigDepends = []
      , mixins = []
      , otherModules = []
      , autogenModules = []
      , virtualModules = []
      , hsSourceDirs = []
      , cSources = []
      , cxxSources = []
      , asmSources = []
      , cmmSources = []
      , includeDirs = []
      , includes = []
      , installIncludes = []
      , autogenIncludes = []
      , defaultLanguage = Nothing
      , defaultExtensions = []
      , ghcOptions = []
      , ghcProfOptions = []
      , ghcSharedOptions = []
      , ghcProfSharedOptions = []
      , cppOptions = []
      , ccOptions = []
      , cxxOptions = []
      , asmOptions = []
      , cmmOptions = []
      , ldOptions = []
      , hsc2hsOptions = []
      , extraLibraries = []
      , extraLibrariesStatic = []
      , extraGhciLibraries = []
      , extraBundledLibraries = []
      , extraLibraryFlavours = []
      , extraDynamicLibraryFlavours = []
      , extraLibDirs = []
      , extraLibDirsStatic = []
      , frameworks = []
      , extraFrameworkDirs = []
      }

-- The serialised form of a 'Package' and of everything it holds: each
-- type's generic one, so that no field can be left out of it.
instance Binary PackageName
instance Binary ComponentName
instance Binary FlagName
instance Binary ModuleName
instance Binary Language
instance Binary Extension
instance Binary PackagePath
instance Binary SourceFile
instance Binary SearchDir
instance Binary Version
instance Binary VersionRange
instance Binary SpecVersion
instance Binary LibraryName
instance Binary Dependency
instance Binary ExeDependency
instance Binary PkgconfigDependency
instance Binary PkgconfigVersionRange
instance Binary ProgramDependency
instance Binary Mixin
instance Binary ModuleRenaming
instance Binary Condition
instance Binary Package
instance Binary License
instance Binary BuildType
instance Binary FlagDeclaration
instance Binary LibraryFields
instance Binary ExecutableFields
instance Binary TestFields
instance Binary Visibility
instance Binary Interface
instance Binary ModuleReexport
instance Binary BuildFields
instance Binary a => Binary (Guarded a)
instance Binary a => Binary (Component a)
