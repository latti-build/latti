{-# LANGUAGE NamedFieldPuns #-}

-- | The index by version: every package version in a repository's index,
-- with the entries of its revisions (each one's tar block and timestamp),
-- in a file beside the index cache that a lookup reads without decoding the
-- rest.
--
-- With a lock, planning needs the @.cabal@ files of the versions the lock
-- pins and nothing else of the index (@DESIGN.md@ §5). The index cache
-- lists every entry of the index in one list, which costs a third of a
-- no-op build to decode; this file is sorted by version, so a lookup is a
-- binary search, and planning from a lock reads the entries of the pinned
-- versions only ('openPinnedReader').
--
-- It is derived from the index cache and written beside it, by @latti
-- update@ and by the first planning that finds it missing or behind the
-- cache. Like the derived index ("Latti.DerivedIndex"), it records what it
-- was made from, the sizes of the index tarball and of its cache, and is
-- made again when they change.
--
-- The file, all integers big-endian:
--
-- * the magic bytes and the format version;
-- * the stamp of what it was made from, length-prefixed;
-- * the index's newest timestamp, as seconds since the epoch;
-- * the number of versions, then the offset of each one's record, in the
--   order of their keys;
-- * the records: the key, length-prefixed; the number of entries; each
--   entry's tar block and timestamp, oldest first.
--
-- A key is the package name in UTF-8, a zero byte and the version's
-- numbers, four bytes each (Cabal's parser reads at most nine digits per
-- number). Records are sorted by their keys' bytes, which is the order a
-- lookup compares them in.
module Latti.IndexByVersion (
    IndexByVersion,
    indexByVersionHead,
    versionEntries,
    readIndexByVersion,
    updateIndexByVersion,
    openPinnedReader,
    indexFilesStamp,

    -- * The file
    encodeIndexByVersion,
    decodeIndexByVersion,
) where

import Control.Exception (evaluate)
import Control.Exception.Safe (tryAny)
import Control.Monad (unless)
import Data.Bits (shiftL, (.|.))
import qualified Data.ByteString as BS
import Data.ByteString.Builder (Builder, byteString, int64BE, toLazyByteString, word16BE, word32BE)
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import Data.Foldable (for_)
import Data.Int (Int64)
import qualified Data.Map.Strict as Map
import Data.Traversable (for)
import Data.Word (Word32)
import System.Directory (getFileSize, getModificationTime)
import System.FilePath ((<.>))
import System.IO (IOMode (ReadMode), withBinaryFile)

import Distribution.Client.GlobalFlags (RepoContext (..))
import Distribution.Client.IndexUtils (
    Cache (..),
    Index (..),
    IndexCacheEntry (..),
    cacheFile,
    checkRepoIndexState,
    indexBaseName,
    indexFile,
    readIndexCache,
    readIndexEntry,
 )
import Distribution.Client.IndexUtils.IndexState (RepoIndexState (..), TotalIndexState, lookupIndexState)
import Distribution.Client.IndexUtils.Timestamp (Timestamp (NoTimestamp), epochTimeToTimestamp, timestampToEpochTime)
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.Repo (Repo (..), repoName)
import Distribution.Client.Types.SourcePackageDb (SourcePackageDb (..))
import Distribution.Simple.Utils (writeFileAtomic)
import qualified Distribution.Solver.Types.PackageIndex as PackageIndex
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))
import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Types.PackageName (unPackageName)
import Distribution.Types.Version (versionNumbers)
import Distribution.Utils.Generic (toUTF8BS)
import Latti.Logger (Logger, logDebug)
import Latti.Package.Read (indexPackage)

-- | A decoded file. The records stay bytes; a lookup reads the ones its
-- binary search visits.
data IndexByVersion = IndexByVersion
    { ibvStamp :: BS.ByteString
    , ibvHead :: Timestamp
    , ibvCount :: Int
    , ibvOffsets :: Int
    -- ^ Where the table of offsets starts.
    , ibvBytes :: BS.ByteString
    }

-- | The newest timestamp of the index it was made from.
indexByVersionHead :: IndexByVersion -> Timestamp
indexByVersionHead = ibvHead

magic :: BS.ByteString
magic = B8.pack "latti-index-by-version\n"

formatVersion :: Word32
formatVersion = 1

-- | The file, for an index cache, with the stamp of what it is made from.
encodeIndexByVersion :: BS.ByteString -> Cache -> BL.ByteString
encodeIndexByVersion stamp Cache{cacheHeadTs, cacheEntries} =
    toLazyByteString $
        header
            <> foldMap (word32BE . fromIntegral) offsets
            <> foldMap fst records
  where
    -- Each version's entries, oldest first, as the cache lists them.
    versions :: Map.Map BS.ByteString [(Word32, Timestamp)]
    versions =
        Map.fromListWith
            (flip (++))
            [(versionKey pid, [(blk, ts)]) | CachePackageId pid blk ts <- cacheEntries]
    records :: [(Builder, Int)]
    records = map record (Map.toList versions)
    record (key, entries) =
        ( word16BE (fromIntegral (BS.length key))
            <> byteString key
            <> word32BE (fromIntegral (length entries))
            <> foldMap (\(blk, ts) -> word32BE blk <> int64BE (epoch ts)) entries
        , 2 + BS.length key + 4 + 12 * length entries
        )
    header =
        byteString magic
            <> word32BE formatVersion
            <> word32BE (fromIntegral (BS.length stamp))
            <> byteString stamp
            <> int64BE (epoch cacheHeadTs)
            <> word32BE (fromIntegral (length records))
    headerSize = BS.length magic + 4 + 4 + BS.length stamp + 8 + 4
    offsets = init (scanl (+) (headerSize + 4 * length records) (map snd records))

-- | Read a file back. Every offset is checked to lie in the file, and
-- a lookup checks the record it reads.
decodeIndexByVersion :: BS.ByteString -> Either String IndexByVersion
decodeIndexByVersion bytes = do
    unless (magic `BS.isPrefixOf` bytes) (Left "not an index by version")
    let afterMagic = BS.length magic
    version <- word32At bytes afterMagic
    unless (version == formatVersion) (Left ("format version " ++ show version))
    stampLength <- fromIntegral <$> word32At bytes (afterMagic + 4)
    let afterStamp = afterMagic + 8 + stampLength
    unless (afterStamp + 12 <= BS.length bytes) (Left "truncated header")
    headTs <- int64At bytes afterStamp
    count <- fromIntegral <$> word32At bytes (afterStamp + 8)
    let table = afterStamp + 12
    unless (table + 4 * count <= BS.length bytes) (Left "truncated offsets")
    for_ [0 .. count - 1] $ \i -> do
        off <- word32At bytes (table + 4 * i)
        unless (fromIntegral off < BS.length bytes) (Left "an offset past the end")
    pure
        IndexByVersion
            { ibvStamp = BS.take stampLength (BS.drop (afterMagic + 8) bytes)
            , ibvHead = fromEpoch headTs
            , ibvCount = count
            , ibvOffsets = table
            , ibvBytes = bytes
            }

-- | The entries of a version, oldest first: each one's tar block and
-- timestamp. None for a version the index does not have.
versionEntries :: IndexByVersion -> PackageIdentifier -> [(Word32, Timestamp)]
versionEntries IndexByVersion{ibvCount, ibvOffsets, ibvBytes} pid = search 0 (ibvCount - 1)
  where
    key = versionKey pid
    search lo hi
        | lo > hi = []
        | otherwise =
            let mid = (lo + hi) `div` 2
             in case recordAt mid of
                    Nothing -> []
                    Just (k, entriesAt) -> case compare key k of
                        EQ -> either (const []) id (entriesAt ())
                        LT -> search lo (mid - 1)
                        GT -> search (mid + 1) hi
    recordAt i = either (const Nothing) Just $ do
        off <- fromIntegral <$> word32At ibvBytes (ibvOffsets + 4 * i)
        keyLength <- word16At ibvBytes off
        let afterKey = off + 2 + keyLength
        unless (afterKey + 4 <= BS.length ibvBytes) (Left "truncated record")
        pure
            ( BS.take keyLength (BS.drop (off + 2) ibvBytes)
            , \() -> do
                n <- fromIntegral <$> word32At ibvBytes afterKey
                for [0 .. n - 1] $ \j -> do
                    let at = afterKey + 4 + 12 * j
                    blk <- word32At ibvBytes at
                    ts <- int64At ibvBytes (at + 4)
                    pure (blk, fromEpoch ts)
            )

-- | A version's key: its name in UTF-8, a zero byte, and its numbers.
versionKey :: PackageIdentifier -> BS.ByteString
versionKey (PackageIdentifier name version) =
    BL.toStrict . toLazyByteString $
        byteString (toUTF8BS (unPackageName name))
            <> byteString (BS.singleton 0)
            <> foldMap (word32BE . fromIntegral) (versionNumbers version)

-- | 'NoTimestamp', an index with no entries, is the smallest number.
epoch :: Timestamp -> Int64
epoch = maybe minBound id . timestampToEpochTime

fromEpoch :: Int64 -> Timestamp
fromEpoch t
    | t == minBound = NoTimestamp
    | otherwise = epochTimeToTimestamp t

word16At :: BS.ByteString -> Int -> Either String Int
word16At bytes at = bigEndian bytes at 2

word32At :: BS.ByteString -> Int -> Either String Word32
word32At bytes at = fromIntegral <$> bigEndian bytes at 4

int64At :: BS.ByteString -> Int -> Either String Int64
int64At bytes at = fromIntegral <$> bigEndian bytes at 8

bigEndian :: BS.ByteString -> Int -> Int -> Either String Int
bigEndian bytes at width
    | at < 0 || at + width > BS.length bytes = Left "read past the end"
    | otherwise =
        Right (foldl' (\acc i -> acc `shiftL` 8 .|. fromIntegral (BS.index bytes (at + i))) 0 [0 .. width - 1])

-- | The index by version of a repository's index, made from the index cache
-- first when it is missing or was made from another one. 'Nothing' when it
-- cannot be read or made, which the caller answers by reading the whole
-- index.
readIndexByVersion :: Logger -> Index -> IO (Maybe IndexByVersion)
readIndexByVersion logger index = do
    outcome <- tryAny $ do
        stamp <- sourceStamp index
        existing <- tryAny (BS.readFile file)
        case decodeIndexByVersion =<< either (Left . show) Right existing of
            Right ibv | ibvStamp ibv == stamp -> pure ibv
            _ -> do
                logDebug logger ("Writing the index by version " ++ file ++ " ...")
                cache <- readIndexCache logger index
                let bytes = encodeIndexByVersion stamp cache
                writeFileAtomic file bytes
                either fail pure (decodeIndexByVersion (BL.toStrict bytes))
    case outcome of
        Right ibv -> pure (Just ibv)
        Left e -> do
            logDebug logger ("No index by version (" ++ show e ++ "); reading the whole index.")
            pure Nothing
  where
    RepoIndex _ repo = index
    file = indexBaseName repo <.> "by-version"

-- | Make the index by version of a repository's index current, as @latti
-- update@ does after the index changed, so that planning finds it so.
updateIndexByVersion :: Logger -> Index -> IO ()
updateIndexByVersion logger index = () <$ readIndexByVersion logger index

-- | What the file is made from: its format version, and the sizes of the
-- index tarball and of its cache, which an update changes.
sourceStamp :: Index -> IO BS.ByteString
sourceStamp index = do
    sizes <- mapM getFileSize [indexFile index, cacheFile index]
    pure (B8.pack (unwords (show formatVersion : map show sizes)))

-- | A reader of single versions at an index state, through each
-- repository's index by version: what
-- 'Distribution.Client.IndexUtils.getSourcePackagesAtIndexState' gives for
-- a version, reading only its entry. A version is taken at its newest
-- revision at the index state; a version the index does not have at the
-- state is 'Nothing'. Where two repositories have a version, the later
-- one's is taken, as merging their indexes does.
--
-- Opening it checks the index state as reading the whole index does, and
-- reads each repository's index by version. 'Nothing' when a repository
-- is not a secure remote one, or has no index by version; then the whole
-- index has to be read.
openPinnedReader :: Logger -> RepoContext -> TotalIndexState -> IO (Maybe (PackageIdentifier -> IO (Maybe (SourcePackage PackageLocation))))
openPinnedReader logger repoCtxt totalState = do
    found <- for (repoContextRepos repoCtxt) $ \repo -> case repo of
        RepoSecure{} -> do
            let index = RepoIndex repoCtxt repo
            fmap (\ibv -> (repo, index, ibv)) <$> readIndexByVersion logger index
        _ -> pure Nothing
    case sequence found of
        Nothing -> pure Nothing
        Just [] -> pure Nothing
        Just repos -> do
            for_ repos $ \(repo, _, ibv) ->
                checkRepoIndexState logger repo (lookupIndexState (repoName repo) totalState) (ibvHead ibv)
            pure (Just (readFrom (reverse repos)))
  where
    readFrom [] _ = pure Nothing
    readFrom ((repo, index, ibv) : rest) pid =
        let atState = case lookupIndexState (repoName repo) totalState of
                IndexStateHead -> const True
                IndexStateTime t -> (<= t)
         in case reverse (filter (atState . snd) (versionEntries ibv pid)) of
                [] -> readFrom rest pid
                (blk, _) : _ -> do
                    text <- withBinaryFile (indexFile index) ReadMode (\h -> readIndexEntry h blk)
                    -- The model of a pinned release is read now, as the
                    -- plan reads it.
                    model <- evaluate (indexPackage pid (BL.toStrict text))
                    pure . Just $
                        SourcePackage
                            { srcpkgPackageId = pid
                            , srcpkgModel = model
                            , srcpkgSource = RepoTarballPackage repo pid
                            , srcpkgDescrOverride = Just text
                            }

-- | What the index files of a repository context look like: the size
-- and modification time of each secure repository's index and of its
-- cache, which an update changes. A version read at an index state is
-- the same while the stamp is.
indexFilesStamp :: RepoContext -> IO String
indexFilesStamp repoCtxt =
    fmap (unwords . concat) . for (repoContextRepos repoCtxt) $ \repo -> case repo of
        RepoSecure{} -> do
            let index = RepoIndex repoCtxt repo
            for [indexFile index, cacheFile index] $ \file -> do
                stamp <- tryAny ((,) <$> getFileSize file <*> getModificationTime file)
                pure (either (const (file ++ " missing")) (\(size, time) -> file ++ " " ++ show size ++ " " ++ show time) stamp)
        _ -> pure []
