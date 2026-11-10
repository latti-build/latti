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
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.ByteString.Short as SBS
import Data.Char (chr, ord)
import Data.Word (Word8)
import Data.List (isPrefixOf)
import System.FilePath (normalise, pathSeparator)

newtype Path = Path SBS.ShortByteString
    deriving stock (Eq, Ord)
    deriving newtype (Serialise)

instance Show Path where
    show = show . toFilePath

-- | A path, normalised. A path the build hands in is mostly normalised
-- already, so one that is, by 'isNormal', is taken as it is rather than
-- split and joined again.
fromFilePath :: FilePath -> Path
fromFilePath p
    -- Nearly every path is ASCII, whose UTF-8 is a byte a character:
    -- written straight into the array, without a list of bytes between.
    | all (< '\x80') normal = Path (SBS.toShort (BC.pack normal))
    | otherwise = Path (SBS.pack (encodeString normal))
  where
    normal = if isNormal p then p else normalise p

-- | Whether 'normalise' leaves the path as it is, when that is cheap to
-- see: a POSIX path with no empty segment and no @.@ segment but a lone
-- @.@. 'False' says nothing, and the path is normalised; on Windows,
-- whose 'normalise' also changes separators and drives, it is always
-- 'False'.
isNormal :: FilePath -> Bool
isNormal p = pathSeparator == '/' && not (null p) && not ("./" `isPrefixOf` p) && go p
  where
    go s = case s of
        '/' : '/' : _ -> False
        '/' : '.' : '/' : _ -> False
        ['/', '.'] -> False
        _ : rest -> go rest
        [] -> True

toFilePath :: Path -> FilePath
toFilePath (Path bytes)
    | B.all (< 0x80) flat = BC.unpack flat
    | otherwise = decode (B.unpack flat)
  where
    flat = SBS.fromShort bytes

-- | A string's 'encode', an ASCII character a byte without a list of its
-- own.
encodeString :: String -> [Word8]
encodeString s = case s of
    [] -> []
    c : rest
        | ord c < 0x80 -> fromIntegral (ord c) : encodeString rest
        | otherwise -> encode c ++ encodeString rest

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
