-- | The listings of the directories a component's sources are looked for
-- in, read once each (DESIGN.md §8: the listings of a unit's source
-- directories are what its analysis reads of the tree).
--
-- A module has a candidate file for every source directory and every
-- suffix a source may have, and nearly all of them are not there. Asking
-- the file system about each is a system call per candidate; a directory's
-- listing answers for all of them at once, and says as much of a file that
-- is missing as of one that is found. A listing is the planning input the
-- engine already has ('listDirectoryIfExists').
--
-- A file is there when its name is in the listing of its directory,
-- exactly: a listing compares names as they are, on every platform, so
-- what is found does not depend on whether the file system folds case
-- (DESIGN.md §14). A directory below the one a search starts from is
-- listed only when the listing above names it, so a tree is never walked:
-- only the directories a candidate lies in are read.
--
-- A listing has names and not kinds. A directory named like a candidate
-- is taken for the file, which a module's source never is in practice;
-- a file named like a directory on the way has no listing, and nothing
-- is found below it.
module Latti.Analysis.Listing (
    Listings,
    newListings,
    listed,
    caseVariants,
) where

import Data.Char (toLower)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Set (Set)
import qualified Data.Set as Set
import System.OsPath (OsPath, (</>))

import Latti.Engine.Task (listDirectoryIfExists)
import Latti.Path (pathText)

-- | The listings read so far, by directory. 'Nothing' is a directory that
-- is not there.
newtype Listings = Listings (IORef (Map OsPath (Maybe (Set OsPath))))

newListings :: IO Listings
newListings = Listings <$> newIORef Map.empty

-- | A directory's entries, read the first time they are asked for.
entries :: Listings -> OsPath -> IO (Maybe (Set OsPath))
entries (Listings ref) dir = do
    known <- Map.lookup dir <$> readIORef ref
    case known of
        Just listing -> return listing
        Nothing -> do
            listing <- fmap Set.fromList <$> listDirectoryIfExists dir
            atomicModifyIORef' ref (\m -> (Map.insert dir listing m, ()))
            return listing

-- | The entries of the directory a path's last segment is in: the
-- directory the search starts from is listed as it is, and each one below
-- it only when the listing above names it.
parentEntries :: Listings -> OsPath -> [OsPath] -> IO (Maybe (Set OsPath))
parentEntries listings = go
  where
    go dir segments = do
        here <- entries listings dir
        case (here, segments) of
            (Just names, segment : rest@(_ : _))
                | segment `Set.member` names -> go (dir </> segment) rest
                | otherwise -> return Nothing
            _ -> return here

-- | Whether the file at these segments below the directory is there. A
-- directory that does not exist has nothing in it.
listed :: Listings -> OsPath -> [OsPath] -> IO Bool
listed _ _ [] = return False
listed listings dir segments = maybe False (Set.member (last segments)) <$> parentEntries listings dir segments

-- | The entries beside where the file would be whose names differ from
-- its name only in case: what a person who misspelt a module's file is
-- looking for.
caseVariants :: Listings -> OsPath -> [OsPath] -> IO [OsPath]
caseVariants _ _ [] = return []
caseVariants listings dir segments = do
    names <- parentEntries listings dir segments
    let name = last segments
        folded = map toLower . pathText
    return [n | n <- maybe [] Set.toList names, n /= name, folded n == folded name]
