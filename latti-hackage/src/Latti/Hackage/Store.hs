{-# LANGUAGE BangPatterns        #-}
{-# LANGUAGE FlexibleInstances   #-}
{-# LANGUAGE NamedFieldPuns      #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# OPTIONS_GHC -Wno-orphans #-}

-- | A derived index: every @.cabal@ revision in a repository's index, parsed
-- once and kept in the __pre-environment__ form
-- ('PubGrub.Cabal.Flatten.StoredRelease').
--
-- A copy of @pubgrub-hs@'s @Bridge.Hackage.Store@ (storage format 11 there),
-- kept under the same names so that the two can be compared until latti is
-- published and @pubgrub-hs@ depends on this package instead. What differs is
-- said where it differs: the store is extended in place rather than rebuilt,
-- it keeps every revision rather than those in force at one index-state, a
-- lookup opens the data file rather than holding it open, and parsing is the
-- caller's.
--
-- == Why this exists
--
-- Reducing a release to what the solver reads starts with parsing its
-- @.cabal@, and that was measured at __2.0 ms__ per release in @pubgrub-hs@
-- against __0.073 ms__ to decode the stored form. A solve of
-- haskell-language-server reduces about 4,300 releases.
--
-- == Why the /pre-environment/ form
--
-- Flattening resolves @os@, @arch@ and @impl@ against one machine, and
-- buildability additionally resolves @pkgconfig-depends@ against its
-- @pkg-config@ db. A store of /flattened/ dependencies would be silently wrong
-- the day the compiler changed or a C library was installed. Only the parse is
-- cached, so one store serves every compiler and platform.
--
-- == Layout
--
-- Two files beside the index tarball, and the granularity is the
-- __revision__:
--
-- * @derived-index.cbor@ — one CBOR entry per revision, @(package, version,
--   'StoredRelease')@, one after another;
-- * @derived-index.idx@ — the format version, then one fixed-width record per
--   entry, @(block, offset, length)@, sorted by block. It is read whole when
--   the store is opened and searched as it lies, with nothing decoded.
--
-- The key is the tar block the entry was parsed from. The index tarball is
-- append-only and a revision is one more entry, so a block names one revision
-- of one @.cabal@ for as long as the tarball is the same file, and it is what
-- the index cache already records for each entry. Finding the block is the
-- whole validity check; the package and version stored in the entry are
-- compared only so that a store built against some other tarball is a miss and
-- not a wrong answer.
--
-- The store is a __cache, not a source of truth__: a lookup answers 'Nothing'
-- for anything it does not have, and the caller falls back to parsing. A
-- missing, truncated or stale-format store therefore costs speed and never
-- correctness.
module Latti.Hackage.Store
    ( StorePaths (..)
    , storePaths
    , StoreReader (..)
    , openStore
    , extendStore
    , storeFormatVersion
    , StoreCorrupt (..)
    ) where

import           Codec.Serialise                         (Serialise (..),
                                                          deserialiseOrFail,
                                                          serialise)
import           Codec.Serialise.Decoding                (decodeBytes,
                                                          decodeListLen)
import           Codec.Serialise.Encoding                (encodeBytes,
                                                          encodeListLen)
import           Control.Concurrent                      (forkIO,
                                                          getNumCapabilities)
import           Control.Concurrent.MVar                 (newEmptyMVar,
                                                          putMVar, takeMVar)
import           Control.Exception                       (Exception,
                                                          SomeException,
                                                          evaluate, throw,
                                                          throwIO, try)
import           Control.Monad                           (foldM, forM, when)
import           Data.Bits                               (shiftL, (.|.))
import qualified Data.ByteString                         as BS
import qualified Data.ByteString.Builder                 as BB
import qualified Data.ByteString.Lazy                    as BL
import           Data.Int                                (Int64)
import           Data.List                               (sortBy)
import           Data.List.NonEmpty                      (NonEmpty (..))
import           Data.Ord                                (comparing)
import qualified Data.Set                                as Set
import           Data.Word                               (Word32, Word64)
import qualified Distribution.Compat.NonEmptySet         as NES
import           Distribution.Compiler                   (CompilerFlavor)
import           Distribution.System                     (Arch, OS)
import           Distribution.Types.Condition            (Condition (..))
import           Distribution.Types.ConfVar              (ConfVar (..))
import           Distribution.Types.Dependency           (Dependency (..))
import           Distribution.Types.ExeDependency        (ExeDependency)
import           Distribution.Types.Flag                 (FlagName, mkFlagName,
                                                          unFlagName)
import           Distribution.Types.LibraryName          (LibraryName (..))
import           Distribution.Types.PackageName          (PackageName,
                                                          mkPackageName,
                                                          unPackageName)
import           Distribution.Types.PkgconfigDependency  (PkgconfigDependency (..))
import           Distribution.Types.PkgconfigName        (PkgconfigName,
                                                          mkPkgconfigName,
                                                          unPkgconfigName)
import           Distribution.Types.PkgconfigVersion     (PkgconfigVersion)
import           Distribution.Types.PkgconfigVersionRange (PkgconfigVersionRange)
import           Distribution.Types.UnqualComponentName  (UnqualComponentName,
                                                          mkUnqualComponentName,
                                                          unUnqualComponentName)
import           Distribution.Types.Version              (Version, mkVersion,
                                                          versionNumbers)
import           Distribution.Types.VersionRange         (VersionRange)
import           PubGrub.Cabal.Flatten                   (Branch (..),
                                                          LibNode (..),
                                                          Node (..),
                                                          StoredRelease (..),
                                                          Tree (..))
import           System.Directory                        (doesFileExist,
                                                          getFileSize,
                                                          removeFile,
                                                          renameFile)
import           System.FilePath                         ((<.>), (</>))
import           System.IO                               (IOMode (..),
                                                          SeekMode (..),
                                                          hSeek,
                                                          withBinaryFile)

-- --------------------------------------------------------------------------
-- Codec
-- --------------------------------------------------------------------------

-- | Bumped whenever the encoding or the stored shape changes. A store written by
-- a different version is ignored rather than misread: a generic CBOR encoding
-- is positional, so reordering a constructor silently changes meaning.
--
-- latti's own numbering, from 1. The encoding is @pubgrub-hs@'s format 11.
-- 2 since @pubgrub-cabal@ stopped translating @build-tools: greencard@.
storeFormatVersion :: Int
storeFormatVersion = 2

-- These are orphans. They belong here rather than in Cabal-syntax, and wrapping
-- every type in a newtype to avoid the orphan would cost more clarity than it
-- buys.
--
-- Most go through 'Generic'. The exceptions are the types whose representation is
-- abstract or lacks a 'Generic' instance, and each of those is encoded through the
-- constructor/destructor pair its own module exports.
instance Serialise PackageName where
    encode = encode . unPackageName
    decode = mkPackageName <$> decode

instance Serialise FlagName where
    encode = encode . unFlagName
    decode = mkFlagName <$> decode

instance Serialise UnqualComponentName where
    encode = encode . unUnqualComponentName
    decode = mkUnqualComponentName <$> decode

instance Serialise PkgconfigName where
    encode = encode . unPkgconfigName
    decode = mkPkgconfigName <$> decode

instance Serialise Version where
    encode = encode . versionNumbers
    decode = mkVersion <$> decode

-- | 'Dependency' is the reason a generic derivation cannot be used throughout:
-- it holds a @NonEmptySet LibraryName@, which has no 'Generic' instance.
instance Serialise Dependency where
    encode (Dependency pn vr libs) =
        encodeListLen 3 <> encode pn <> encode vr <> encode (NES.toList libs)
    decode = do
        _ <- decodeListLen
        pn <- decode
        vr <- decode
        libs <- decode
        case libs of
            []       -> fail "Dependency with no library names"
            (l : ls) -> pure (Dependency pn vr (NES.fromNonEmpty (l :| ls)))

instance Serialise LibraryName
instance Serialise VersionRange
instance Serialise PkgconfigVersion
instance Serialise PkgconfigVersionRange
instance Serialise PkgconfigDependency
instance Serialise OS
instance Serialise Arch
instance Serialise CompilerFlavor
instance Serialise ConfVar
instance Serialise a => Serialise (Condition a)
instance Serialise a => Serialise (Branch a)
instance Serialise a => Serialise (Tree a)
instance Serialise ExeDependency
instance Serialise LibNode
instance Serialise Node

-- | Hand-written, unlike its neighbours, so that the test suites and benchmarks
-- can be skipped. Each is a CBOR byte string holding its own CBOR encoding. The
-- byte string's header carries its length, so decoding the entry steps over it
-- without building it, and the field is a thunk that decodes the bytes when
-- forced. A solve reads them only for the project's own packages, and they are
-- 29% of the store's bytes.
--
-- The thunk cannot answer 'Nothing' the way a lookup does, because the lookup has
-- returned by the time it runs. Bytes that fail to decode there throw
-- 'StoreCorrupt', and only damage to the file can cause that: the entry around
-- them decoded, and was written by the same encoder.
instance Serialise StoredRelease where
    encode sr =
        encodeListLen 7
            <> encode (srFlags sr)
            <> encode (srManual sr)
            <> encode (srLibrary sr)
            <> encode (srOthers sr)
            <> deferred (srTests sr)
            <> deferred (srBenchmarks sr)
            <> encode (srSetup sr)
      where
        deferred x = encodeBytes (BL.toStrict (serialise x))
    decode = do
        n <- decodeListLen
        when (n /= 7) (fail "a stored release with the wrong number of fields")
        flags <- decode
        manual <- decode
        library <- decode
        others <- decode
        tests <- undefer <$> decodeBytes
        benchmarks <- undefer <$> decodeBytes
        setup <- decode
        pure
            StoredRelease
                { srFlags = flags
                , srManual = manual
                , srLibrary = library
                , srOthers = others
                , srTests = tests
                , srBenchmarks = benchmarks
                , srSetup = setup
                }
      where
        undefer bytes = case deserialiseOrFail (BL.fromStrict bytes) of
            Right x  -> x
            Left err -> throw (StoreCorrupt (show err))

-- | A deferred section of a stored release failed to decode when it was forced.
newtype StoreCorrupt = StoreCorrupt String

instance Show StoreCorrupt where
    show (StoreCorrupt err) =
        "the derived index is damaged (" <> err <> "); delete derived-index.* beside the index and run latti update"

instance Exception StoreCorrupt

-- --------------------------------------------------------------------------
-- On disk
-- --------------------------------------------------------------------------

data StorePaths = StorePaths
    { spBlob  :: FilePath
    , spIndex :: FilePath
    }

-- | The store's two files, in the directory that holds the index tarball.
storePaths :: FilePath -> StorePaths
storePaths dir =
    StorePaths
        { spBlob = dir </> "derived-index" <.> "cbor"
        , spIndex = dir </> "derived-index" <.> "idx"
        }

-- | What a solve reads the store through.
newtype StoreReader = StoreReader
    { srLookup :: PackageName -> Version -> Word32 -> IO (Maybe StoredRelease)
    -- ^ 'Nothing' when the store has no entry, which the caller answers by
    -- parsing. Each call reads and decodes one entry and keeps nothing.
    --
    -- The 'Word32' is the tar block of the revision the caller wants, and it
    -- is the key: an entry is served only if it was parsed from that block.
    }

-- | The index file opens with the format version in 8 bytes.
headerBytes :: Int
headerBytes = 8

-- | What one index record occupies: the block in 4 bytes, the entry's offset in
-- 8 and its length in 4, all big-endian. The reader finds a record by this
-- arithmetic, so a change to the layout must change both, and
-- 'storeFormatVersion' too.
recordBytes :: Int
recordBytes = 16

-- | Open the store in a directory, or answer 'Nothing' if there is none, it is
-- unreadable, or it was written by a different 'storeFormatVersion'.
--
-- The index is read whole here, and nothing is held open afterwards: each
-- lookup opens the data file, seeks and reads one entry. That costs ~19 KB of
-- handle buffers a lookup, measured in @pubgrub-hs@, whose driver therefore
-- holds the file open for a solve. Here it is ~80 MB against the ~23 GB a
-- haskell-language-server plan allocates, and in exchange a store has no open
-- handle to manage and @latti update@ can extend it while a plan is reading
-- it, which an open handle forbids on Windows.
openStore :: FilePath -> IO (Maybe StoreReader)
openStore dir = do
    let StorePaths{spBlob, spIndex} = storePaths dir
    haveBlob <- doesFileExist spBlob
    records <- if haveBlob then readIndex spIndex else pure Nothing
    pure (StoreReader . lookupIn spBlob <$> records)

lookupIn :: FilePath -> BS.ByteString -> PackageName -> Version -> Word32 -> IO (Maybe StoredRelease)
lookupIn blob records pn v blk = case findBlock records blk of
    Nothing -> pure Nothing
    Just (off, len) -> do
        -- A data file that went missing or short since the index was read is a
        -- miss like any other.
        raw <- try (readEntry blob off len) :: IO (Either SomeException BS.ByteString)
        pure $ case raw of
            Right bytes
                | Right (pn', v', sr :: StoredRelease) <- deserialiseOrFail (BL.fromStrict bytes)
                , pn' == pn && v' == v ->
                    Just sr
            _ -> Nothing

-- | The index's records, once the header and the length check out.
readIndex :: FilePath -> IO (Maybe BS.ByteString)
readIndex path = do
    raw <- try (BS.readFile path) :: IO (Either SomeException BS.ByteString)
    pure $ case raw of
        Right bytes
            | BS.length bytes >= headerBytes
            , wordAt 8 bytes 0 == fromIntegral storeFormatVersion
            , (BS.length bytes - headerBytes) `mod` recordBytes == 0 ->
                Just (BS.drop headerBytes bytes)
        _ -> Nothing

-- | Binary search for a block's record: the entry's offset and length.
findBlock :: BS.ByteString -> Word32 -> Maybe (Int64, Int)
findBlock records blk = go 0 (BS.length records `div` recordBytes)
  where
    go lo hi
        | lo >= hi = Nothing
        | otherwise =
            let mid = (lo + hi) `div` 2
                at = mid * recordBytes
             in case compare (fromIntegral (wordAt 4 records at)) blk of
                    LT -> go (mid + 1) hi
                    GT -> go lo mid
                    EQ -> Just (fromIntegral (wordAt 8 records (at + 4)), fromIntegral (wordAt 4 records (at + 12)))

-- | Every record in the index, in its order.
allRecords :: BS.ByteString -> [(Word32, Int64, Int64)]
allRecords records =
    [ (fromIntegral (wordAt 4 records at), fromIntegral (wordAt 8 records (at + 4)), fromIntegral (wordAt 4 records (at + 12)))
    | i <- [0 .. BS.length records `div` recordBytes - 1]
    , let at = i * recordBytes
    ]

-- | The big-endian word of @n@ bytes at @i@. Short at the end of the input
-- rather than partial, though 'readIndex' checks the length first.
wordAt :: Int -> BS.ByteString -> Int -> Word64
wordAt n bytes i = BS.foldl' (\acc b -> acc `shiftL` 8 .|. fromIntegral b) 0 (BS.take n (BS.drop i bytes))

readEntry :: FilePath -> Int64 -> Int -> IO BS.ByteString
readEntry path off len =
    withBinaryFile path ReadMode $ \h -> do
        hSeek h AbsoluteSeek (fromIntegral off)
        BS.hGet h len

-- --------------------------------------------------------------------------
-- Building
-- --------------------------------------------------------------------------

-- | Add to the store every entry it lacks, and answer how many were added.
--
-- The caller names every entry the store should hold, by block, and supplies
-- the @.cabal@ bytes at a block and the reduction of those bytes; a reduction
-- of 'Nothing' (a file that does not parse) leaves the entry out, and the
-- caller's fallback parses it again when a solve needs it. Such entries are
-- tried again on every extension.
--
-- @pubgrub-hs@ rebuilds its store from nothing; this one is extended in place,
-- because a block names a revision for good and the index only grows. New
-- entries are appended to the data file and the index is rewritten, to a
-- temporary name renamed over the old one, so an interrupted extension leaves
-- the old index pointing into the old prefix of the data file, and the next
-- extension appends after whatever was left behind. A store of another format
-- is discarded and built again.
--
-- The reductions run on every capability, a batch at a time; the bytes are
-- read and the entries written on the calling thread.
extendStore
    :: FilePath
    -- ^ the directory that holds the index tarball
    -> [(Word32, PackageName, Version)]
    -- ^ every entry the store should hold
    -> (Word32 -> IO BS.ByteString)
    -- ^ the @.cabal@ bytes at a block
    -> (BS.ByteString -> Maybe StoredRelease)
    -- ^ the reduction
    -> (Int -> Int -> IO ())
    -- ^ progress: entries done, of how many
    -> IO Int
extendStore dir wanted readBytes reduce progress = do
    let StorePaths{spBlob, spIndex} = storePaths dir
    haveBlob <- doesFileExist spBlob
    existing <- if haveBlob then readIndex spIndex else pure Nothing
    old <- case existing of
        Just records -> pure (allRecords records)
        Nothing -> do
            -- No usable index: whatever the data file holds is unreachable.
            when haveBlob (removeFile spBlob)
            pure []
    let have = Set.fromList [blk | (blk, _, _) <- old]
        missing = dedupe have wanted
        total = length missing
    if total == 0
        then pure 0
        else do
            -- Appending starts at the end of whatever is there, including the
            -- tail of an interrupted extension.
            blobLeft <- doesFileExist spBlob
            start <- if blobLeft then fromIntegral <$> getFileSize spBlob else pure 0
            caps <- getNumCapabilities
            (_, added, _) <-
                withBinaryFile spBlob AppendMode $ \h ->
                    foldM
                        ( \(!off, acc, !n) batch -> do
                            inputs <- forM batch $ \(blk, pn, v) -> (,) (blk, pn, v) <$> readBytes blk
                            encoded <- parallelMap caps (\((_, pn, v), bytes) -> BL.toStrict . serialise . (,,) pn v <$> reduce bytes) inputs
                            (off', acc') <-
                                foldM
                                    ( \(!o, a) (((blk, _, _), _), e) -> case e of
                                        Nothing -> pure (o, a)
                                        Just bytes -> do
                                            BS.hPut h bytes
                                            let len = fromIntegral (BS.length bytes)
                                            pure (o + len, (blk, o, len) : a)
                                    )
                                    (off, acc)
                                    (zip inputs encoded)
                            let n' = n + length batch
                            progress n' total
                            pure (off', acc', n')
                        )
                        (start, [], 0 :: Int)
                        (chunksOf batchSize missing)
            let tmpIndex = spIndex <.> "tmp"
            BL.writeFile tmpIndex . BB.toLazyByteString $
                BB.word64BE (fromIntegral storeFormatVersion)
                    <> foldMap
                        (\(blk, off, len) -> BB.word32BE blk <> BB.int64BE off <> BB.word32BE (fromIntegral len))
                        (sortBy (comparing (\(blk, _, _) -> blk)) (old ++ added))
            renameFile tmpIndex spIndex
            pure (length added)
  where
    batchSize = 1024

    dedupe have = go have
      where
        go _ [] = []
        go seen (e@(blk, _, _) : rest)
            | blk `Set.member` seen = go seen rest
            | otherwise = e : go (Set.insert blk seen) rest

-- | Apply a function to every element, on @n@ threads, each result forced to a
-- strict byte string or 'Nothing'; the order is kept. An exception in any
-- thread is rethrown here.
parallelMap :: Int -> (a -> Maybe BS.ByteString) -> [a] -> IO [Maybe BS.ByteString]
parallelMap n f xs = do
    vars <-
        forM (slices (max 1 n) xs) $ \slice -> do
            var <- newEmptyMVar
            _ <- forkIO (try (evaluate (forced (map f slice))) >>= putMVar var)
            pure var
    results <- mapM takeMVar vars
    concat <$> mapM (either (throwIO :: SomeException -> IO a) pure) results
  where
    forced ys = foldr (\y r -> maybe () (`seq` ()) y `seq` r) () ys `seq` ys

-- | Contiguous slices, as even as the length allows.
slices :: Int -> [a] -> [[a]]
slices n xs = go (length xs) n xs
  where
    go _ _ [] = []
    go len k ys =
        let size = (len + k - 1) `div` k
            (here, rest) = splitAt size ys
         in here : go (len - size) (k - 1) rest

chunksOf :: Int -> [a] -> [[a]]
chunksOf _ [] = []
chunksOf k ys = let (here, rest) = splitAt k ys in here : chunksOf k rest
