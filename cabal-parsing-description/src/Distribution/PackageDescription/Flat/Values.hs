{-# LANGUAGE BangPatterns #-}

-- | Value parsers of this package's own, for the fields where most of the
-- bytes of a @.cabal@ file are: @build-depends@, the module lists, the
-- extension lists and the option lists.
--
-- @Cabal-syntax@ parses a field's value with Parsec, one 'Char' at a time,
-- through parsers that are polymorphic in the parsing monad. The parsers here
-- read the bytes directly.
--
-- Each one recognises a /subset/ of what @Cabal-syntax@ accepts, and answers
-- 'Nothing' for everything else. The subset is the syntax that
--
-- * means the same at the given @cabal-version@ as @Cabal-syntax@ says it
--   does, and
-- * raises no warning.
--
-- So an answer is always the value @Cabal-syntax@ would have produced, with
-- nothing left to report, and on 'Nothing' the caller hands the field to
-- @Cabal-syntax@, which then produces the value, the warning or the error.
-- What falls outside the subset: anything not ASCII, quoted elements,
-- @-any@ and @-none@, version sets, version tags, @pkg:{a,b}@, a lone @--@
-- among options, and every construct newer than the file's @cabal-version@.
module Distribution.PackageDescription.Flat.Values
  ( dependencies
  , moduleNames
  , extensions
  , options
  ) where

import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Unsafe as BU
import Data.String (fromString)
import Data.Word (Word8)

import Distribution.CabalSpecVersion
import qualified Distribution.Compat.NonEmptySet as NES
import Distribution.ModuleName (ModuleName)
import Distribution.Types.Dependency (Dependency, mainLibSet, mkDependency)
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.PackageName (PackageName, mkPackageNameST)
import Distribution.Types.UnqualComponentName (mkUnqualComponentName)
import Distribution.Types.Version (Version, mkVersion)
import Distribution.Types.VersionRange
import Distribution.Utils.ShortText (unsafeFromUTF8BS)
import Language.Haskell.Extension (Extension, classifyExtension)

-- | The outcome of one parser: nothing, or a value and the offset after it.
data R a = No | Yes !Int a

-- | The byte at an offset, or NUL past the end. NUL is in no character class
-- below, so a parser that reads past the end stops there.
at :: B.ByteString -> Int -> Word8
at s i
  | i < B.length s = BU.unsafeIndex s i
  | otherwise = 0
{-# INLINE at #-}

-- | Skip what 'Data.Char.isSpace' accepts among ASCII.
spaces :: B.ByteString -> Int -> Int
spaces s = go
  where
    go !i
      | isSpace8 (at s i) = go (i + 1)
      | otherwise = i

isSpace8, isDigit8, isUpper8, isAlpha8, isAlphaNum8 :: Word8 -> Bool
isSpace8 c = c == 32 || (c >= 9 && c <= 13)
isDigit8 c = c >= 48 && c <= 57
isUpper8 c = c >= 65 && c <= 90
isAlpha8 c = isUpper8 c || (c >= 97 && c <= 122)
isAlphaNum8 c = isAlpha8 c || isDigit8 c

slice :: B.ByteString -> Int -> Int -> B.ByteString
slice s i j = BU.unsafeTake (j - i) (BU.unsafeDrop i s)

-------------------------------------------------------------------------------
-- build-depends
-------------------------------------------------------------------------------

-- | A comma-separated list of dependencies, as @build-depends@ has it.
--
-- Since @cabal-version: 2.2@ the list may start or end with a comma, but not
-- both.
dependencies :: CabalSpecVersion -> B.ByteString -> Maybe [Dependency]
dependencies csv s = start (spaces s 0)
  where
    n = B.length s
    strayComma = csv >= CabalSpecV2_2

    start i
      | i >= n = Just []
      | at s i == 44 = if strayComma then elements False (spaces s (i + 1)) [] else Nothing
      | otherwise = elements strayComma i []

    -- An element is due at @i@. @trailing@ says whether the list may end
    -- with a comma.
    elements trailing i acc = case dependency csv s i of
      No -> Nothing
      Yes j d
        | k >= n -> Just (reverse (d : acc))
        | at s k == 44 ->
            let m = spaces s (k + 1)
             in if m >= n
                  then if trailing then Just (reverse (d : acc)) else Nothing
                  else elements trailing m (d : acc)
        | otherwise -> Nothing
        where
          k = spaces s j

-- | @name@, @name range@, @name:sublibrary@ or @name:sublibrary range@.
dependency :: CabalSpecVersion -> B.ByteString -> Int -> R Dependency
dependency csv s i = case componentName s i of
  No -> No
  Yes j name
    | at s j == 58 ->
        -- The sublibrary syntax needs cabal-version 3.0.
        if csv < CabalSpecV3_0
          then No
          else case componentName s (j + 1) of
            No -> No
            Yes k lib ->
              range
                k
                (NES.singleton (LSubLibName (mkUnqualComponentName (B8.unpack lib))))
    | otherwise -> range j mainLibSet
    where
      pkg :: PackageName
      pkg = mkPackageNameST (unsafeFromUTF8BS name)

      range k libs
        | c == 40 || isOperator8 c = case rangeExpr csv s m of
            No -> No
            Yes e vr -> Yes e (mkDependency pkg vr libs)
        -- Before cabal-version 3.4 a dash starts an operator (-any, -none);
        -- from 3.4 it is not part of a dependency at all.
        | c == 45 = No
        | otherwise = Yes m (mkDependency pkg anyVersion libs)
        where
          m = spaces s k
          c = at s m

-- | A package or component name: components of letters and digits, joined by
-- dashes, each with at least one letter. Returns the bytes of the name.
componentName :: B.ByteString -> Int -> R B.ByteString
componentName s i0 = component i0
  where
    -- At the start of a component, or inside one that is all digits so far.
    component !i
      | isDigit8 c = component (i + 1)
      | isAlpha8 c = lettered (i + 1)
      | otherwise = No
      where
        c = at s i

    -- Inside a component that has a letter: the name may end here.
    lettered !i
      | isAlphaNum8 c = lettered (i + 1)
      | c == 45 = component (i + 1)
      -- Letters and digits outside ASCII are part of a name too.
      | c >= 128 = No
      | otherwise = Yes i (slice s i0 i)
      where
        c = at s i

isOperator8 :: Word8 -> Bool
isOperator8 c = c == 60 || c == 61 || c == 62 || c == 94

-- | A version range: @||@ over @&&@ over comparisons and parentheses, both
-- operators associating to the right.
rangeExpr :: CabalSpecVersion -> B.ByteString -> Int -> R VersionRange
rangeExpr csv s = expr
  where
    -- @||@ and @&&@ are warned about before cabal-version 1.8.
    operators = csv >= CabalSpecV1_8

    expr i = case term (spaces s i) of
      No -> No
      Yes j t
        | at s k == 124 && at s (k + 1) == 124 ->
            if operators
              then case expr (k + 2) of
                No -> No
                Yes m e -> Yes m (unionVersionRanges t e)
              else No
        | otherwise -> Yes k t
        where
          k = spaces s j

    term i = case factor i of
      No -> No
      Yes j f
        | at s k == 38 && at s (k + 1) == 38 ->
            if operators
              then case term (spaces s (k + 2)) of
                No -> No
                Yes m t -> Yes m (intersectVersionRanges f t)
              else No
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
      | otherwise = comparison i

    comparison i =
      let j = operatorEnd i
          -- A dash glued to the operator is part of it before 3.4.
          glued = at s j == 45
       in if glued
            then No
            else case version s (spaces s j) of
              No -> No
              Yes k (wild, v)
                -- A dash after a version starts a tag, which is warned about.
                | at s k == 45 -> No
                | otherwise -> case (B8.unpack (slice s i j), wild) of
                    ("==", False) -> Yes k (thisVersion v)
                    -- Wildcards are warned about before cabal-version 1.6.
                    ("==", True) | csv >= CabalSpecV1_6 -> Yes k (withinVersion v)
                    -- The caret operator needs cabal-version 2.0.
                    ("^>=", False) | csv >= CabalSpecV2_0 -> Yes k (majorBoundVersion v)
                    (">=", False) -> Yes k (orLaterVersion v)
                    ("<", False) -> Yes k (earlierVersion v)
                    ("<=", False) -> Yes k (orEarlierVersion v)
                    (">", False) -> Yes k (laterVersion v)
                    _ -> No

    operatorEnd !i
      | isOperator8 (at s i) = operatorEnd (i + 1)
      | otherwise = i

-- | Dot-separated numbers, optionally ending in @.*@; the flag says whether
-- they do. A number has at most nine digits and no leading zero.
version :: B.ByteString -> Int -> R (Bool, Version)
version s = go []
  where
    go acc i = case number i i 0 of
      No -> No
      Yes j x
        | at s j == 46 ->
            if at s (j + 1) == 42
              then Yes (j + 2) (True, mkVersion (reverse (x : acc)))
              else go (x : acc) (j + 1)
        | otherwise -> Yes j (False, mkVersion (reverse (x : acc)))

    number :: Int -> Int -> Int -> R Int
    number i0 !i !x
      | isDigit8 c = number i0 (i + 1) (x * 10 + fromIntegral (c - 48))
      | i == i0 = No
      | i - i0 > 9 = No
      | i - i0 > 1 && at s i0 == 48 = No
      | otherwise = Yes i x
      where
        c = at s i

-------------------------------------------------------------------------------
-- Lists with optional commas
-------------------------------------------------------------------------------

-- | A list whose elements are separated by white space, or each from the
-- next by a comma.
--
-- @Cabal-syntax@ also accepts a mixture before @cabal-version: 3.0@ and a
-- leading or trailing comma from it; neither is common, and both are left to
-- it.
spacedOrCommaed :: (B.ByteString -> Int -> R a) -> B.ByteString -> Maybe [a]
spacedOrCommaed element s = start (spaces s 0)
  where
    n = B.length s

    start i
      | i >= n = Just []
      | otherwise = case element s i of
          No -> Nothing
          Yes j x
            | k >= n -> Just [x]
            | at s k == 44 -> commas (spaces s (k + 1)) [x]
            | otherwise -> blanks k [x]
            where
              k = spaces s j

    blanks i acc
      | i >= n = Just (reverse acc)
      | otherwise = case element s i of
          No -> Nothing
          Yes j x -> blanks (spaces s j) (x : acc)

    commas i acc = case element s i of
      No -> Nothing
      Yes j x
        | k >= n -> Just (reverse (x : acc))
        | at s k == 44 -> commas (spaces s (k + 1)) (x : acc)
        | otherwise -> Nothing
        where
          k = spaces s j

-------------------------------------------------------------------------------
-- Module lists
-------------------------------------------------------------------------------

-- | A list of module names, as @exposed-modules@ and @other-modules@ have
-- it.
moduleNames :: B.ByteString -> Maybe [ModuleName]
moduleNames = spacedOrCommaed moduleName

-- | Dot-separated components, each an upper-case letter followed by letters,
-- digits, underscores and primes.
moduleName :: B.ByteString -> Int -> R ModuleName
moduleName s i0 = component i0
  where
    component i
      | isUpper8 (at s i) = rest (i + 1)
      | otherwise = No

    rest !i
      | isAlphaNum8 c || c == 95 || c == 39 = rest (i + 1)
      | c == 46 = component (i + 1)
      -- Letters and digits outside ASCII are part of a name too.
      | c >= 128 = No
      | otherwise = Yes i (fromString (B8.unpack (slice s i0 i)))
      where
        c = at s i

-------------------------------------------------------------------------------
-- Extension lists
-------------------------------------------------------------------------------

-- | A list of language extensions, as @default-extensions@ and
-- @other-extensions@ have it. A name @Cabal-syntax@ does not know is an
-- extension too, an unknown one, and not an error.
extensions :: B.ByteString -> Maybe [Extension]
extensions = spacedOrCommaed extension
  where
    extension s i0 = go i0
      where
        go !i
          | isAlphaNum8 c = go (i + 1)
          | i == i0 = No
          -- Letters and digits outside ASCII are part of a name too.
          | c >= 128 = No
          | otherwise = Yes i (classifyExtension (B8.unpack (slice s i0 i)))
          where
            c = at s i

-------------------------------------------------------------------------------
-- Option lists
-------------------------------------------------------------------------------

-- | A list of options, as @ghc-options@ and its like have it: words separated
-- by white space, a comma being part of a word.
--
-- A word that starts with a double quote is a Haskell string to
-- @Cabal-syntax@, and a lone @--@ is warned about, since there are no
-- end-of-line comments. Outside ASCII there is white space this parser does
-- not know.
options :: B.ByteString -> Maybe [String]
options s
  | B.any (>= 128) s = Nothing
  | otherwise = go (spaces s 0) []
  where
    n = B.length s

    go i acc
      | i >= n = Just (reverse acc)
      | at s i == 34 = Nothing
      | j - i == 2 && at s i == 45 && at s (i + 1) == 45 = Nothing
      | otherwise = go (spaces s j) (B8.unpack (slice s i j) : acc)
      where
        j = wordEnd i

    wordEnd !i
      | i >= n || isSpace8 (at s i) = i
      | otherwise = wordEnd (i + 1)
