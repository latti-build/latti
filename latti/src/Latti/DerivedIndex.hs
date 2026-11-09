{-# LANGUAGE NamedFieldPuns #-}

-- | The derived index ("Latti.Hackage.Store") as latti uses it.
--
-- @latti update@ extends a repository's store with every @.cabal@ revision
-- its index cache lists, so the store holds each revision for good and any
-- index state a lock pins finds its releases there. A solve then reads a
-- release's stored form instead of parsing its @.cabal@, where the store has
-- it and the description the solver would otherwise read is the index's own.
--
-- The store is a cache: an update that cannot extend it warns and goes on, and
-- a solve that finds nothing there parses the @.cabal@ file.
module Latti.DerivedIndex (
    extendDerivedIndex,
    StoredLookup (..),
    storedLookup,
) where

import Control.Concurrent (getNumCapabilities, setNumCapabilities)
import Control.Exception (bracket, displayException)
import Control.Exception.Safe (tryAny)
import Control.Monad (when)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import Data.IORef (atomicModifyIORef', modifyIORef', newIORef, readIORef)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust, isNothing)
import Data.Word (Word32)
import GHC.Clock (getMonotonicTime)
import GHC.Conc (getNumProcessors)
import System.Directory (getFileSize)
import System.FilePath ((<.>), (</>))
import System.IO (Handle, IOMode (ReadMode), withBinaryFile)
import Text.Printf (printf)

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Index as Tar
import Distribution.PackageDescription.Flat (parseGenericPackageDescriptionMaybe)
import Distribution.Types.PackageId (PackageIdentifier (..))

import Distribution.Client.IndexUtils (Cache (..), Index (..), IndexCacheEntry (..), cacheFile, indexFile, readIndexCache)
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.Repo (Repo (..), repoName)
import Distribution.Client.Types.SourcePackageDb (SourcePackageDb (..))
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))
import Latti.Hackage.Store (StorePaths (..), StoreReader (..), extendStore, openStore, storeFormatVersion, storePaths)
import Latti.Logger (Logger, logInfo, logWarn)
import PubGrub.Cabal.Flatten (StoredRelease, toStored)

-- | Extend the derived index beside a repository's index tarball with every
-- @.cabal@ revision the index cache lists, parsing on every processor.
--
-- The first extension parses the whole index; each later one parses only the
-- revisions added since. When the store is already current ('sourceStamp')
-- nothing is read at all: finding out from the index cache what the store
-- lacks costs ~0.7 s and ~190 MB of peak memory, on an update that otherwise
-- takes ~0.7 s.
extendDerivedIndex :: Logger -> Index -> IO ()
extendDerivedIndex logger index@(RepoIndex _ repo) = do
    let stampFile = repoLocalDir repo </> "derived-index" <.> "source"
    before <- sourceStamp index
    recorded <- either (const Nothing) (Just . B8.unpack) <$> tryAny (BS.readFile stampFile)
    when (isNothing before || before /= recorded) $ extend stampFile
  where
    extend stampFile = do
        outcome <- tryAny $ do
            Cache{cacheEntries} <- readIndexCache logger index
            let wanted = [(blk, pkgName pid, pkgVersion pid) | CachePackageId pid blk _ <- cacheEntries]
            announced <- newIORef False
            let progress _ total = do
                    first <- atomicModifyIORef' announced (\seen -> (True, not seen))
                    when first $
                        logInfo logger $
                            "Parsing " ++ show total ++ " new .cabal revisions into the derived index..."
            start <- getMonotonicTime
            added <-
                withBinaryFile (indexFile index) ReadMode $ \h ->
                    onEveryProcessor $
                        extendStore (repoLocalDir repo) wanted (entryBytes h) reduce progress
            end <- getMonotonicTime
            when (added > 0) $
                logInfo logger (printf "Added %d revisions to the derived index in %.0f s." added (end - start))
            -- Taken after the extension, which rewrote the store's index.
            after <- sourceStamp index
            mapM_ (writeFile stampFile) after
        case outcome of
            Right () -> pure ()
            Left e ->
                logWarn logger $
                    "The derived index was not extended ("
                        ++ displayException e
                        ++ "); solving parses the .cabal files it lacks until the next latti update."

-- | What the store was last extended from, as it is recorded beside it: the
-- store's format version, and the sizes of the index tarball, of its cache
-- and of the store's own index. 'Nothing' when one of them is missing.
--
-- The version, because a store of another format is ignored by every lookup
-- and rebuilt only by an extension: with sizes alone, a latti that bumped the
-- format would find the stamp current and never rebuild it.
--
-- The tarball is append-only, so it grows whenever it gains an entry; the
-- cache is rewritten from it, so a cache regenerated after an interrupted
-- update is a different size; and the store's index changes size with every
-- entry added, so a store deleted or rebuilt by hand never matches a stamp
-- written before. Equal sizes therefore mean the store holds every revision it
-- held when they were last recorded. The stamp can only make a store look
-- behind, which costs one reading of the cache, and never current when it is
-- not, short of a tarball replaced by another of the same size.
sourceStamp :: Index -> IO (Maybe String)
sourceStamp index@(RepoIndex _ repo) = do
    sizes <-
        tryAny $
            mapM getFileSize [indexFile index, cacheFile index, spIndex (storePaths (repoLocalDir repo))]
    pure (either (const Nothing) (Just . unwords . (show storeFormatVersion :) . map show) sizes)

-- | One revision's @.cabal@, at its block in the index tarball. Anything but a
-- file is no bytes, which no reduction accepts.
entryBytes :: Handle -> Word32 -> IO BS.ByteString
entryBytes h blk = do
    entry <- Tar.hReadEntry h blk
    pure $ case Tar.entryContent entry of
        Tar.NormalFile content _ -> BL.toStrict content
        _ -> BS.empty

-- | Parsed as the index reader parses it ("Distribution.Client.IndexUtils"),
-- and reduced. A file that does not parse is left out of the store, and the
-- solve that needs it gets what the index reader makes of it.
reduce :: BS.ByteString -> Maybe StoredRelease
reduce = fmap toStored . parseGenericPackageDescriptionMaybe

-- | Run with a capability per processor, as the extension parses in parallel,
-- and put the count back afterwards.
onEveryProcessor :: IO a -> IO a
onEveryProcessor act = do
    processors <- getNumProcessors
    bracket getNumCapabilities setNumCapabilities $ \_ -> do
        setNumCapabilities processors
        act

-- | A release's stored form, when the derived index has it; and how many
-- releases it has answered for.
data StoredLookup = StoredLookup
    { lookupStored :: SourcePackage PackageLocation -> IO (Maybe StoredRelease)
    , storedServed :: IO Int
    }

-- | Look releases up in each repository's derived index, by the block of the
-- revision the source package database holds.
--
-- The predicate says which releases may have had their descriptions rewritten
-- after the index was read: @allow-newer@ and @allow-older@ relax bounds
-- (@Distribution.Client.Dependency.relaxesPackage@), and a stored release has
-- the bounds its author wrote. Those are never looked up. A package given
-- by path in @packages:@ is not in an index and is never looked up either.
storedLookup :: (PackageIdentifier -> Bool) -> SourcePackageDb -> IO StoredLookup
storedLookup rewritten db = do
    opened <- newIORef Map.empty
    served <- newIORef (0 :: Int)
    let storeAt dir = do
            known <- readIORef opened
            case Map.lookup dir known of
                Just store -> pure store
                Nothing -> do
                    store <- openStore dir
                    modifyIORef' opened (Map.insert dir store)
                    pure store
        lookupOne srcpkg = case srcpkgSource srcpkg of
            RepoTarballPackage repo pid
                | not (rewritten pid)
                , Just blk <- Map.lookup pid =<< Map.lookup (repoName repo) (packageBlocks db) -> do
                    found <- maybe (pure Nothing) (\s -> srLookup s (pkgName pid) (pkgVersion pid) blk) =<< storeAt (repoLocalDir repo)
                    when (isJust found) (modifyIORef' served (+ 1))
                    pure found
            _ -> pure Nothing
    pure StoredLookup{lookupStored = lookupOne, storedServed = readIORef served}
