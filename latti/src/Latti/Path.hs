-- | Paths that remember where they are rooted (CLAUDE.md, "Conventions";
-- DESIGN.md §8). A 'Rooted' path is a root, a value naming a directory
-- whose place on disk is decided elsewhere (the project, a unit's
-- directory, the compiler's installation), and a 'RelPath' below it.
-- A 'RelPath' is never absolute and never climbs, so a rooted path stays
-- under its root by construction. A path becomes a 'FilePath' only when
-- it is resolved against a layout, which says where each root is: at
-- the boundary with the file system, a process, or a renderer.
--
-- A 'RelPath' is a list of segments, so it carries no separator: it is
-- rendered with the platform's (DESIGN.md §14).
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
) where

import Data.List (intercalate, isPrefixOf)
import System.FilePath (hasDrive, hasTrailingPathSeparator, isAbsolute, isPathSeparator, joinPath, normalise, pathSeparator, splitDirectories)

-- | A path below some directory: no segment is empty, @.@ or @..@.
newtype RelPath = RelPath [String]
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
    | Just plainParts <- plainSegments path = Right (RelPath plainParts)
    -- On Windows a drive (@C:foo@) or a leading separator (@\\foo@) is
    -- rooted elsewhere too, though neither is absolute.
    | isAbsolute path || hasDrive path || any isPathSeparator (take 1 path) = Left (Absolute path)
    | ".." `elem` parts = Left (Climbs path)
    | otherwise = Right (RelPath parts)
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

segments :: RelPath -> [String]
segments (RelPath parts) = parts

-- | The path below its first @n@ segments.
dropSegments :: Int -> RelPath -> RelPath
dropSegments n (RelPath parts) = RelPath (drop n parts)

-- | The relative path with the platform's separator; @.@ for the
-- directory itself.
renderRelPath :: RelPath -> FilePath
renderRelPath (RelPath []) = "."
renderRelPath (RelPath parts) = joinPath parts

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
resolve :: (root -> FilePath) -> Rooted root -> FilePath
resolve layout (Rooted root (RelPath parts)) = case parts of
    [] -> base
    _
        | null base -> joined
        | hasTrailingPathSeparator base -> base ++ joined
        | otherwise -> base ++ pathSeparator : joined
  where
    -- What folding '</>' over the segments gives, without walking the
    -- path built so far once per segment: a segment is never absolute.
    base = layout root
    joined = intercalate [pathSeparator] parts
