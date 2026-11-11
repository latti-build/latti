-- | The package model at the solver's boundary (DESIGN.md §2): a
-- 'Package' as the release the solver reads, @pubgrub-cabal@'s
-- 'StoredRelease', with every name, version, range and condition in
-- @Cabal-syntax@'s types.
--
-- 'toStoredRelease' gives what @pubgrub-cabal@'s 'toStored' gives for
-- @Cabal-syntax@'s reading of the same file, as the solver reads it: the
-- same dependencies, build tools and reasons a library cannot be built,
-- under guards that hold for the same flags, on every platform and
-- compiler. The trees are not the file's: a component's unconditional
-- blocks are its root, and each other block is a branch of its own under
-- the conjunction of the conditions on its path. @solver-differential@
-- compares the two over a corpus.
--
-- Nothing else in Lattice names the solver's types; this module is where
-- the model meets them.
module Latti.Package.Solver
  ( toStoredRelease

    -- * Values in @Cabal-syntax@'s types
  , cabalPackageName
  , cabalComponentName
  , cabalFlagName
  , cabalVersion
  , cabalVersionRange
  , cabalLibraryName
  , cabalDependency
  , cabalExeDependency
  , cabalPkgconfigDependency
  , cabalCondition
  ) where

import qualified Data.ByteString.Short as SBS
import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import qualified Distribution.Compat.NonEmptySet as NES
import qualified Distribution.Compiler as C
import qualified Distribution.System as C
import qualified Distribution.Types.Condition as C
import qualified Distribution.Types.ConfVar as C
import qualified Distribution.Types.Dependency as C
import qualified Distribution.Types.ExeDependency as C
import qualified Distribution.Types.Flag as C
import qualified Distribution.Types.LibraryName as C
import qualified Distribution.Types.PackageName as C
import qualified Distribution.Types.PkgconfigDependency as C
import qualified Distribution.Types.PkgconfigName as C
import qualified Distribution.Types.PkgconfigVersion as C
import qualified Distribution.Types.PkgconfigVersionRange as C
import qualified Distribution.Types.UnqualComponentName as C
import Distribution.Utils.Generic (fromUTF8BS)
import qualified Distribution.Version as C
import PubGrub.Cabal.Flatten (Branch (..), LibNode (..), Node (..), StoredRelease (..), Tree (..))

import Latti.Package

-- | The release as the solver reads it.
--
-- * The flags in the file's order, and the manual ones.
-- * The main library: each node's dependencies, build tools,
--   @pkgconfig-depends@ and @buildable@. Its buildability is a node's own
--   and not a guard, as 'toStored' keeps it, since an unbuildable
--   library makes the release unusable rather than free of dependencies.
-- * Every other component under the condition that it is buildable,
--   which is what @Cabal-syntax@'s @addBuildableCondition@ gives: as it
--   is where no block says @buildable: False@, nothing where an
--   unconditional one does, and otherwise under the conjunction of the
--   negations of the guards of the blocks that do. The sublibraries and
--   executables are read always; the test suites and benchmarks when the
--   solve asks for them. A foreign library is not in the model
--   (DESIGN.md §15), so it contributes nothing.
-- * The build tools of a block are its @build-tool-depends@, which in the
--   model hold the legacy @build-tools@ the parser translated, but those
--   of the package itself, which are no solver's business.
-- * The @setup-depends@, unconditional.
toStoredRelease :: Package -> StoredRelease
toStoredRelease pkg =
  StoredRelease
    { srFlags = [(cabalFlagName (flagName f), flagDefault f) | f <- packageFlags pkg]
    , srManual = [cabalFlagName (flagName f) | f <- packageFlags pkg, flagManual f]
    , srLibrary = tree libNode joinLibNodes . map buildFields <$> packageLibrary pkg
    , srOthers =
        map other (Map.elems (packageSublibraries pkg))
          ++ map other (Map.elems (packageExecutables pkg))
    , srTests = map other (Map.elems (packageTestSuites pkg))
    , srBenchmarks = map other (Map.elems (packageBenchmarks pkg))
    , srSetup = maybe [] (map cabalDependency) (packageSetupDepends pkg)
    }
  where
    self = packageName pkg

    buildFields :: Guarded (Component a) -> Guarded BuildFields
    buildFields (Guarded c x) = Guarded c (componentBuildFields x)

    other :: [Guarded (Component a)] -> Tree Node
    other blocks = gateOnBuildable fields (tree node joinNodes fields)
      where
        fields = map buildFields blocks

    libNode fs =
      LibNode
        { lnDeps = map cabalDependency (buildDepends fs)
        , lnBuildable = buildable fs
        , lnPkgConfig = map cabalPkgconfigDependency (pkgconfigDepends fs)
        , lnTools = tools fs
        }
    joinLibNodes ns =
      LibNode
        { lnDeps = concatMap lnDeps ns
        , lnBuildable = all lnBuildable ns
        , lnPkgConfig = concatMap lnPkgConfig ns
        , lnTools = concatMap lnTools ns
        }

    node fs = Node{nodeDeps = map cabalDependency (buildDepends fs), nodeTools = tools fs}
    joinNodes ns = Node{nodeDeps = concatMap nodeDeps ns, nodeTools = concatMap nodeTools ns}

    tools fs = [cabalExeDependency d | d@(ExeDependency p _ _) <- buildToolDepends fs, p /= self]

-- | A component's blocks as a tree: the unconditional ones joined at the
-- root, and each other one a branch under its guard, with no @else@.
-- Walked, it gives each block under its own guard, as the file's tree
-- gives each node under the conjunction of the conditions on its path.
tree :: (BuildFields -> n) -> ([n] -> n) -> [Guarded BuildFields] -> Tree n
tree node join blocks =
  Tree
    (join [node fs | Guarded (Lit True) fs <- blocks])
    [Branch (cabalCondition c) (Tree (node fs) []) Nothing | Guarded c fs <- blocks, c /= Lit True]

-- | A component's tree under the condition that the component is
-- buildable, as @Cabal-syntax@'s @addBuildableCondition@ puts it: the
-- configured component is buildable where no block that holds says
-- @buildable: False@.
gateOnBuildable :: [Guarded BuildFields] -> Tree Node -> Tree Node
gateOnBuildable blocks t = case [c | Guarded c fs <- blocks, not (buildable fs)] of
  [] -> t
  unbuildable
    | Lit True `elem` unbuildable -> Tree empty []
    | otherwise -> Tree empty [Branch (cabalCondition (conjunction (map Not unbuildable))) t Nothing]
  where
    empty = Node [] []

-------------------------------------------------------------------------------
-- Values
-------------------------------------------------------------------------------

text :: SBS.ShortByteString -> String
text = fromUTF8BS . SBS.fromShort

cabalPackageName :: PackageName -> C.PackageName
cabalPackageName (PackageName n) = C.mkPackageName (text n)

cabalComponentName :: ComponentName -> C.UnqualComponentName
cabalComponentName (ComponentName n) = C.mkUnqualComponentName (text n)

-- | The model's flag names are in lower case already, as cabal's are.
cabalFlagName :: FlagName -> C.FlagName
cabalFlagName (FlagName n) = C.mkFlagName (text n)

cabalVersion :: Version -> C.Version
cabalVersion (Version ds) = C.mkVersion ds

-- | The range cabal reads from the text the model kept: @-any@ is
-- @>= 0@, @-none@ is @< 0@, and @== 1.4.*@ is @>= 1.4 && < 1.5@, which
-- is what @Cabal-syntax@ keeps of them; @^>=@ stays itself, and every
-- other operator, union and intersection is the constructor of its name.
cabalVersionRange :: VersionRange -> C.VersionRange
cabalVersionRange range = case range of
  AnyVersion -> C.anyVersion
  NoVersion -> C.noVersion
  ThisVersion v -> C.thisVersion (cabalVersion v)
  LaterVersion v -> C.laterVersion (cabalVersion v)
  OrLaterVersion v -> C.orLaterVersion (cabalVersion v)
  EarlierVersion v -> C.earlierVersion (cabalVersion v)
  OrEarlierVersion v -> C.orEarlierVersion (cabalVersion v)
  MajorBoundVersion v -> C.majorBoundVersion (cabalVersion v)
  WithinVersion v -> C.withinVersion (cabalVersion v)
  UnionVersionRanges a b -> C.unionVersionRanges (cabalVersionRange a) (cabalVersionRange b)
  IntersectVersionRanges a b -> C.intersectVersionRanges (cabalVersionRange a) (cabalVersionRange b)

cabalLibraryName :: LibraryName -> C.LibraryName
cabalLibraryName MainLibrary = C.LMainLibName
cabalLibraryName (SubLibrary n) = C.LSubLibName (cabalComponentName n)

-- | The model's set of libraries is never empty.
cabalDependency :: Dependency -> C.Dependency
cabalDependency (Dependency n range libs) =
  C.Dependency (cabalPackageName n) (cabalVersionRange range) $
    case NonEmpty.nonEmpty (Set.toList libs) of
      Just ls -> NES.fromNonEmpty (fmap cabalLibraryName ls)
      Nothing -> NES.singleton C.LMainLibName

cabalExeDependency :: ExeDependency -> C.ExeDependency
cabalExeDependency (ExeDependency n e range) =
  C.ExeDependency (cabalPackageName n) (cabalComponentName e) (cabalVersionRange range)

-- | A @pkg-config@ dependency, its range as written. Before
-- @cabal-version: 3.0@ cabal reads the range as one of its own and keeps
-- its intervals; the model, and so this, keep the operators, which the
-- solver reads the same, through @pkg-config@ (DESIGN.md §2).
cabalPkgconfigDependency :: PkgconfigDependency -> C.PkgconfigDependency
cabalPkgconfigDependency (PkgconfigDependency n range) =
  C.PkgconfigDependency (C.mkPkgconfigName (text n)) (pkgconfigRange range)

pkgconfigRange :: PkgconfigVersionRange -> C.PkgconfigVersionRange
pkgconfigRange r = case r of
  PcAnyVersion -> C.PcAnyVersion
  PcThisVersion v -> C.PcThisVersion (pcVersion v)
  PcLaterVersion v -> C.PcLaterVersion (pcVersion v)
  PcEarlierVersion v -> C.PcEarlierVersion (pcVersion v)
  PcOrLaterVersion v -> C.PcOrLaterVersion (pcVersion v)
  PcOrEarlierVersion v -> C.PcOrEarlierVersion (pcVersion v)
  PcUnionVersionRanges a b -> C.PcUnionVersionRanges (pkgconfigRange a) (pkgconfigRange b)
  PcIntersectVersionRanges a b -> C.PcIntersectVersionRanges (pkgconfigRange a) (pkgconfigRange b)
  where
    pcVersion = C.PkgconfigVersion . SBS.fromShort

-- | A condition as cabal's parser makes it: an operating system
-- classified as cabal classifies one in a condition, and an architecture
-- likewise, each with its aliases; a name cabal does not know is the
-- @Other@ one, as written.
cabalCondition :: Condition -> C.Condition C.ConfVar
cabalCondition c = case c of
  Lit b -> C.Lit b
  Not x -> C.CNot (cabalCondition x)
  And x y -> C.CAnd (cabalCondition x) (cabalCondition y)
  Or x y -> C.COr (cabalCondition x) (cabalCondition y)
  Flag f -> C.Var (C.PackageFlag (cabalFlagName f))
  OS os -> C.Var (C.OS (C.classifyOS C.Compat (text os)))
  Arch arch -> C.Var (C.Arch (C.classifyArch C.Strict (text arch)))
  Impl compiler range -> C.Var (C.Impl (C.classifyCompilerFlavor (text compiler)) (cabalVersionRange range))
