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
  , BuildFields (..)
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

-- | The fields of a component that say how it is built.
data BuildFields = BuildFields
  { buildable :: Bool
  , buildDepends :: [Dependency]
  , buildToolDepends :: [ExeDependency]
  -- ^ With the tools the legacy @build-tools@ names, after them: one of
  -- the package's own executables, or one of the few tools known to be
  -- the executable of a package of the same name. Any other name there
  -- has no meaning and is dropped.
  , pkgconfigDepends :: [PkgconfigDependency]
  , mixins :: [Mixin]
  , exposedModules :: [ModuleName]
  -- ^ Of a library only.
  , otherModules :: [ModuleName]
  }
  deriving (Eq, Show)

-- | Blocks join as cabal joins them, field by field: most lists append,
-- and some drop what they already hold, the first of each kept. That is
-- when two blocks join, and not within one: a field that names a module
-- twice keeps both until its block meets another.
instance Semigroup BuildFields where
  a <> b =
    BuildFields
      { buildable = buildable a && buildable b
      , buildDepends = distinct (buildDepends a ++ buildDepends b)
      , buildToolDepends = buildToolDepends a ++ buildToolDepends b
      , pkgconfigDepends = pkgconfigDepends a ++ pkgconfigDepends b
      , mixins = mixins a ++ mixins b
      , exposedModules = exposedModules a ++ exposedModules b
      , otherModules = distinct (otherModules a ++ otherModules b)
      }

-- | The list without the later of two equal elements.
distinct :: Ord a => [a] -> [a]
distinct = go Set.empty
  where
    go _ [] = []
    go seen (x : xs)
      | x `Set.member` seen = go seen xs
      | otherwise = x : go (Set.insert x seen) xs

instance Monoid BuildFields where
  mempty = BuildFields True [] [] [] [] [] []
