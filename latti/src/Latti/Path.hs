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
-- ('relPath').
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

    -- * Where a path meets a @FilePath@
    fromFilePath,
    toFilePath,
) where

import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.ByteString.Short as SBS
import Data.Char (isAscii)
import Data.Coerce (coerce)
import Data.List (isPrefixOf)
import System.FilePath (hasDrive, isAbsolute, isPathSeparator, joinPath, normalise, pathSeparator, splitDirectories)
import System.IO.Unsafe (unsafePerformIO)
import System.OsPath (OsPath, OsString)
import qualified System.OsPath as OsPath

-- Every constructor between an 'OsPath' and its array, for 'coerce':
-- which of them there are depends on the platform.
import qualified System.OsString.Internal.Types as Representation

-- | A path below some directory: no segment is empty, @.@ or @..@.
newtype RelPath = RelPath [OsString]
    deriving (Eq, Ord, Show)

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
    | Just plainParts <- plainSegments path = Right (RelPath (map fromFilePath plainParts))
    -- On Windows a drive (@C:foo@) or a leading separator (@\\foo@) is
    -- rooted elsewhere too, though neither is absolute.
    | isAbsolute path || hasDrive path || any isPathSeparator (take 1 path) = Left (Absolute path)
    | ".." `elem` parts = Left (Climbs path)
    | otherwise = Right (RelPath (map fromFilePath parts))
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
-- Where a path meets a FilePath

-- | The path a 'FilePath' names, for code that holds 'FilePath's and has
-- not been given paths yet: what the libraries that take a 'FilePath'
-- make of it, its encoding by the file system's encoding, which on POSIX
-- is the locale's (DESIGN.md §14). ASCII is the same in every such
-- encoding, and nearly every path is ASCII, so only another path asks
-- for the encoding, which is the process's and does not change under it.
--
-- On POSIX an ASCII path is written straight into the path's array, a
-- byte a character, without a list of code units between: a plan
-- converts every path it names, several times.
fromFilePath :: FilePath -> OsPath
fromFilePath path
    | not (all isAscii path) = unsafePerformIO (OsPath.encodeFS path)
    | posix = coerce (SBS.toShort (BC.pack path))
    | otherwise = OsPath.pack (map OsPath.unsafeFromChar path)

-- | The inverse of 'fromFilePath': the 'FilePath' the libraries that give
-- one make of the path, for code that takes a 'FilePath' or prints one.
toFilePath :: OsPath -> FilePath
toFilePath path
    | posix = if B.all (< 0x80) bytes then BC.unpack bytes else decoded
    | all isAscii units = units
    | otherwise = decoded
  where
    bytes = SBS.fromShort (coerce path)
    units = map OsPath.toChar (OsPath.unpack path)
    decoded = unsafePerformIO (OsPath.decodeFS path)

-- | Whether a path's array is bytes, a byte an ASCII character: not on
-- Windows, where it is UTF-16 code units.
posix :: Bool
posix = OsPath.pathSeparator == OsPath.unsafeFromChar '/'
