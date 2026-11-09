{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}

-- | The engine's path: a normalised 'FilePath' as the UTF-8 of its
-- characters, in one flat byte array.
--
-- The engine keys its maps by paths (the producer of every output, the
-- inputs and outputs of every trace, the file-digest cache) and compares
-- them all the time. Paths in a build share long prefixes, and two
-- 'String's compare a character at a time down a linked list; two 'Path's
-- compare with one @memcmp@, and take a byte a character rather than a
-- list cell. A path is turned into one once, where it enters the engine
-- ('fromFilePath'), and back into a 'FilePath' only where the engine
-- touches the file system or reports it ('toFilePath'). UTF-8 keeps the
-- order of the characters, so 'Path's sort as their 'FilePath's do.
--
-- The encoding takes every 'Char', the surrogates GHC decodes an
-- undecodable file-name byte to among them, so 'toFilePath' gives back
-- exactly the 'FilePath' that went in, normalised.
module Latti.Engine.Path (
    Path,
    fromFilePath,
    toFilePath,
) where

import Codec.Serialise (Serialise)
import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import qualified Data.ByteString.Short as SBS
import Data.Char (chr, ord)
import Data.Word (Word8)
import System.FilePath (normalise)

newtype Path = Path SBS.ShortByteString
    deriving stock (Eq, Ord)
    deriving newtype (Serialise)

instance Show Path where
    show = show . toFilePath

-- | A path, normalised.
fromFilePath :: FilePath -> Path
fromFilePath = Path . SBS.pack . concatMap encode . normalise

toFilePath :: Path -> FilePath
toFilePath (Path bytes) = decode (SBS.unpack bytes)

-- | UTF-8, without refusing the surrogates.
encode :: Char -> [Word8]
encode c
    | n < 0x80 = [fromIntegral n]
    | n < 0x800 = [0xC0 .|. byte (n `shiftR` 6), continuation n]
    | n < 0x10000 = [0xE0 .|. byte (n `shiftR` 12), continuation (n `shiftR` 6), continuation n]
    | otherwise = [0xF0 .|. byte (n `shiftR` 18), continuation (n `shiftR` 12), continuation (n `shiftR` 6), continuation n]
  where
    n = ord c
    byte = fromIntegral
    continuation m = 0x80 .|. byte (m .&. 0x3F)

-- | The inverse of 'encode', on what it wrote.
decode :: [Word8] -> String
decode [] = []
decode (b : bs)
    | b < 0x80 = chr (fromIntegral b) : decode bs
    | b < 0xE0 = multi 1 (fromIntegral b .&. 0x1F)
    | b < 0xF0 = multi 2 (fromIntegral b .&. 0x0F)
    | otherwise = multi 3 (fromIntegral b .&. 0x07)
  where
    multi :: Int -> Int -> String
    multi k lead =
        let (cs, rest) = splitAt k bs
         in chr (foldl (\acc w -> (acc `shiftL` 6) .|. (fromIntegral w .&. 0x3F)) lead cs) : decode rest
