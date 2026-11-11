-- | @allow-newer:@ and @allow-older:@ over the package model (DESIGN.md
-- §4): a dependency's version range with its upper or its lower bound
-- dropped, as cabal-install drops it from @Cabal-syntax@'s description
-- ("Distribution.Client.Dependency", @relaxPackageDeps@), so that the
-- model and the description stay in step.
--
-- cabal drops a bound in one of two ways. An entry without @^@ drops the
-- bound of the range's set of versions: the range is read as its
-- intervals, the last loses its upper bound or the first its lower one,
-- and the result is those intervals, written out. An entry with @^@ drops
-- the bound only where an operator @^>=@ wrote it, and leaves the rest of
-- the range as written. The intervals are cabal's, to what it takes for
-- empty and for touching, so the result allows the versions cabal's does;
-- the test suite @relax@ compares the two.
module Latti.Relax
  ( Bound (..)
  , Form (..)
  , relaxRange
  , relaxDependencies
  ) where

import Data.List (sortBy)

import Latti.Package

-- | Which bound is dropped: the upper by @allow-newer:@, the lower by
-- @allow-older:@.
data Bound = Upper | Lower
  deriving (Eq, Show)

-- | Which ranges lose it: every range (@allow-newer: foo@), or only where
-- @^>=@ wrote the bound (@allow-newer: ^foo@).
data Form = Every | Caret
  deriving (Eq, Show)

-- | A range with the bound dropped.
relaxRange :: Bound -> Form -> VersionRange -> VersionRange
relaxRange Upper Every = fromIntervals . relaxLast . toIntervals
relaxRange Lower Every = fromIntervals . relaxFirst . toIntervals
relaxRange Upper Caret = caret OrLaterVersion
relaxRange Lower Caret = caret (EarlierVersion . majorUpperBound)

-- | The package with the ranges of its @build-depends@, in every block of
-- every component, and of its @setup-depends@ relaxed, for the packages
-- the function says how: what cabal-install relaxes of a description. The
-- range of a build tool is not relaxed, as cabal does not relax it.
relaxDependencies :: Bound -> (PackageName -> Maybe Form) -> Package -> Package
relaxDependencies bound how pkg =
  (mapBuildFields (\fs -> fs{buildDepends = map relax (buildDepends fs)}) pkg)
    { packageSetupDepends = map relax <$> packageSetupDepends pkg
    }
  where
    relax d@(Dependency name range libs) = case how name of
      Nothing -> d
      Just form -> Dependency name (relaxRange bound form range) libs

-- | Every @^>= v@ of the range in place of what the function gives of
-- @v@; the rest as written.
caret :: (Version -> VersionRange) -> VersionRange -> VersionRange
caret f = go
  where
    go range = case range of
      MajorBoundVersion v -> f v
      UnionVersionRanges a b -> UnionVersionRanges (go a) (go b)
      IntersectVersionRanges a b -> IntersectVersionRanges (go a) (go b)
      _ -> range

-------------------------------------------------------------------------------
-- Intervals, as @Cabal-syntax@'s "Distribution.Types.VersionInterval" has
-- them
-------------------------------------------------------------------------------

data Closure = Exclusive | Inclusive
  deriving (Eq, Show)

data LowerBound = LowerBound Version Closure
  deriving (Eq, Show)

data UpperBound = NoUpperBound | UpperBound Version Closure
  deriving (Eq, Show)

data Interval = Interval LowerBound UpperBound
  deriving (Eq, Show)

version0 :: Version
version0 = Version [0]

zeroLowerBound :: LowerBound
zeroLowerBound = LowerBound version0 Inclusive

-- | @^>= v@ allows up to this, exclusive: @^>= 1.2.3@ to 1.3.
majorUpperBound :: Version -> Version
majorUpperBound (Version ds) = Version $ case ds of
  [] -> [0, 1]
  [m] -> [m, 1]
  m1 : m2 : _ -> [m1, m2 + 1]

-- | @== v.*@ allows up to this, exclusive: @== 1.2.*@ to 1.3.
wildcardUpperBound :: Version -> Version
wildcardUpperBound (Version ds) = Version (init ds ++ [last ds + 1])

-- | The range's versions as intervals, increasing, none empty, none
-- touching another.
toIntervals :: VersionRange -> [Interval]
toIntervals = merge . leaves
  where
    leaves range = case range of
      AnyVersion -> [Interval zeroLowerBound NoUpperBound]
      NoVersion -> []
      ThisVersion v -> [Interval (LowerBound v Inclusive) (UpperBound v Inclusive)]
      LaterVersion v -> [Interval (LowerBound v Exclusive) NoUpperBound]
      OrLaterVersion v -> [Interval (LowerBound v Inclusive) NoUpperBound]
      EarlierVersion v
        | v == version0 -> []
        | otherwise -> [Interval zeroLowerBound (UpperBound v Exclusive)]
      OrEarlierVersion v -> [Interval zeroLowerBound (UpperBound v Inclusive)]
      MajorBoundVersion v -> [Interval (LowerBound v Inclusive) (UpperBound (majorUpperBound v) Exclusive)]
      WithinVersion v -> [Interval (LowerBound v Inclusive) (UpperBound (wildcardUpperBound v) Exclusive)]
      UnionVersionRanges a b -> leaves a ++ leaves b
      IntersectVersionRanges a b ->
        filter nonEmpty [intersect x y | x <- merge (leaves a), y <- merge (leaves b)]

-- | Sorted by lower bound, and those that overlap or touch joined.
merge :: [Interval] -> [Interval]
merge = go . sortBy lowerFirst
  where
    go [] = []
    go (Interval l u : rest) = joined l u rest
    joined l NoUpperBound _ = [Interval l NoUpperBound]
    joined l u [] = [Interval l u]
    joined l u (Interval l' u' : rest)
      | apart u l' = Interval l u : joined l' u' rest
      | otherwise = joined l (unionUpper u u') rest

    lowerFirst (Interval (LowerBound v c) _) (Interval (LowerBound w d) _) =
      compare v w <> closureOrder c d
    closureOrder Inclusive Exclusive = LT
    closureOrder Exclusive Inclusive = GT
    closureOrder _ _ = EQ

-- | Whether an upper bound ends before a lower bound starts, without
-- touching it.
apart :: UpperBound -> LowerBound -> Bool
apart NoUpperBound _ = False
apart (UpperBound u c) (LowerBound l d) = u < l || (u == l && c == Exclusive && d == Exclusive)

nonEmpty :: Interval -> Bool
nonEmpty (Interval _ NoUpperBound) = True
nonEmpty (Interval (LowerBound l c) (UpperBound u d)) = l < u || (l == u && c == Inclusive && d == Inclusive)

intersect :: Interval -> Interval -> Interval
intersect (Interval l u) (Interval l' u') = Interval (lower l l') (upper u u')
  where
    lower (LowerBound v c) (LowerBound w d) = case compare v w of
      EQ -> LowerBound v (both c d)
      LT -> LowerBound w d
      GT -> LowerBound v c
    upper NoUpperBound b = b
    upper b NoUpperBound = b
    upper (UpperBound v c) (UpperBound w d) = case compare v w of
      EQ -> UpperBound v (both c d)
      LT -> UpperBound v c
      GT -> UpperBound w d
    both Inclusive Inclusive = Inclusive
    both _ _ = Exclusive

unionUpper :: UpperBound -> UpperBound -> UpperBound
unionUpper NoUpperBound _ = NoUpperBound
unionUpper _ NoUpperBound = NoUpperBound
unionUpper (UpperBound v c) (UpperBound w d) = case compare v w of
  EQ -> UpperBound v (if c == Exclusive && d == Exclusive then Exclusive else Inclusive)
  LT -> UpperBound w d
  GT -> UpperBound v c

relaxLast :: [Interval] -> [Interval]
relaxLast [] = []
relaxLast [Interval l _] = [Interval l NoUpperBound]
relaxLast (i : is) = i : relaxLast is

relaxFirst :: [Interval] -> [Interval]
relaxFirst [] = []
relaxFirst (Interval _ u : is) = Interval zeroLowerBound u : is

-- | The intervals written out as cabal writes them: their union, each the
-- intersection of its bounds, with a lower bound of @>= 0@ left out and an
-- interval of one version written @==@.
fromIntervals :: [Interval] -> VersionRange
fromIntervals [] = NoVersion
fromIntervals is = foldr1 UnionVersionRanges (map interval is)
  where
    interval (Interval (LowerBound v c) upper) = case upper of
      NoUpperBound -> lower
      UpperBound u d
        | c == Inclusive, d == Inclusive, v == u -> ThisVersion v
        | v == version0, c == Inclusive -> upperRange u d
        | otherwise -> IntersectVersionRanges lower (upperRange u d)
      where
        lower = case c of
          Inclusive -> OrLaterVersion v
          Exclusive -> LaterVersion v
    upperRange u Inclusive = OrEarlierVersion u
    upperRange u Exclusive = EarlierVersion u
