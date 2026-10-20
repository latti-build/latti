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
-- a solve that finds nothing parses, as it did before the store existed.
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
import qualified Data.ByteString.Lazy as BL
import Data.IORef (atomicModifyIORef', modifyIORef', newIORef, readIORef)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import Data.Word (Word32)
import GHC.Clock (getMonotonicTime)
import GHC.Conc (getNumProcessors)
import System.IO (Handle, IOMode (ReadMode), withBinaryFile)
import Text.Printf (printf)

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Index as Tar
import Distribution.PackageDescription.Flat (parseGenericPackageDescriptionMaybe)
import Distribution.Types.PackageId (PackageIdentifier (..))

import Distribution.Client.IndexUtils (Cache (..), Index (..), IndexCacheEntry (..), indexFile, readIndexCache)
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.Repo (Repo (..), repoName)
import Distribution.Client.Types.SourcePackageDb (SourcePackageDb (..))
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))
import Latti.Hackage.Store (StoreReader (..), extendStore, openStore)
import Latti.Logger (Logger, logInfo, logWarn)
import PubGrub.Cabal.Flatten (StoredRelease, toStored)

-- | Extend the derived index beside a repository's index tarball with every
-- @.cabal@ revision the index cache lists, parsing on every processor.
--
-- The first extension parses the whole index; each later one parses only the
-- revisions added since.
extendDerivedIndex :: Logger -> Index -> IO ()
extendDerivedIndex logger index@(RepoIndex _ repo) = do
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
    case outcome of
        Right () -> pure ()
        Left e ->
            logWarn logger $
                "The derived index was not extended ("
                    ++ displayException e
                    ++ "); solving parses the .cabal files it lacks until the next latti update."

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
-- the bounds its author wrote. Those are never looked up. A project's own
-- packages are not in an index and are never looked up either.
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
