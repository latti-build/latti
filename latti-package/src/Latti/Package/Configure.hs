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
  , Configured (..)
  , ConfigureError (..)
  , configure
  , configureWith
  , buildInfoFor
  , mainCandidates
  ) where

import Data.ByteString.Short (ShortByteString)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map

import Latti.Package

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

-- | Whether a condition holds, or the flag it needs and the environment
-- does not assign. A flag is needed only where the answer depends on it:
-- @false && flag(x)@ is false whatever @x@ is.
holds :: Environment -> Condition -> Either FlagName Bool
holds env = go
  where
    go c = case c of
      Lit b -> Right b
      Not x -> not <$> go x
      And x y -> case (go x, go y) of
        (Right False, _) -> Right False
        (_, Right False) -> Right False
        (x', y') -> (&&) <$> x' <*> y'
      Or x y -> case (go x, go y) of
        (Right True, _) -> Right True
        (_, Right True) -> Right True
        (x', y') -> (||) <$> x' <*> y'
      Flag f -> maybe (Left f) Right (Map.lookup f (environmentFlags env))
      OS os -> Right (os == environmentOS env)
      Arch arch -> Right (arch == environmentArch env)
      Impl comp range ->
        Right (comp == environmentCompiler env && environmentCompilerVersion env `withinRange` range)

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

-- | A component configured: its kind, its blocks that hold joined in
-- order, and where its @main-is@ may be.
data Configured = Configured
  { configuredKind :: ComponentKind
  , configuredFields :: BuildFields
  -- ^ With the package's directory as the one source directory where no
  -- block names one, as cabal fills it in; and without @main-is@ where
  -- the interface is not 'ExitcodeStdio', as cabal drops it.
  , configuredMain :: [PackagePath]
  -- ^ The file @main-is@ names, below each source directory in their
  -- order, but where that is outside the package; none without
  -- @main-is@. The first that exists is the one.
  }
  deriving (Eq, Show)

data ConfigureError
  = -- | A condition the answer depends on names a flag the environment
    -- does not assign.
    UnassignedFlag FlagName
  | -- | @main-is@ is outside the package from every source directory.
    MainOutsidePackage SourceFile
  deriving (Eq, Show)

-- | The component for the environment.
configure :: Environment -> Component -> Either ConfigureError Configured
configure env = configureWith env Nothing

-- | The component for the environment, with build fields that come from
-- elsewhere joined before it: a Configure package's @.buildinfo@
-- (DESIGN.md §3), which cabal joins before the component's own once that
-- is configured.
configureWith :: Environment -> Maybe BuildFields -> Component -> Either ConfigureError Configured
configureWith env before (Component kind blocks) = do
  held <- traverse hold blocks
  let joined = maybe id (<>) before (sourceDirs (dropMain (mconcat (concat held))))
  main <- mainCandidates joined
  Right Configured{configuredKind = kind, configuredFields = joined, configuredMain = main}
  where
    hold (Guarded c fs) = case holds env c of
      Left f -> Left (UnassignedFlag f)
      Right b -> Right [fs | b]
    sourceDirs fs
      | null (hsSourceDirs fs) = fs{hsSourceDirs = [PackagePath []]}
      | otherwise = fs
    dropMain fs = case kind of
      Library _ -> fs{mainIs = Nothing}
      Executable _ -> fs
      _ | interface fs == Just ExitcodeStdio -> fs
        | otherwise -> fs{mainIs = Nothing}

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

-- | @main-is@ joined with each source directory (DESIGN.md §2): a @..@
-- takes away the directory's last segment, and a file that climbs out of
-- the package from a directory is not there. It is an error only when it
-- is outside the package from every one.
mainCandidates :: BuildFields -> Either ConfigureError [PackagePath]
mainCandidates fs = case mainIs fs of
  Nothing -> Right []
  Just file@(SourceFile up below) ->
    case [PackagePath (reverse (drop up (reverse dir)) ++ below) | PackagePath dir <- hsSourceDirs fs, length dir >= up] of
      [] -> Left (MainOutsidePackage file)
      candidates -> Right (distinctPaths candidates)
  where
    distinctPaths = foldr (\p acc -> p : filter (/= p) acc) []
