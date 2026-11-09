-- | Unpacking a source tarball. cabal-install's
-- @Distribution.Client.Tar.extractTarGzFile@ and
-- @Distribution.Client.GZipUtils.maybeDecompress@.
module Latti.Tarball (
    extractTarGzFile,
) where

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Check as Tar
import Codec.Compression.Zlib.Internal
import Control.Applicative (Alternative (..))
import Control.Exception (SomeException (..), throw)
import Control.Monad.ST.Lazy (ST, runST)
import qualified Data.ByteString as Strict
import qualified Data.ByteString.Lazy as BS
import Data.ByteString.Lazy.Internal (ByteString (Chunk, Empty))

-- | Unpack a @.tar.gz@ into a directory, refusing an entry outside the
-- expected subdirectory (a tarbomb) or an insecure one.
extractTarGzFile ::
    -- | Destination directory
    FilePath ->
    -- | Expected subdir (to check for tarbombs)
    FilePath ->
    -- | Tarball
    FilePath ->
    IO ()
extractTarGzFile dir expected tar =
    Tar.unpackAndCheck
        ( \x ->
            SomeException
                <$> Tar.checkEntryTarbomb expected x
                    <|> SomeException
                <$> Tar.checkEntrySecurity x
        )
        dir
        . Tar.read
        . maybeDecompress
        =<< BS.readFile tar

-- | Attempts to decompress the `bytes' under the assumption that
-- "data format" error at the very beginning of the stream means
-- that it is already decompressed. Caller should make sanity checks
-- to verify that it is not, in fact, garbage.
--
-- This is to deal with http proxies that lie to us and transparently
-- decompress without removing the content-encoding header. See:
-- <https://github.com/haskell/cabal/issues/678>
maybeDecompress :: ByteString -> ByteString
maybeDecompress bytes = runST (go bytes decompressor)
  where
    decompressor :: DecompressStream (ST s)
    decompressor = decompressST gzipOrZlibFormat defaultDecompressParams

    -- DataError at the beginning of the stream probably means that stream is
    -- not compressed, so we return it as-is.
    -- TODO: alternatively, we might consider looking for the two magic bytes 1F 8B
    -- (https://en.wikipedia.org/wiki/Gzip#File_structure)
    -- at the beginning of the gzip header.  (not an option for zlib, though.)
    go :: Monad m => ByteString -> DecompressStream m -> m ByteString
    go cs (DecompressOutputAvailable bs k) = Chunk bs <$> (go' cs =<< k)
    go _ (DecompressStreamEnd _bs) = return Empty
    go _ (DecompressStreamError _err) = return bytes
    go cs (DecompressInputRequired k) = go cs' =<< k c
      where
        (c, cs') = uncons cs

    -- Once we have received any output though we regard errors as actual errors
    -- and we throw them (as pure exceptions).
    -- TODO: We could (and should) avoid these pure exceptions.
    go' :: Monad m => ByteString -> DecompressStream m -> m ByteString
    go' cs (DecompressOutputAvailable bs k) = Chunk bs <$> (go' cs =<< k)
    go' _ (DecompressStreamEnd _bs) = return Empty
    go' _ (DecompressStreamError err) = throw err
    go' cs (DecompressInputRequired k) = go' cs' =<< k c
      where
        (c, cs') = uncons cs

    uncons :: ByteString -> (Strict.ByteString, ByteString)
    uncons Empty = (Strict.empty, Empty)
    uncons (Chunk c cs) = (c, cs)
