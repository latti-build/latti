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
  , exeDependencies
  , legacyTools
  , pkgconfigDependencies
  , mixinList
  , buildTypeValue
  , moduleNames
  , moduleReexports
  , interfaceValue
  , visibilityValue
  , tokens
  , tokenList
  , optionList
  , nameList
  , languageValue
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
import Data.Bits (shiftR, (.&.), (.|.))
import Data.Char (ord)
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
moduleNames s = go (separators s 0) []
  where
    n = B.length s

    go i acc
      | i >= n = Just (reverse acc)
      | at s i == 34 = case nameEnd (i + 1) (i + 1) of
          Just j | at s j == 34 -> go (separators s (j + 1)) (ModuleName (short s (i + 1) j) : acc)
          _ -> Nothing
      | otherwise = case nameEnd i i of
          Just j -> go (separators s j) (ModuleName (short s i j) : acc)
          Nothing -> Nothing

    nameEnd i0 !i
      | alphaNum s i || c == 95 || c == 39 || c == 46 = nameEnd i0 (i + 1)
      | i == i0 = Nothing
      | otherwise = Just i
      where
        c = at s i

-- | A comma-separated list of words, which may start or end with a comma,
-- as @import:@ has it. A word in double quotes is taken without them.
tokens :: B.ByteString -> Maybe [B.ByteString]
tokens s = go (separators s 0) []
  where
    n = B.length s

    go i acc
      | i >= n = Just (reverse acc)
      | at s i == 34 =
          let j = closing (i + 1)
           in if at s j == 34 then go (separators s (j + 1)) (slice s (i + 1) j : acc) else Nothing
      | otherwise =
          let j = word i
           in go (separators s j) (slice s i j : acc)

    closing !i
      | i >= n || at s i == 34 = i
      | otherwise = closing (i + 1)
    word !i
      | i >= n || isSpace8 c || c == 44 || nbsp s i = i
      | otherwise = word (i + 1)
      where
        c = at s i

-- | A list of tokens, as the path, header and library fields have them:
-- each a Haskell string or a run of anything but white space and commas,
-- separated by white space, commas or both.
tokenList :: B.ByteString -> Maybe [B.ByteString]
tokenList s = go (separators s 0) []
  where
    n = B.length s
    go i acc
      | i >= n = Just (reverse acc)
      | at s i == 34 = case haskellString s i of
          Yes j t -> go (separators s j) (t : acc)
          No -> Nothing
      | otherwise =
          let j = word i
           in go (separators s j) (slice s i j : acc)
    word !i
      | i >= n || isSpace8 c || c == 44 || nbsp s i = i
      | otherwise = word (i + 1)
      where
        c = at s i

-- | A list of options, as @ghc-options@ and its like have it: each a
-- Haskell string or a run of anything but white space, a comma included,
-- separated by white space.
optionList :: B.ByteString -> Maybe [SBS.ShortByteString]
optionList s = go (spaces s 0) []
  where
    n = B.length s
    go i acc
      | i >= n = Just (reverse acc)
      | at s i == 34 = case haskellString s i of
          Yes j t -> go (spaces s j) (SBS.toShort t : acc)
          No -> Nothing
      | otherwise =
          let j = word i
           in go (spaces s j) (short s i j : acc)
    word !i
      | i >= n || isSpace8 (at s i) || nbsp s i = i
      | otherwise = word (i + 1)

-- | A list of names of letters and digits, each in double quotes or not,
-- separated by white space, commas or both: languages and extensions.
nameList :: B.ByteString -> Maybe [SBS.ShortByteString]
nameList s = go (separators s 0) []
  where
    n = B.length s
    go i acc
      | i >= n = Just (reverse acc)
      | otherwise = case quoted letters s i of
          Yes j x -> go (separators s j) (x : acc)
          No -> Nothing

-- | @default-language@: one name of letters and digits, in double quotes
-- or not.
languageValue :: B.ByteString -> Maybe Language
languageValue = fmap Language . whole (quoted letters)

-- | A name of letters and digits.
letters :: B.ByteString -> Int -> R SBS.ShortByteString
letters s i0 = go i0
  where
    go !i
      | alphaNum s i = go (i + 1)
      | i == i0 = No
      | otherwise = Yes i (short s i0 i)

-- | White space and commas.
separators :: B.ByteString -> Int -> Int
separators s = go
  where
    go !i
      | isSpace8 c || c == 44 = go (i + 1)
      | nbsp s i = go (i + 2)
      | otherwise = i
      where
        c = at s i

-- | A Haskell string literal at an offset, as its bytes in UTF-8, with
-- every escape Haskell has: @\\n@, @\\65@, @\\x41@, @\\o101@, @\\NUL@,
-- @\\^A@, the empty @\\&@ and a gap of white space between backslashes.
haskellString :: B.ByteString -> Int -> R B.ByteString
haskellString s i0 = go (i0 + 1) []
  where
    go !i acc
      | c == 34 = Yes (i + 1) (B.pack (concatMap utf8 (reverse acc)))
      | c == 92 = escape (i + 1) acc
      | c >= 128 = go (i + 1) (negate (fromIntegral c) : acc)
      -- A control character up to SUB is not in a string, to cabal.
      | c > 26 = go (i + 1) (fromIntegral c : acc)
      | otherwise = No
      where
        c = at s i

    -- A character as UTF-8; a byte outside ASCII, written in the string,
    -- is kept negated and goes through as it is.
    utf8 :: Int -> [Word8]
    utf8 x
      | x < 0 = [fromIntegral (negate x)]
      | x < 0x80 = [fromIntegral x]
      | x < 0x800 = map fromIntegral [0xC0 .|. shiftR x 6, 0x80 .|. (x .&. 0x3F)]
      | x < 0x10000 = map fromIntegral [0xE0 .|. shiftR x 12, 0x80 .|. (shiftR x 6 .&. 0x3F), 0x80 .|. (x .&. 0x3F)]
      | otherwise = map fromIntegral [0xF0 .|. shiftR x 18, 0x80 .|. (shiftR x 12 .&. 0x3F), 0x80 .|. (shiftR x 6 .&. 0x3F), 0x80 .|. (x .&. 0x3F)]

    escape i acc
      | c == 38 = go (i + 1) acc
      | isSpace8 c || nbsp s i =
          let j = spaces s i
           in if at s j == 92 then go (j + 1) acc else No
      | Just x <- lookup c simple = go (i + 1) (x : acc)
      | c == 94 =
          let d = at s (i + 1)
           in if d >= 64 && d <= 90 then go (i + 2) (fromIntegral d - 64 : acc) else No
      | c == 111 = number 8 (i + 1) acc
      | c == 120 = number 16 (i + 1) acc
      | isDigit8 c = number 10 i acc
      | otherwise = case [(k, x) | (k, x) <- asciiNames, k `B.isPrefixOf` B.drop i s] of
          (k, x) : _ -> go (i + B.length k) (x : acc)
          [] -> No
      where
        c = at s i

    number :: Int -> Int -> [Int] -> R B.ByteString
    number base i0' acc = digits i0' 0
      where
        digits !i !x = case digit (at s i) of
          Just d | d < base -> if x * base + d > 0x10FFFF then No else digits (i + 1) (x * base + d)
          _
            | i == i0' -> No
            | otherwise -> go i (x : acc)
        digit c
          | isDigit8 c = Just (fromIntegral c - 48)
          | c >= 65 && c <= 70 = Just (fromIntegral c - 55)
          | c >= 97 && c <= 102 = Just (fromIntegral c - 87)
          | otherwise = Nothing

    simple = zip (map (fromIntegral . ord) "abfnrtv\\\"'") (map ord "\a\b\f\n\r\t\v\\\"'")
    -- The three-letter names first, so that SOH is not SO and H.
    asciiNames =
      zip
        (map B8.pack (words "NUL SOH STX ETX EOT ENQ ACK BEL DLE DC1 DC2 DC3 DC4 NAK SYN ETB CAN SUB ESC DEL BS HT LF VT FF CR SO SI EM FS GS RS US SP"))
        [0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23, 24, 26, 27, 127, 8, 9, 10, 11, 12, 13, 14, 15, 25, 28, 29, 30, 31, 32]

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

-------------------------------------------------------------------------------
-- Comma-separated lists
-------------------------------------------------------------------------------

-- | A comma-separated list, which may start or end with a comma.
commaList :: (B.ByteString -> Int -> R a) -> B.ByteString -> Maybe [a]
commaList element s = start (spaces s 0)
  where
    n = B.length s

    start i
      | i >= n = Just []
      | at s i == 44 = elements (spaces s (i + 1)) []
      | otherwise = elements i []

    elements i acc = case element s i of
      No -> Nothing
      Yes j x
        | k >= n -> Just (reverse (x : acc))
        | at s k == 44 ->
            let m = spaces s (k + 1)
             in if m >= n then Just (reverse (x : acc)) else elements m (x : acc)
        | otherwise -> Nothing
        where
          k = spaces s j

-- | A version range after a name, or any version where none is written.
optionalRange :: B.ByteString -> Int -> R VersionRange
optionalRange s k
  | c == 40 || isOperator8 c || c == 45 = versionRange s m
  | otherwise = Yes m AnyVersion
  where
    m = spaces s k
    c = at s m

-------------------------------------------------------------------------------
-- Build tools
-------------------------------------------------------------------------------

-- | @build-tool-depends@: @package:executable@ and a version range or
-- none.
exeDependencies :: B.ByteString -> Maybe [ExeDependency]
exeDependencies = commaList $ \s i -> case name s i of
  Yes j pkg | at s j == 58 -> case name s (j + 1) of
    Yes k exe -> case optionalRange s k of
      Yes m range -> Yes m (ExeDependency (PackageName pkg) (ComponentName exe) range)
      No -> No
    No -> No
  _ -> No

-- | The legacy @build-tools@: a tool's name and a version range or none,
-- either of them in double quotes or not.
legacyTools :: B.ByteString -> Maybe [(SBS.ShortByteString, VersionRange)]
legacyTools = commaList $ \s i -> case quoted toolName s i of
  No -> No
  Yes j tool ->
    let k = spaces s j
     in if at s k == 34
          then case versionRange s (k + 1) of
            Yes m range | at s m == 34 -> Yes (m + 1) (tool, range)
            _ -> No
          else case optionalRange s j of
            Yes m range -> Yes m (tool, range)
            No -> No
  where
    toolName s i0 = go i0
      where
        go !i
          | alphaNum s i || c == 45 || c == 43 || c == 95 = go (i + 1)
          | i == i0 = No
          | otherwise = Yes i (short s i0 i)
          where
            c = at s i

-- | A value in double quotes, or as it is.
quoted :: (B.ByteString -> Int -> R a) -> B.ByteString -> Int -> R a
quoted p s i
  | at s i == 34 = case p s (i + 1) of
      Yes j a | at s j == 34 -> Yes (j + 1) a
      _ -> No
  | otherwise = p s i

-------------------------------------------------------------------------------
-- pkg-config
-------------------------------------------------------------------------------

-- | @pkgconfig-depends@: a name as @pkg-config@ has it and a version
-- range or none. From @cabal-version: 3.0@ a version is any run of
-- letters, digits, dots and dashes; before it cabal reads the range as
-- one of its own, of numbers and dots, and so does this.
pkgconfigDependencies :: Bool -> B.ByteString -> Maybe [PkgconfigDependency]
pkgconfigDependencies modern = commaList $ \s i -> case pcName s i of
  No -> No
  Yes j pc ->
    let m = spaces s j
        c = at s m
     in if c == 40 || isOperator8 c || c == 45
          then case (if modern then pcRange s m else legacyRange s m) of
            Yes e range -> Yes e (PkgconfigDependency pc range)
            No -> No
          else Yes m (PkgconfigDependency pc PcAnyVersion)
  where
    pcName s i0 = go i0
      where
        go !i
          | alphaNum s i || c == 45 || c == 95 || c == 46 || c == 43 = go (i + 1)
          | i == i0 = No
          | otherwise = Yes i (short s i0 i)
          where
            c = at s i

    legacyRange s m = case versionRange s m of
      Yes e range -> Yes e (fromVersionRange range)
      No -> No

-- | A range of cabal's own as a @pkg-config@ one, operator by operator.
fromVersionRange :: VersionRange -> PkgconfigVersionRange
fromVersionRange range = case range of
  AnyVersion -> PcAnyVersion
  NoVersion -> PcEarlierVersion "0"
  ThisVersion v -> PcThisVersion (spell v)
  LaterVersion v -> PcLaterVersion (spell v)
  OrLaterVersion v -> PcOrLaterVersion (spell v)
  EarlierVersion v -> PcEarlierVersion (spell v)
  OrEarlierVersion v -> PcOrEarlierVersion (spell v)
  MajorBoundVersion v@(Version ds) -> PcIntersectVersionRanges (PcOrLaterVersion (spell v)) (PcEarlierVersion (spell (Version (majorUpper ds))))
  WithinVersion v@(Version ds) -> PcIntersectVersionRanges (PcOrLaterVersion (spell v)) (PcEarlierVersion (spell (Version (init ds ++ [last ds + 1]))))
  UnionVersionRanges a b -> PcUnionVersionRanges (fromVersionRange a) (fromVersionRange b)
  IntersectVersionRanges a b -> PcIntersectVersionRanges (fromVersionRange a) (fromVersionRange b)
  where
    spell (Version ds) = SBS.toShort (B8.intercalate "." (map (B8.pack . show) ds))
    majorUpper ds = case ds of
      [] -> [0, 1]
      [m1] -> [m1, 1]
      m1 : m2 : _ -> [m1, m2 + 1]

-- | A @pkg-config@ version range: @||@ over @&&@ over comparisons and
-- parentheses, both associating to the right.
pcRange :: B.ByteString -> Int -> R PkgconfigVersionRange
pcRange s = expr
  where
    expr i = case term (spaces s i) of
      No -> No
      Yes j t
        | at s j == 124 && at s (j + 1) == 124 -> case expr (j + 2) of
            No -> No
            Yes m e -> Yes m (PcUnionVersionRanges t e)
        | otherwise -> Yes j t

    term i = case factor i of
      No -> No
      Yes j f
        | at s j == 38 && at s (j + 1) == 38 -> case term (spaces s (j + 2)) of
            No -> No
            Yes m t -> Yes m (PcIntersectVersionRanges f t)
        | otherwise -> Yes j f

    -- Each of these takes the white space after it.
    factor i
      | at s i == 40 = case expr (i + 1) of
          Yes j e | at s j == 41 -> Yes (spaces s (j + 1)) e
          _ -> No
      | "-any" `B.isPrefixOf` B.drop i s = Yes (spaces s (i + 4)) PcAnyVersion
      | otherwise =
          let j = operatorEnd i
           in case pcVersion (spaces s j) of
                Nothing -> No
                Just (k, v) -> case B8.unpack (slice s i j) of
                  "==" -> Yes (spaces s k) (PcThisVersion v)
                  ">" -> Yes (spaces s k) (PcLaterVersion v)
                  "<" -> Yes (spaces s k) (PcEarlierVersion v)
                  ">=" -> Yes (spaces s k) (PcOrLaterVersion v)
                  "<=" -> Yes (spaces s k) (PcOrEarlierVersion v)
                  _ -> No

    pcVersion i0 = go i0
      where
        go !i
          | isDigit8 c || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 46 || c == 45 = go (i + 1)
          | i == i0 = Nothing
          | otherwise = Just (i, short s i0 i)
          where
            c = at s i

    operatorEnd !i
      | isOperator8 (at s i) = operatorEnd (i + 1)
      | otherwise = i

-------------------------------------------------------------------------------
-- Mixins
-------------------------------------------------------------------------------

-- | @mixins@: a package, or @package:library@, with the modules it
-- provides and, after @requires@, those it requires, each renamed in
-- parentheses, hidden after @hiding@, or as they are. A sublibrary named
-- like the package is its main library.
mixinList :: B.ByteString -> Maybe [Mixin]
mixinList = commaList $ \s i -> case name s i of
  No -> No
  Yes j pkg ->
    let library k = case name s k of
          Yes m lib -> Just (m, if lib == pkg then MainLibrary else SubLibrary (ComponentName lib))
          No -> Nothing
        after = if at s j == 58 then library (j + 1) else Just (j, MainLibrary)
     in case after of
          Nothing -> No
          Just (k, lib) -> case renaming s (spaces s k) of
            No -> No
            Yes m provides ->
              let q = spaces s m
               in if "requires" `B.isPrefixOf` B.drop q s
                    then case renaming s (spaces s (q + 8)) of
                      Yes e requires -> Yes e (Mixin (PackageName pkg) lib provides requires)
                      No -> No
                    else Yes m (Mixin (PackageName pkg) lib provides DefaultRenaming)

renaming :: B.ByteString -> Int -> R ModuleRenaming
renaming s i
  | at s i == 40 = case entries (spaces s (i + 1)) [] of
      Just (j, es) -> Yes j (ModuleRenaming es)
      Nothing -> No
  | "hiding" `B.isPrefixOf` B.drop i s
  , let k = spaces s (i + 6)
  , at s k == 40 = case hidden (spaces s (k + 1)) [] of
      Just (j, ms) -> Yes j (HidingRenaming ms)
      Nothing -> No
  | otherwise = Yes i DefaultRenaming
  where
    -- @Module@ or @Module as Other@, comma-separated, to the closing
    -- parenthesis.
    entries j acc
      | at s j == 41 = Just (j + 1, reverse acc)
      | otherwise = case moduleAt j of
          Nothing -> Nothing
          Just (k, orig) ->
            let q = spaces s k
             in if "as" `B.isPrefixOf` B.drop q s && (isSpace8 (at s (q + 2)) || nbsp s (q + 2))
                  then case moduleAt (spaces s (q + 2)) of
                    Just (e, new) -> next entries (spaces s e) ((orig, new) : acc)
                    Nothing -> Nothing
                  else next entries q ((orig, orig) : acc)
    hidden j acc
      | at s j == 41 = Just (j + 1, reverse acc)
      | otherwise = case moduleAt j of
          Nothing -> Nothing
          Just (k, m) -> next hidden (spaces s k) (m : acc)
    next more j acc
      | at s j == 44 = more (spaces s (j + 1)) acc
      | at s j == 41 = Just (j + 1, reverse acc)
      | otherwise = Nothing

    moduleAt j = case moduleName s j of
      Yes k m -> Just (k, m)
      No -> Nothing

-- | A module name, dotted: letters, digits, underscores and quotes.
moduleName :: B.ByteString -> Int -> R ModuleName
moduleName s i0 = go i0
  where
    go !j
      | alphaNum s j || c == 95 || c == 39 || c == 46 = go (j + 1)
      | j == i0 = No
      | otherwise = Yes j (ModuleName (short s i0 j))
      where
        c = at s j

-- | @reexported-modules@: a comma-separated list of modules, each
-- @Module@ or @package:Module@, and either followed by @as Other@.
moduleReexports :: B.ByteString -> Maybe [ModuleReexport]
moduleReexports = commaList $ \s i ->
  let (package, k) = case name s i of
        Yes j p | at s j == 58 -> (Just (PackageName p), j + 1)
        _ -> (Nothing, i)
   in case moduleName s k of
        No -> No
        Yes j original ->
          let q = spaces s j
           in case moduleName s (spaces s (q + 2)) of
                Yes e new | "as" `B.isPrefixOf` B.drop q s -> Yes e (ModuleReexport package original new)
                _ -> Yes j (ModuleReexport package original original)

-------------------------------------------------------------------------------
-- Components
-------------------------------------------------------------------------------

-- | A test suite's or a benchmark's @type@: words of letters and digits,
-- each with a letter, joined by dashes, and a dash and a version after
-- them. The name comes in lower case.
interfaceValue :: B.ByteString -> Maybe (SBS.ShortByteString, Version)
interfaceValue = whole $ \s i0 ->
  let go i
        | j > i && at s j == 45 && not (B.all isDigit8 (slice s i j)) = go (j + 1)
        | otherwise = i
        where
          j = word i
      word !i
        | alphaNum s i = word (i + 1)
        | otherwise = i
      k = go i0
   in if k == i0
        then No
        else case version s k of
          No -> No
          Yes e v -> Yes e (SBS.toShort (B8.map lower (slice s i0 (k - 1))), v)
  where
    lower c
      | c >= 'A' && c <= 'Z' = toEnum (fromEnum c + 32)
      | otherwise = c

-- | A sublibrary's @visibility@.
visibilityValue :: B.ByteString -> Maybe Visibility
visibilityValue s = case trimmed s of
  "public" -> Just Public
  "private" -> Just Private
  _ -> Nothing

-------------------------------------------------------------------------------
-- The build type
-------------------------------------------------------------------------------

-- | @build-type@. @Default@ is Custom, as cabal reads the old files that
-- say it.
buildTypeValue :: B.ByteString -> Maybe BuildType
buildTypeValue s = case trimmed s of
  "Simple" -> Just Simple
  "Configure" -> Just Configure
  "Custom" -> Just Custom
  "Hooks" -> Just Hooks
  "Make" -> Just Make
  "Default" -> Just Custom
  _ -> Nothing
