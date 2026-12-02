{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Values hash (DESIGN.md §11). A 'Digest' is the SHA-256 of a file's
-- bytes, a string, or a list of digests. The digests of files on disk go
-- through 'FileDigests', a cache in front of the hashing keyed by a file's
-- modification time and size, so that a build re-hashes a file only when it
-- looks changed. The cache is
-- part of the database the build keeps between runs ("Latti.Engine.Trace").
module Latti.Engine.Digest (
    -- * Digests
    Digest,
    digestHex,
    hashBytes,
    hashLazyBytes,
    hashString,
    hashDigests,
    hashFile,

    -- * Files on disk
    FileStamp (..),
    FileCache,
    FileDigests,
    newFileDigests,
    snapshotFileDigests,
    watchingFileDigests,
    fileDigest,
    fileDigestAfterWrite,
) where

import Codec.Serialise (Serialise)
import Control.Concurrent.STM
import Control.Exception (IOException, try)
import Data.Foldable (for_)
import qualified Crypto.Hash.SHA256 as SHA256
import Data.Bits (shiftR, (.&.))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as Builder
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.Short as SBS
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import GHC.Generics (Generic)
import System.Directory.Internal (fileSizeFromMetadata, getFileMetadata, modificationTimeFromMetadata)
import System.File.OsPath (withBinaryFile)
import System.IO (IOMode (..))
import System.OsPath (OsPath)

import Latti.Engine.Path (Path, toOsPath)

-- | A SHA-256, 32 bytes.
newtype Digest = Digest SBS.ShortByteString
    deriving stock (Eq, Ord)
    deriving newtype (Serialise)

instance Show Digest where
    show = digestHex

digestHex :: Digest -> String
digestHex (Digest d) = concatMap hex (SBS.unpack d)
  where
    hex w = [digit (w `shiftR` 4), digit (w .&. 15)]
    digit n = "0123456789abcdef" !! fromIntegral n

hashBytes :: BS.ByteString -> Digest
hashBytes = Digest . SBS.toShort . SHA256.hash

hashLazyBytes :: LBS.ByteString -> Digest
hashLazyBytes = Digest . SBS.toShort . SHA256.hashlazy

-- | The digest of a string's UTF-8 encoding.
hashString :: String -> Digest
hashString = Digest . SBS.toShort . SHA256.hashlazy . Builder.toLazyByteString . Builder.stringUtf8

-- | One digest from many, in the order given.
hashDigests :: [Digest] -> Digest
hashDigests ds =
    Digest . SBS.toShort . SHA256.finalize $
        foldl' (\ctx (Digest d) -> SHA256.update ctx (SBS.fromShort d)) SHA256.init ds

-- | The digest of a file's bytes, read in chunks so that the whole file is
-- never in memory and the handle is closed when the function returns, which
-- Windows wants before the file can be replaced.
hashFile :: OsPath -> IO Digest
hashFile path = withBinaryFile path ReadMode $ \h -> go h SHA256.init
  where
    go h ctx = do
        chunk <- BS.hGetSome h 65536
        if BS.null chunk
            then return (Digest (SBS.toShort (SHA256.finalize ctx)))
            else go h (SHA256.update ctx chunk)

-------------------------------------------------------------------------------
-- Files on disk
-------------------------------------------------------------------------------

-- | What a file looked like when it was last hashed: modification time in
-- nanoseconds since the epoch, and size.
data FileStamp = FileStamp
    { stampModified :: Integer
    , stampSize :: Integer
    }
    deriving (Eq, Show, Generic, Serialise)

-- | The cache as a value, for the database.
type FileCache = Map Path (FileStamp, Digest)

-- | The cache in use by a run: the digests, the stamp of each file as the
-- run first saw it, and, for a reader that is watched
-- ('watchingFileDigests'), the files it asked for.
--
-- A file is stamped once a run, however many of the run's actions read
-- it: the run sees each file as it was when it first looked, or as an
-- action of the run left it ('fileDigestAfterWrite'). A file that
-- something else changes while the run goes on is seen by the next run,
-- whose stamp differs from the one this run kept its digest under.
data FileDigests = FileDigests (TVar FileCache) (TVar (Map Path (Maybe FileStamp))) (Maybe (TVar (Set Path)))

newFileDigests :: FileCache -> IO FileDigests
newFileDigests cache = (\digests stamps -> FileDigests digests stamps Nothing) <$> newTVarIO cache <*> newTVarIO Map.empty

snapshotFileDigests :: FileDigests -> IO FileCache
snapshotFileDigests (FileDigests var _ _) = readTVarIO var

-- | The same cache for one reader, and the files that reader has asked
-- the digest of so far, there or not: what says whose a cached digest
-- is, for whoever decides which to keep.
watchingFileDigests :: FileDigests -> IO (FileDigests, IO (Set Path))
watchingFileDigests (FileDigests var stamps _) = do
    asked <- newTVarIO Set.empty
    return (FileDigests var stamps (Just asked), readTVarIO asked)

-- | Note that a watched reader asked for a file.
asking :: FileDigests -> Path -> IO ()
asking (FileDigests _ _ watch) p = for_ watch $ \asked -> atomically (modifyTVar' asked (Set.insert p))

-- | A file's stamp, or 'Nothing' when there is no such file: its
-- modification time and its size, from one reading of its metadata.
-- @directory@ has no function for both in its stable modules, where each
-- is a call of its own.
stamp :: OsPath -> IO (Maybe FileStamp)
stamp path = do
    r <- try $ do
        metadata <- getFileMetadata path
        return
            ( FileStamp
                (floor (utcTimeToPOSIXSeconds (modificationTimeFromMetadata metadata) * 1000000000))
                (fileSizeFromMetadata metadata)
            )
    return (either (\(_ :: IOException) -> Nothing) Just r)

-- | A file's stamp as the run has it: taken the first time the run asks.
stampOnce :: FileDigests -> Path -> IO (Maybe FileStamp)
stampOnce (FileDigests _ stamps _) p = do
    seen <- Map.lookup p <$> readTVarIO stamps
    case seen of
        Just st -> return st
        Nothing -> do
            st <- stamp (toOsPath p)
            atomically (modifyTVar' stamps (Map.insert p st))
            return st

-- | The digest of a file, from the cache when its stamp has not changed,
-- or 'Nothing' when there is no such file.
fileDigest :: FileDigests -> Path -> IO (Maybe Digest)
fileDigest files@(FileDigests var _ _) p = do
    asking files p
    mstamp <- stampOnce files p
    case mstamp of
        Nothing -> return Nothing
        Just st -> do
            cache <- readTVarIO var
            case Map.lookup p cache of
                Just (st', d) | st' == st -> return (Just d)
                _ -> hashAndRecord files p st

-- | The digest of a file an action has just written: stamped again, and
-- hashed afresh, since the stamp alone cannot tell a write within the
-- clock's resolution. The run has the file as the action left it from
-- here on.
fileDigestAfterWrite :: FileDigests -> Path -> IO (Maybe Digest)
fileDigestAfterWrite files@(FileDigests _ stamps _) p = do
    asking files p
    mstamp <- stamp (toOsPath p)
    atomically (modifyTVar' stamps (Map.insert p mstamp))
    case mstamp of
        Nothing -> return Nothing
        Just st -> hashAndRecord files p st

-- | Hash a file and cache the digest under a stamp taken before the hash.
-- A file that changes after the stamp then has a newer stamp than the
-- cached one, and the next lookup hashes it again; a stamp taken after the
-- hash would pair the new stamp with the old bytes' digest.
hashAndRecord :: FileDigests -> Path -> FileStamp -> IO (Maybe Digest)
hashAndRecord (FileDigests var _ _) p st = do
    r <- try (hashFile (toOsPath p))
    case r of
        Left (_ :: IOException) -> return Nothing
        Right d -> do
            atomically (modifyTVar' var (Map.insert p (st, d)))
            return (Just d)
