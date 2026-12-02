-- | Paths that remember where they are rooted (CLAUDE.md, "Conventions";
-- DESIGN.md §8). A 'Rooted' path is a root, a value naming a directory
-- whose place on disk is decided elsewhere (the project, a unit's
-- directory, the compiler's installation), and a 'RelPath' below it.
-- A 'RelPath' is never absolute and never climbs, so a rooted path stays
-- under its root by construction. A path becomes an 'OsPath' only when
-- it is resolved against a layout, which says where each root is: at
-- the boundary with the file system, a process, or a renderer.
--
-- A 'RelPath' is a list of segments, each an 'OsString', so it carries
-- no separator: it is rendered with the platform's (DESIGN.md §14). A
-- path is spelled as text, in a file or by code that holds 'FilePath's,
-- and its segments become 'OsString's in one place, where it is rooted
-- ('relPath'), by the text's own encoding ('textPath').
module Latti.Path (
    -- * Relative paths
    RelPath,
    PathError (..),
    relPath,
    isPlain,
    relPathUnder,
    segments,
    dropSegments,
    renderRelPath,

    -- * Rooted paths
    Rooted (..),
    (/>),
    resolve,

    -- * A path as text
    textPath,
    pathText,
    pathTextUtf8,

    -- * Where a path meets a @FilePath@
    fromFilePath,
    toFilePath,
) where

import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import Data.Binary (Binary (..))
import qualified Data.ByteString as B
import qualified Data.ByteString.Builder as BB
import qualified Data.ByteString.Char8 as BC
import qualified Data.ByteString.Short as SBS
import Data.Char (chr, isAscii, ord)
import Data.Coerce (coerce)
import Data.List (isPrefixOf)
import Data.Word (Word8)
import System.FilePath (hasDrive, isAbsolute, isPathSeparator, joinPath, normalise, pathSeparator, splitDirectories)
import System.OsPath (OsPath, OsString)
import qualified System.OsPath as OsPath

-- Every constructor between an 'OsPath' and its array, for 'coerce':
-- which of them there are depends on the platform.
import qualified System.OsString.Internal.Types as Representation

-- | A path below some directory: no segment is empty, @.@ or @..@.
newtype RelPath = RelPath [OsString]
    deriving (Eq, Ord, Show)

-- | Each part in the platform's representation of a name, which is what
-- it is here: a path kept on one machine is read on that machine.
instance Binary RelPath where
    put (RelPath parts) = put (coerce parts :: [SBS.ShortByteString])
    get = (\parts -> RelPath (coerce (parts :: [SBS.ShortByteString]))) <$> get

-- | Paths join: the second below the first.
instance Semigroup RelPath where
    RelPath a <> RelPath b = RelPath (a ++ b)

-- | The directory itself.
instance Monoid RelPath where
    mempty = RelPath []

data PathError
    = -- | The path is absolute, so it is rooted somewhere else.
      Absolute FilePath
    | -- | The path climbs out of its directory with @..@.
      Climbs FilePath
    deriving (Eq, Show)

-- | A relative path from its spelling, in either separator on Windows.
-- @.@ segments and trailing separators are dropped.
relPath :: FilePath -> Either PathError RelPath
relPath path
    -- Nearly every path is spelled as a relative path is rendered, and
    -- its segments are then read off in one pass.
    | Just plainParts <- plainSegments path = Right (RelPath (map textPath plainParts))
    -- On Windows a drive (@C:foo@) or a leading separator (@\\foo@) is
    -- rooted elsewhere too, though neither is absolute.
    | isAbsolute path || hasDrive path || any isPathSeparator (take 1 path) = Left (Absolute path)
    | ".." `elem` parts = Left (Climbs path)
    | otherwise = Right (RelPath (map textPath parts))
  where
    parts = filter (`notElem` ["", "."]) (splitDirectories path)

-- | Whether a relative path is spelled as 'renderRelPath' spells one:
-- its segments joined by the platform's separator, none of them empty,
-- @.@ or @..@, and no drive. Such a path is its own normal form.
isPlain :: FilePath -> Bool
isPlain = segment
  where
    -- At the start of a segment.
    segment s = case s of
        [] -> False
        '.' : rest -> case rest of
            [] -> False
            '.' : rest' -> case rest' of
                [] -> False
                c : _ | isPathSeparator c -> False
                _ -> within rest'
            c : _ | isPathSeparator c -> False
            _ -> within rest
        c : rest
            | isPathSeparator c || c == ':' -> False
            | otherwise -> within rest
    within s = case s of
        [] -> True
        c : rest
            | c == pathSeparator -> segment rest
            | isPathSeparator c || c == ':' -> False
            | otherwise -> within rest

-- | The segments of a path that 'isPlain', and nothing for any other.
plainSegments :: FilePath -> Maybe [String]
plainSegments path
    | isPlain path = Just (split path)
    | otherwise = Nothing
  where
    split s = case break (== pathSeparator) s of
        (seg, []) -> [seg]
        (seg, _ : rest) -> seg : split rest

-- | The path below the directory, when it is the directory or under it,
-- segment by segment as both are spelled: for a path that comes from
-- code that does not root its paths, at the boundary.
relPathUnder :: FilePath -> FilePath -> Maybe RelPath
relPathUnder dir path
    | dirParts `isPrefixOf` pathParts = either (const Nothing) Just (relPath (joinPath (drop (length dirParts) pathParts)))
    | otherwise = Nothing
  where
    dirParts = splitDirectories (normalise dir)
    pathParts = splitDirectories (normalise path)

segments :: RelPath -> [OsString]
segments (RelPath parts) = parts

-- | The path below its first @n@ segments.
dropSegments :: Int -> RelPath -> RelPath
dropSegments n (RelPath parts) = RelPath (drop n parts)

-- | The relative path with the platform's separator; @.@ for the
-- directory itself.
renderRelPath :: RelPath -> OsPath
renderRelPath (RelPath []) = OsPath.unsafeEncodeUtf "."
renderRelPath (RelPath parts) = OsPath.joinPath parts

-- | A path below a root.
data Rooted root = Rooted
    { rootedRoot :: root
    , rootedPath :: RelPath
    }
    deriving (Eq, Ord, Show)

instance Binary root => Binary (Rooted root) where
    put (Rooted root path) = put root >> put path
    get = Rooted <$> get <*> get

-- | A path further below.
(/>) :: Rooted root -> RelPath -> Rooted root
Rooted root p /> q = Rooted root (p <> q)

infixl 5 />

-- | Where the path is, given where each root is. A layout that gives each
-- root's directory normalised gives the path normalised: a 'RelPath''s
-- segments are, so nothing is normalised again.
resolve :: (root -> OsPath) -> Rooted root -> OsPath
resolve layout (Rooted root (RelPath parts)) = case parts of
    [] -> base
    first : rest
        | base == mempty -> mconcat (first : below rest)
        | OsPath.hasTrailingPathSeparator base -> mconcat (base : first : below rest)
        | otherwise -> mconcat (base : below parts)
  where
    -- What folding '</>' over the segments gives, without walking the
    -- path built so far once per segment: a segment is never absolute.
    base = layout root
    below = concatMap (\part -> [separator, part])

separator :: OsString
separator = OsPath.pack [OsPath.pathSeparator]

--------------------------------------------------------------------------------
-- A path as text

-- | The path a text spells: its UTF-8 on POSIX, a byte for an ASCII
-- character, and its UTF-16 on Windows. This is what a path written in a
-- file is (DESIGN.md §14), and what a path is made of where it is only
-- named, compared and rendered again. Every 'Char' has a spelling, a
-- surrogate too, so that 'pathText' gives back exactly the text that
-- went in: GHC decodes a file-name byte that is no character to a
-- surrogate, and the code that holds 'FilePath's hands those on.
--
-- It is not what the file system makes of a 'FilePath' under every
-- locale: a path that reaches the file system is made by 'fromFilePath'.
textPath :: String -> OsPath
textPath text
    | all isAscii text = asciiPath text
    | posix = coerce (SBS.toShort (B.pack (concatMap utf8 text)))
    | otherwise = OsPath.pack (map (OsPath.unsafeFromChar . chr) (concatMap utf16 text))

-- | The path of ASCII text, a code unit a character: the same in the
-- text's encoding and in every encoding a file system has.
asciiPath :: String -> OsPath
asciiPath text
    | posix = coerce (SBS.toShort (BC.pack text))
    | otherwise = OsPath.pack (map OsPath.unsafeFromChar text)

-- | The text of a path, the inverse of 'textPath': for a person, or for
-- a file that names paths. What is no character's spelling is U+FFFD.
pathText :: OsPath -> String
pathText path
    | posix = if B.all (< 0x80) bytes then BC.unpack bytes else fromUtf8 (B.unpack bytes)
    | otherwise = fromUtf16 (map (ord . OsPath.toChar) (OsPath.unpack path))
  where
    bytes = SBS.fromShort (coerce path)

-- | The text of a path as a digest or a file takes text: how many
-- characters it is, and their UTF-8. What 'pathText' gives, without
-- making the text of an ASCII path on POSIX, whose array is that UTF-8
-- already: a plan digests every path its commands name.
pathTextUtf8 :: OsPath -> (Int, BB.Builder)
pathTextUtf8 path
    | posix && SBS.all (< 0x80) bytes = (SBS.length bytes, BB.shortByteString bytes)
    | otherwise = (length text, BB.stringUtf8 text)
  where
    bytes = coerce path
    text = pathText path

-- | Whether a path's array is bytes, a byte an ASCII character: not on
-- Windows, where it is UTF-16 code units.
posix :: Bool
posix = OsPath.pathSeparator == OsPath.unsafeFromChar '/'

-- | UTF-8, without refusing the surrogates.
utf8 :: Char -> [Word8]
utf8 c
    | n < 0x80 = [byte n]
    | n < 0x800 = [0xC0 .|. byte (n `shiftR` 6), continuation n]
    | n < 0x10000 = [0xE0 .|. byte (n `shiftR` 12), continuation (n `shiftR` 6), continuation n]
    | otherwise = [0xF0 .|. byte (n `shiftR` 18), continuation (n `shiftR` 12), continuation (n `shiftR` 6), continuation n]
  where
    n = ord c
    byte = fromIntegral
    continuation m = 0x80 .|. byte (m .&. 0x3F)

-- | The inverse of 'utf8' on what it wrote; any other byte, and a
-- sequence that is not the shortest for its character, is U+FFFD.
fromUtf8 :: [Word8] -> String
fromUtf8 [] = []
fromUtf8 (b : bs)
    | b < 0x80 = chr (fromIntegral b) : fromUtf8 bs
    | b >= 0xC2 && b < 0xE0 = multi 1 0x80 (fromIntegral b .&. 0x1F)
    | b >= 0xE0 && b < 0xF0 = multi 2 0x800 (fromIntegral b .&. 0x0F)
    | b >= 0xF0 && b < 0xF5 = multi 3 0x10000 (fromIntegral b .&. 0x07)
    | otherwise = '\xFFFD' : fromUtf8 bs
  where
    multi :: Int -> Int -> Int -> String
    multi k least lead = case splitAt k bs of
        (cs, rest)
            | length cs == k
            , all (\w -> w .&. 0xC0 == 0x80) cs
            , let n = foldl (\acc w -> (acc `shiftL` 6) .|. (fromIntegral w .&. 0x3F)) lead cs
            , n >= least
            , n <= 0x10FFFF ->
                chr n : fromUtf8 rest
        _ -> '\xFFFD' : fromUtf8 bs

-- | UTF-16: a character beyond the first plane is two units, and a
-- surrogate is itself.
utf16 :: Char -> [Int]
utf16 c
    | n < 0x10000 = [n]
    | otherwise = [0xD800 + (m `shiftR` 10), 0xDC00 + (m .&. 0x3FF)]
  where
    n = ord c
    m = n - 0x10000

-- | The inverse of 'utf16': two units that are a pair are one character,
-- and any other unit is itself.
fromUtf16 :: [Int] -> String
fromUtf16 units = case units of
    hi : lo : rest
        | hi >= 0xD800 && hi < 0xDC00 && lo >= 0xDC00 && lo < 0xE000 ->
            chr (0x10000 + ((hi - 0xD800) `shiftL` 10) + (lo - 0xDC00)) : fromUtf16 rest
    u : rest -> chr u : fromUtf16 rest
    [] -> []

--------------------------------------------------------------------------------
-- Where a path meets a FilePath

-- | The path a 'FilePath' names, where code that holds 'FilePath's hands
-- one over: what the libraries that take a 'FilePath' make of it, its
-- encoding by the file system's encoding, which on POSIX is the locale's
-- (DESIGN.md §14). So a path names the file its 'FilePath' named. ASCII
-- is the same in every such encoding, and nearly every path is ASCII;
-- another path asks the process for the encoding, which is why this is
-- in 'IO'.
fromFilePath :: FilePath -> IO OsPath
fromFilePath path
    | all isAscii path = return (asciiPath path)
    | otherwise = OsPath.encodeFS path

-- | The inverse of 'fromFilePath': the 'FilePath' the libraries that give
-- one make of the path, for a library that takes one.
toFilePath :: OsPath -> IO FilePath
toFilePath path
    | all isAscii text = return text
    | otherwise = OsPath.decodeFS path
  where
    text = pathText path
