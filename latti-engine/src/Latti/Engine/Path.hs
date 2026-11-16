-- | The engine's path: an 'OsPath', normalised (DESIGN.md §14, /Paths,
-- text and order/).
--
-- The engine keys its maps by paths (the producer of every output, the
-- inputs and outputs of every trace, the file-digest cache) and compares
-- them all the time. An 'OsPath' is one flat array of the platform's code
-- units, bytes on POSIX and UTF-16 on Windows, so two compare with one
-- @memcmp@, and it is what the file system takes, with no encoding in
-- between. A path is normalised once, where it enters the engine
-- ('fromOsPath'), so that two spellings of one path are one key.
--
-- 'Path's are ordered as the platform's representation is: by their bytes
-- on POSIX, and by the bytes of their UTF-16 code units on Windows. That
-- is not one order on every platform, and it is not the order of the
-- characters. The engine's maps are keyed by it; where something the
-- engine reports follows from it, the place says so
-- ("Latti.Engine.Rebuilder").
module Latti.Engine.Path (
    Path,
    fromOsPath,
    toOsPath,
) where

import Codec.Serialise (Serialise (..))
import Data.ByteString.Short (ShortByteString)
import qualified Data.ByteString.Short as SBS
import Data.Coerce (coerce)
import Data.Word (Word8)
import System.OsPath (OsPath, normalise, pathSeparator)
import qualified System.OsString as OsString

-- Every constructor between an 'OsPath' and its array, for 'coerce':
-- which of them there are depends on the platform.
import qualified System.OsString.Internal.Types as Representation

newtype Path = Path OsPath
    deriving (Eq, Ord)

instance Show Path where
    show = show . toOsPath

-- | The array as it is: the bytes on POSIX, the UTF-16 code units on
-- Windows. A database is read back on the platform that wrote it.
instance Serialise Path where
    encode = encode . representation
    decode = fromRepresentation <$> decode

representation :: Path -> ShortByteString
representation = coerce

-- | The inverse of 'representation': what it gave is normalised already.
fromRepresentation :: ShortByteString -> Path
fromRepresentation = coerce

-- | A path, normalised. A path the build hands in is mostly normalised
-- already, so one that is, by 'isNormal', is taken as it is rather than
-- split and joined again.
fromOsPath :: OsPath -> Path
fromOsPath p
    | isNormal p = Path p
    | otherwise = Path (normalise p)

toOsPath :: Path -> OsPath
toOsPath (Path p) = p

-- | Whether 'normalise' leaves the path as it is, when that is cheap to
-- see: a POSIX path with no empty segment and no @.@ segment but a lone
-- @.@. 'False' says nothing, and the path is normalised; on Windows,
-- whose 'normalise' also changes separators and drives, it is always
-- 'False'. One pass over the bytes, which makes nothing: every path the
-- build names goes through it.
isNormal :: OsPath -> Bool
isNormal p = posix && n > 0 && not (n > 1 && at 0 == dot && at 1 == slash) && go 0
  where
    posix = pathSeparator == OsString.unsafeFromChar '/'
    bytes = coerce p :: ShortByteString
    n = SBS.length bytes
    at = SBS.index bytes
    -- No @//@, no @/./@, and no @/.@ at the end.
    go i
        | i >= n = True
        | at i /= slash = go (i + 1)
        | i + 1 < n && at (i + 1) == slash = False
        | i + 1 < n && at (i + 1) == dot && (i + 2 == n || at (i + 2) == slash) = False
        | otherwise = go (i + 1)

slash, dot :: Word8
slash = 0x2F
dot = 0x2E
