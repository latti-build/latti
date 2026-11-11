-- | Lattice's package model (DESIGN.md §2): what a @.cabal@ file says, of
-- the fields Lattice acts on, and nothing else.
--
-- A 'Package' is the file as written, normalised: common stanzas are
-- expanded into the components that import them, and nothing here is read
-- by @cabal-version@. A component's build fields are in guarded blocks,
-- each with the conjunction of the conditions on its path in the file.
-- Configuring a component takes the blocks whose guards hold and
-- concatenates them.
--
-- The model has no positions: it can be compared, hashed and stored.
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
  , Mixin (..)
  , ModuleRenaming (..)

    -- * Conditions
  , Condition (..)
  , conjunction
  , Guarded (..)

    -- * Packages
  , Package (..)
  , BuildType (..)
  , FlagDeclaration (..)
  , Component (..)
  , ComponentKind (..)
  , Visibility (..)
  , Interface (..)
  , ModuleReexport (..)
  , BuildFields (..)

    -- * A Configure package's @.buildinfo@
  , BuildInfo (..)
  ) where

import Data.ByteString.Short (ShortByteString)
import Data.Set (Set)
import qualified Data.Set as Set

newtype PackageName = PackageName ShortByteString
  deriving (Eq, Ord, Show)

-- | The name of a sublibrary, an executable, a test suite or a benchmark.
newtype ComponentName = ComponentName ShortByteString
  deriving (Eq, Ord, Show)

-- | A flag's name, in lower case: flags are named without regard to case.
newtype FlagName = FlagName ShortByteString
  deriving (Eq, Ord, Show)

-- | A module's name, dotted.
newtype ModuleName = ModuleName ShortByteString
  deriving (Eq, Ord, Show)

-- | A language, as @default-language@ names it: @Haskell2010@, @GHC2021@.
newtype Language = Language ShortByteString
  deriving (Eq, Ord, Show)

-- | A language extension as written, @NoCPP@ included. Lattice passes it
-- to GHC as @-X@ and keeps no table of the ones GHC knows (DESIGN.md §2).
newtype Extension = Extension ShortByteString
  deriving (Eq, Ord, Show)

-- | A path below the package's directory, as its segments: none is
-- empty, @.@ or @..@, so it is never absolute and never climbs out of
-- the package. No segments is the package's directory itself. It carries
-- no separator; a file may spell one with @/@ or @\\@.
newtype PackagePath = PackagePath [ShortByteString]
  deriving (Eq, Ord, Show)

-- | A file below a source directory, as @main-is@ names it: the number
-- of @..@ it starts with, climbing out of the directory, and the segments
-- below that, none empty, @.@ or @..@. It is never absolute. Joined with
-- one of the component's source directories it is a path of the package,
-- or climbs out of the package.
data SourceFile = SourceFile Int [ShortByteString]
  deriving (Eq, Ord, Show)

-- | A directory the C compiler or the linker searches: one of the
-- package, or a directory of the system, absolute, as written. A system
-- directory is not an input Lattice tracks (DESIGN.md §2).
data SearchDir = PackageDir PackagePath | SystemDir ShortByteString
  deriving (Eq, Ord, Show)

newtype Version = Version [Int]
  deriving (Eq, Ord, Show)

-- | A version range, as written: @==1.2.*@ and @^>=1.2@ are not expanded,
-- because @allow-newer:@ relaxes a bound by its form (DESIGN.md §4).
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
  deriving (Eq, Ord, Show)

-- | The @cabal-version@ a file declares, as the version of the
-- specification it stands for: 1.0, 1.2, …, 1.24, 2.0, …. It is data, for
-- Setup mode (DESIGN.md §3); nothing in the model is read by it.
newtype SpecVersion = SpecVersion [Int]
  deriving (Eq, Ord, Show)

data LibraryName = MainLibrary | SubLibrary ComponentName
  deriving (Eq, Ord, Show)

-- | A dependency on libraries of a package. The set is never empty.
data Dependency = Dependency PackageName VersionRange (Set LibraryName)
  deriving (Eq, Ord, Show)

-- | A dependency on an executable of a package: a build tool.
data ExeDependency = ExeDependency PackageName ComponentName VersionRange
  deriving (Eq, Ord, Show)

-- | A dependency on a library @pkg-config@ knows, by its name there.
data PkgconfigDependency = PkgconfigDependency ShortByteString PkgconfigVersionRange
  deriving (Eq, Ord, Show)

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
  deriving (Eq, Ord, Show)

-- | A library brought into scope with its modules renamed or hidden: the
-- package, its library, the modules it provides and those it requires.
data Mixin = Mixin PackageName LibraryName ModuleRenaming ModuleRenaming
  deriving (Eq, Ord, Show)

data ModuleRenaming
  = -- | Every module, under its own name.
    DefaultRenaming
  | -- | These modules, each under the second name.
    ModuleRenaming [(ModuleName, ModuleName)]
  | -- | Every module but these.
    HidingRenaming [ModuleName]
  deriving (Eq, Ord, Show)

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
  deriving (Eq, Ord, Show)

-- | The conjunction of the conditions on a path, the outermost first.
conjunction :: [Condition] -> Condition
conjunction [] = Lit True
conjunction cs = foldr1 And cs

-- | A value that holds where its condition does.
data Guarded a = Guarded Condition a
  deriving (Eq, Show)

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
  , packageComponents :: [Component]
  -- ^ In the order of the file.
  , packageDataFiles :: [PackagePath]
  -- ^ Globs, below the data directory.
  , packageDataDir :: PackagePath
  -- ^ The package's directory itself when the file names none.
  }
  deriving (Eq, Show)

data BuildType = Simple | Configure | Custom | Hooks | Make
  deriving (Eq, Ord, Show)

data FlagDeclaration = FlagDeclaration
  { flagName :: FlagName
  , flagDefault :: Bool
  , flagManual :: Bool
  }
  deriving (Eq, Show)

data Component = Component
  { componentKind :: ComponentKind
  , componentBlocks :: [Guarded BuildFields]
  -- ^ In cabal's order: a stanza's own fields, with those of the common
  -- stanzas it imports before them, then its conditionals, each the
  -- same way. A block without fields is left out.
  }
  deriving (Eq, Show)

data ComponentKind
  = Library LibraryName
  | Executable ComponentName
  | TestSuite ComponentName
  | Benchmark ComponentName
  deriving (Eq, Ord, Show)

-- | Whether a sublibrary may be depended on from other packages.
data Visibility = Private | Public
  deriving (Eq, Ord, Show)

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
  deriving (Eq, Ord, Show)

-- | A module of a library's dependencies that the library exposes: from
-- the package named, or from any, and under the second name.
data ModuleReexport = ModuleReexport (Maybe PackageName) ModuleName ModuleName
  deriving (Eq, Ord, Show)

-- | The fields of a component that say how it is built.
--
-- A field that holds below a @cabal-version@ only is empty in a file
-- older than that, as cabal ignores it there. A header, a framework and a
-- library are names, looked up along the search directories; an option
-- is passed on as it is.
data BuildFields = BuildFields
  { buildable :: Bool
  , -- Of the component's kind
    mainIs :: Maybe SourceFile
  -- ^ Of an executable, and of a test suite or a benchmark whose
  -- interface is 'ExitcodeStdio': the file of its @Main@ module.
  , interface :: Maybe Interface
  -- ^ Of a test suite or a benchmark: the @type@ it gives, or the one
  -- cabal infers from @main-is@ from @cabal-version: 3.8@ and from
  -- @test-module@.
  , visibility :: Visibility
  -- ^ Of a sublibrary: 'Public' if a block says so. The main library is
  -- public, and this is 'Private' there.
  , reexportedModules :: [ModuleReexport]
  -- ^ Of a library only.
  , signatures :: [ModuleName]
  -- ^ Of a library only.
  , -- Dependencies
    buildDepends :: [Dependency]
  , buildToolDepends :: [ExeDependency]
  -- ^ With the tools the legacy @build-tools@ names, after them: one of
  -- the package's own executables, or one of the few tools known to be
  -- the executable of a package of the same name. Any other name there
  -- has no meaning and is dropped.
  , pkgconfigDepends :: [PkgconfigDependency]
  , mixins :: [Mixin]
  , -- Modules and sources
    exposedModules :: [ModuleName]
  -- ^ Of a library only.
  , otherModules :: [ModuleName]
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
  deriving (Eq, Show)

-- | What a Configure package's configure script writes,
-- @<package>.buildinfo@ (DESIGN.md §3): build fields for the main library,
-- and for executables by name. cabal joins them before a component's own,
-- once that is configured, and to no other component.
data BuildInfo = BuildInfo
  { buildInfoLibrary :: Maybe BuildFields
  , buildInfoExecutables :: [(ComponentName, BuildFields)]
  -- ^ In the order of the file; an executable named twice has both.
  }
  deriving (Eq, Show)

-- | Blocks join as cabal joins them, field by field: options, libraries
-- and some dependencies append; module, source and directory lists and
-- @build-depends@ drop what they already hold, the first of each kept;
-- the later @default-language@ and @main-is@ win, and so does the later
-- interface, but for one cabal does not know after another; a sublibrary
-- is public if a block says so. That is when two blocks join, and not
-- within one: a field that names a module twice keeps both until its
-- block meets another.
instance Semigroup BuildFields where
  a <> b =
    BuildFields
      { buildable = buildable a && buildable b
      , mainIs = later mainIs
      , interface = case (interface a, interface b) of
          (Just x, Just OtherInterface{}) -> Just x
          (x, y) -> maybe x Just y
      , visibility = max (visibility a) (visibility b)
      , reexportedModules = append reexportedModules
      , signatures = append signatures
      , buildDepends = nub buildDepends
      , buildToolDepends = append buildToolDepends
      , pkgconfigDepends = append pkgconfigDepends
      , mixins = append mixins
      , exposedModules = append exposedModules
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
      , defaultLanguage = later defaultLanguage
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
      later :: (BuildFields -> Maybe x) -> Maybe x
      later f = maybe (f a) Just (f b)

-- | The list without the later of two equal elements.
distinct :: Ord a => [a] -> [a]
distinct = go Set.empty
  where
    go _ [] = []
    go seen (x : xs)
      | x `Set.member` seen = go seen xs
      | otherwise = x : go (Set.insert x seen) xs

instance Monoid BuildFields where
  mempty =
    BuildFields
      { buildable = True
      , mainIs = Nothing
      , interface = Nothing
      , visibility = Private
      , reexportedModules = []
      , signatures = []
      , buildDepends = []
      , buildToolDepends = []
      , pkgconfigDepends = []
      , mixins = []
      , exposedModules = []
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
