{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The value syntax of the model's fields, read from the bytes.
--
-- Each parser takes what any @cabal-version@ allows: a file is not
-- refused for a construct newer than the version it declares, which
-- @Cabal-syntax@ refuses. Accepting more than cabal is never a problem
-- (DESIGN.md §7); reading a value cabal accepts differently is a bug.
module Latti.Package.Value
  ( dependencies
  , moduleNames
  , tokens
  , boolean
  , packageNameValue
  , versionValue
  , versionRangeValue
  , trimmed
  ) where

import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Short as SBS
import qualified Data.ByteString.Unsafe as BU
import qualified Data.Set as Set
import Data.Word (Word8)

import Latti.Package

-- | The outcome of one parser: nothing, or a value and the offset after it.
data R a = No | Yes !Int a

-- | The byte at an offset, or NUL past the end, which is in no class below.
at :: B.ByteString -> Int -> Word8
at s i
  | i < B.length s = BU.unsafeIndex s i
  | otherwise = 0
{-# INLINE at #-}

spaces :: B.ByteString -> Int -> Int
spaces s = go
  where
    go !i
      | isSpace8 (at s i) = go (i + 1)
      | nbsp s i = go (i + 2)
      | otherwise = i

isSpace8, isDigit8 :: Word8 -> Bool
isSpace8 c = c == 32 || (c >= 9 && c <= 13)
isDigit8 c = c >= 48 && c <= 57

-- | Whether a no-break space, which is white space to cabal, is at an
-- offset: the one character outside ASCII that published files have
-- between the elements of a list.
nbsp :: B.ByteString -> Int -> Bool
nbsp s i = at s i == 0xC2 && at s (i + 1) == 0xA0

-- | Whether a letter or a digit is at an offset. A byte outside ASCII is
-- part of a letter or a digit cabal would take, the no-break space apart.
alphaNum :: B.ByteString -> Int -> Bool
alphaNum s i = isDigit8 c || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 128 && not (nbsp s i))
  where
    c = at s i

slice :: B.ByteString -> Int -> Int -> B.ByteString
slice s i j = BU.unsafeTake (j - i) (BU.unsafeDrop i s)

short :: B.ByteString -> Int -> Int -> SBS.ShortByteString
short s i j = SBS.toShort (slice s i j)

-- | A value without the white space around it.
trimmed :: B.ByteString -> B.ByteString
trimmed = B.dropWhileEnd isSpace8 . B.dropWhile isSpace8

-- | A whole value by one parser, white space around it allowed.
whole :: (B.ByteString -> Int -> R a) -> B.ByteString -> Maybe a
whole p s = case p s (spaces s 0) of
  Yes j a | spaces s j >= B.length s -> Just a
  _ -> Nothing

-------------------------------------------------------------------------------
-- Names and versions
-------------------------------------------------------------------------------

-- | A package or component name: letters, digits and dashes.
name :: B.ByteString -> Int -> R SBS.ShortByteString
name s i0 = go i0
  where
    go !i
      | alphaNum s i || at s i == 45 = go (i + 1)
      | i == i0 = No
      | otherwise = Yes i (short s i0 i)

packageNameValue :: B.ByteString -> Maybe PackageName
packageNameValue = whole (\s i -> case name s i of No -> No; Yes j n -> Yes j (PackageName n))

-- | Dot-separated numbers, and whether they end in @.*@. Tags after them
-- (@-rc1@), which cabal warns about, are dropped.
versionOrWildcard :: B.ByteString -> Int -> R (Bool, Version)
versionOrWildcard s = go []
  where
    go acc i = case number i i 0 of
      No -> No
      Yes j x
        | at s j == 46 ->
            if at s (j + 1) == 42
              then Yes (j + 2) (True, Version (reverse (x : acc)))
              else go (x : acc) (j + 1)
        | otherwise -> Yes (tags j) (False, Version (reverse (x : acc)))

    number :: Int -> Int -> Int -> R Int
    number i0 !i !x
      | isDigit8 c = number i0 (i + 1) (x * 10 + fromIntegral (c - 48))
      | i == i0 = No
      | otherwise = Yes i x
      where
        c = at s i

    tags !i
      | at s i == 45 && alphaNum s (i + 1) = tags (alphaNums (i + 1))
      | otherwise = i
    alphaNums !i
      | alphaNum s i = alphaNums (i + 1)
      | otherwise = i

version :: B.ByteString -> Int -> R Version
version s i = case versionOrWildcard s i of
  Yes j (False, v) -> Yes j v
  _ -> No

versionValue :: B.ByteString -> Maybe Version
versionValue = whole version

-------------------------------------------------------------------------------
-- Version ranges
-------------------------------------------------------------------------------

isOperator8 :: Word8 -> Bool
isOperator8 c = c == 60 || c == 61 || c == 62 || c == 94

-- | A version range: @||@ over @&&@ over comparisons and parentheses, both
-- operators associating to the right, as cabal reads them.
versionRange :: B.ByteString -> Int -> R VersionRange
versionRange s = expr
  where
    expr i = case term (spaces s i) of
      No -> No
      Yes j t
        | at s k == 124 && at s (k + 1) == 124 -> case expr (k + 2) of
            No -> No
            Yes m e -> Yes m (UnionVersionRanges t e)
        | otherwise -> Yes k t
        where
          k = spaces s j

    term i = case factor i of
      No -> No
      Yes j f
        | at s k == 38 && at s (k + 1) == 38 -> case term (spaces s (k + 2)) of
            No -> No
            Yes m t -> Yes m (IntersectVersionRanges f t)
        | otherwise -> Yes k f
        where
          k = spaces s j

    factor i
      | at s i == 40 = case expr (i + 1) of
          No -> No
          Yes j e
            | at s k == 41 -> Yes (spaces s (k + 1)) e
            | otherwise -> No
            where
              k = spaces s j
      | "-any" `B.isPrefixOf` B.drop i s = Yes (i + 4) AnyVersion
      | "-none" `B.isPrefixOf` B.drop i s = Yes (i + 5) NoVersion
      | otherwise = comparison i

    comparison i =
      let j = operatorEnd i
          k = spaces s j
          op = slice s i j
       in if at s k == 123
            then versionSet op (k + 1)
            else case versionOrWildcard s k of
              No -> No
              Yes m (wild, v) -> case (B8.unpack op, wild) of
                ("==", False) -> Yes m (ThisVersion v)
                ("==", True) -> Yes m (WithinVersion v)
                ("^>=", False) -> Yes m (MajorBoundVersion v)
                (">=", False) -> Yes m (OrLaterVersion v)
                ("<", False) -> Yes m (EarlierVersion v)
                ("<=", False) -> Yes m (OrEarlierVersion v)
                (">", False) -> Yes m (LaterVersion v)
                _ -> No

    -- @== { 1.0, 1.2 }@ and @^>= { … }@: the union of the comparisons.
    versionSet op i0 = case B8.unpack op of
      "==" -> set ThisVersion
      "^>=" -> set MajorBoundVersion
      _ -> No
      where
        set f = case members (spaces s i0) [] of
          Just (j, vs@(_ : _)) -> Yes j (foldr1 UnionVersionRanges (map f vs))
          _ -> No
        members i acc = case version s i of
          No -> Nothing
          Yes j v
            | at s k == 44 -> members (spaces s (k + 1)) (v : acc)
            | at s k == 125 -> Just (k + 1, reverse (v : acc))
            | otherwise -> Nothing
            where
              k = spaces s j

    operatorEnd !i
      | isOperator8 (at s i) = operatorEnd (i + 1)
      | otherwise = i

versionRangeValue :: B.ByteString -> Maybe VersionRange
versionRangeValue = whole versionRange

-------------------------------------------------------------------------------
-- Dependencies
-------------------------------------------------------------------------------

-- | A comma-separated list of dependencies, which may start or end with a
-- comma.
dependencies :: B.ByteString -> Maybe [Dependency]
dependencies s = start (spaces s 0)
  where
    n = B.length s

    start i
      | i >= n = Just []
      | at s i == 44 = elements (spaces s (i + 1)) []
      | otherwise = elements i []

    elements i acc = case dependency s i of
      No -> Nothing
      Yes j d
        | k >= n -> Just (reverse (d : acc))
        | at s k == 44 ->
            let m = spaces s (k + 1)
             in if m >= n then Just (reverse (d : acc)) else elements m (d : acc)
        | otherwise -> Nothing
        where
          k = spaces s j

-- | @name@, @name:sublibrary@ or @name:{sublibrary, …}@, then a version
-- range or none. A sublibrary named like the package is its main library.
dependency :: B.ByteString -> Int -> R Dependency
dependency s i = case name s i of
  No -> No
  Yes j pkg
    | at s j == 58 ->
        if at s (j + 1) == 123
          then case libraries (spaces s (j + 2)) [] of
            Just (k, libs@(_ : _)) -> range pkg k (Set.fromList (map (library pkg) libs))
            _ -> No
          else case name s (j + 1) of
            No -> No
            Yes k lib -> range pkg k (Set.singleton (library pkg lib))
    | otherwise -> range pkg j (Set.singleton MainLibrary)
  where
    library pkg lib
      | lib == pkg = MainLibrary
      | otherwise = SubLibrary (ComponentName lib)

    libraries k acc = case name s k of
      No -> Nothing
      Yes m lib
        | at s q == 44 -> libraries (spaces s (q + 1)) (lib : acc)
        | at s q == 125 -> Just (q + 1, reverse (lib : acc))
        | otherwise -> Nothing
        where
          q = spaces s m

    range pkg k libs
      | c == 40 || isOperator8 c || c == 45 = case versionRange s m of
          No -> No
          Yes e vr -> Yes e (Dependency (PackageName pkg) vr libs)
      | otherwise = Yes m (Dependency (PackageName pkg) AnyVersion libs)
      where
        m = spaces s k
        c = at s m

-------------------------------------------------------------------------------
-- Lists of names
-------------------------------------------------------------------------------

-- | A list of module names, separated by white space, commas or both.
-- A name may be in double quotes.
moduleNames :: B.ByteString -> Maybe [ModuleName]
moduleNames s = go (separators 0) []
  where
    n = B.length s

    separators !i
      | isSpace8 c || c == 44 = separators (i + 1)
      | nbsp s i = separators (i + 2)
      | otherwise = i
      where
        c = at s i

    go i acc
      | i >= n = Just (reverse acc)
      | at s i == 34 = case moduleName (i + 1) (i + 1) of
          Just j | at s j == 34 -> go (separators (j + 1)) (ModuleName (short s (i + 1) j) : acc)
          _ -> Nothing
      | otherwise = case moduleName i i of
          Just j -> go (separators j) (ModuleName (short s i j) : acc)
          Nothing -> Nothing

    moduleName i0 !i
      | alphaNum s i || c == 95 || c == 39 || c == 46 = moduleName i0 (i + 1)
      | i == i0 = Nothing
      | otherwise = Just i
      where
        c = at s i

-- | A comma-separated list of words, which may start or end with a comma,
-- as @import:@ has it. A word in double quotes is taken without them.
tokens :: B.ByteString -> Maybe [B.ByteString]
tokens s = go (separators 0) []
  where
    n = B.length s

    separators !i
      | isSpace8 c || c == 44 = separators (i + 1)
      | nbsp s i = separators (i + 2)
      | otherwise = i
      where
        c = at s i

    go i acc
      | i >= n = Just (reverse acc)
      | at s i == 34 =
          let j = quoted (i + 1)
           in if at s j == 34 then go (separators (j + 1)) (slice s (i + 1) j : acc) else Nothing
      | otherwise =
          let j = word i
           in go (separators j) (slice s i j : acc)

    quoted !i
      | i >= n || at s i == 34 = i
      | otherwise = quoted (i + 1)
    word !i
      | i >= n || isSpace8 c || c == 44 || nbsp s i = i
      | otherwise = word (i + 1)
      where
        c = at s i

-- | @True@ or @False@, in any case.
boolean :: B.ByteString -> Maybe Bool
boolean s = case B8.map lower (trimmed s) of
  "true" -> Just True
  "false" -> Just False
  _ -> Nothing
  where
    lower c
      | c >= 'A' && c <= 'Z' = toEnum (fromEnum c + 32)
      | otherwise = c
