-- | Configuring a component (DESIGN.md §2): its build fields for one flag
-- assignment, platform and compiler. The blocks whose conditions hold are
-- joined in order, which is what cabal's walk of the conditional tree
-- gives, since both take the blocks in file order.
module Latti.Package.Configure
  ( -- * The environment
    Environment (..)
  , defaultFlags
  , holds
  , withinRange

    -- * Configuring
  , Validation (..)
  , ComponentFields (..)
  , ConfigureError (..)
  , configure
  , configureWith
  , buildInfoFor
  , mainCandidates
  ) where

import Data.Bifunctor (first)
import Data.ByteString.Short (ShortByteString)
import Data.List.NonEmpty (NonEmpty)
import qualified Data.List.NonEmpty as NonEmpty
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map

import Latti.Package
import Latti.Package.Validation

-- | What a condition is evaluated against.
data Environment = Environment
  { environmentOS :: ShortByteString
  -- ^ As a condition names it: cabal's name, in lower case (@linux@,
  -- @windows@, @osx@).
  , environmentArch :: ShortByteString
  -- ^ Likewise: @x86_64@, @aarch64@.
  , environmentCompiler :: ShortByteString
  -- ^ The compiler's name, as @impl()@ names it: @ghc@.
  , environmentCompilerVersion :: Version
  , environmentFlags :: Map FlagName Bool
  }
  deriving (Eq, Show)

-- | Every flag the package declares, at its default.
defaultFlags :: Package -> Map FlagName Bool
defaultFlags pkg = Map.fromList [(flagName f, flagDefault f) | f <- packageFlags pkg]

-- | Whether a condition holds, or every flag it needs and the environment
-- does not assign. A flag is needed only where the answer depends on it:
-- @false && flag(x)@ is false whatever @x@ is.
holds :: Environment -> Condition -> Validation (NonEmpty FlagName) Bool
holds env = go
  where
    go c = case c of
      Lit b -> Success b
      Not x -> not <$> go x
      And x y -> case (go x, go y) of
        (Success False, _) -> Success False
        (_, Success False) -> Success False
        (x', y') -> (&&) <$> x' <*> y'
      Or x y -> case (go x, go y) of
        (Success True, _) -> Success True
        (_, Success True) -> Success True
        (x', y') -> (||) <$> x' <*> y'
      Flag f -> maybe (failure f) Success (Map.lookup f (environmentFlags env))
      OS os -> Success (os == environmentOS env)
      Arch arch -> Success (arch == environmentArch env)
      Impl comp range ->
        Success (comp == environmentCompiler env && environmentCompilerVersion env `withinRange` range)

-- | Whether a version is in a range, as cabal reads the range: @^>= 1.2@
-- is @>= 1.2 && < 1.3@ and @== 1.2.*@ is @>= 1.2 && < 1.3@. Versions
-- compare as lists, so @1.2 < 1.2.0@.
withinRange :: Version -> VersionRange -> Bool
withinRange v range = case range of
  AnyVersion -> True
  NoVersion -> False
  ThisVersion w -> v == w
  LaterVersion w -> v > w
  OrLaterVersion w -> v >= w
  EarlierVersion w -> v < w
  OrEarlierVersion w -> v <= w
  MajorBoundVersion w@(Version ws) -> v >= w && v < Version (majorUpper ws)
  WithinVersion w@(Version ws) -> v >= w && v < Version (wildcardUpper ws)
  UnionVersionRanges x y -> withinRange v x || withinRange v y
  IntersectVersionRanges x y -> withinRange v x && withinRange v y
  where
    majorUpper ws = case ws of
      [] -> [0, 1]
      [m] -> [m, 1]
      m : n : _ -> [m, n + 1]
    wildcardUpper ws = case ws of
      [] -> [1]
      _ -> init ws ++ [last ws + 1]

-- | What configuring a component does by its kind, once its blocks are
-- joined.
class Monoid a => ComponentFields a where
  -- | The fields as cabal leaves them once joined, given the component's
  -- build fields joined; or what is wrong with them.
  settle :: BuildFields -> a -> Validation (NonEmpty ConfigureError) a

instance ComponentFields LibraryFields where
  settle _ = Success

-- | An executable's @main-is@ is in the package from one of its source
-- directories at least.
instance ComponentFields ExecutableFields where
  settle build fs = fs <$ traverse (`mainCandidates` build) (executableMainIs fs)

-- | A test suite's or benchmark's @main-is@ is dropped where the
-- interface is not 'ExitcodeStdio', as cabal drops it, and is in the
-- package from one of its source directories at least where it is.
instance ComponentFields TestFields where
  settle build fs = fs' <$ traverse (`mainCandidates` build) (testMainIs fs')
    where
      fs'
        | interface fs == Just ExitcodeStdio = fs
        | otherwise = fs{testMainIs = Nothing}

data ConfigureError
  = -- | A condition the answer depends on names a flag the environment
    -- does not assign.
    UnassignedFlag FlagName
  | -- | @main-is@ is outside the package from every source directory.
    MainOutsidePackage SourceFile
  deriving (Eq, Ord, Show)

-- | The component for the environment: its blocks that hold joined in
-- order, with the package's directory as the one source directory where
-- no block names one, as cabal fills it in. Or everything wrong with it:
-- every flag a condition needs and the environment does not assign, once
-- each; or, once every block is known to hold or not, what is wrong with
-- the joined fields.
configure :: ComponentFields a => Environment -> [Guarded (Component a)] -> Validation (NonEmpty ConfigureError) (Component a)
configure env = configureWith env Nothing

-- | The component for the environment, with build fields that come from
-- elsewhere joined before it: a Configure package's @.buildinfo@
-- (DESIGN.md §3), which cabal joins before the component's own once that
-- is configured.
configureWith :: ComponentFields a => Environment -> Maybe BuildFields -> [Guarded (Component a)] -> Validation (NonEmpty ConfigureError) (Component a)
configureWith env before blocks =
  first NonEmpty.nub (traverse hold blocks) `bindValidation` \held ->
    let Component own build = mconcat (concat held)
        joined = maybe id (<>) before (sourceDirs build)
     in (\own' -> Component own' joined) <$> settle joined own
  where
    hold (Guarded c x) = (\b -> [x | b]) <$> first (fmap UnassignedFlag) (holds env c)
    sourceDirs fs
      | null (hsSourceDirs fs) = fs{hsSourceDirs = [PackagePath []]}
      | otherwise = fs

-- | What a @.buildinfo@ has for a component: the main library's fields
-- for the main library, and for an executable the fields of every
-- executable of its name, joined in order.
buildInfoFor :: BuildInfo -> ComponentKind -> Maybe BuildFields
buildInfoFor info kind = case kind of
  Library MainLibrary -> buildInfoLibrary info
  Executable name -> case [fs | (n, fs) <- buildInfoExecutables info, n == name] of
    [] -> Nothing
    fss -> Just (foldr1 (<>) fss)
  _ -> Nothing

-- | Where a @main-is@ may be: the file joined with each source directory
-- in their order (DESIGN.md §2), but where that is outside the package.
-- A @..@ takes away the directory's last segment, and a file that climbs
-- out of the package from a directory is not there. It is an error only
-- when it is outside the package from every one. The first that exists
-- is the one.
mainCandidates :: SourceFile -> BuildFields -> Validation (NonEmpty ConfigureError) [PackagePath]
mainCandidates file@(SourceFile up below) fs =
  case [PackagePath (reverse (drop up (reverse dir)) ++ below) | PackagePath dir <- hsSourceDirs fs, length dir >= up] of
    [] -> failure (MainOutsidePackage file)
    candidates -> Success (distinctPaths candidates)
  where
    distinctPaths = foldr (\p acc -> p : filter (/= p) acc) []
