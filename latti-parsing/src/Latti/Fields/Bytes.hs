{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE MagicHash #-}
{-# LANGUAGE UnboxedTuples #-}

-- |
-- Module      :  Latti.Fields.Bytes
-- License     :  BSD3
--
-- The bytes of a 'Text'.
--
-- A 'Text' is UTF-8 by construction, and the fields format is defined on
-- its bytes: every character the grammar names is ASCII, columns count
-- bytes, and an offset is a byte offset, as in @Cabal-syntax@. These are
-- the byte-level operations the package needs, all on the 'Text' itself:
-- nothing here decodes, and nothing copies but what says so.
--
-- A byte below 0x80 never occurs inside the encoding of another character,
-- so asking for an ASCII byte is asking for the ASCII character, and
-- cutting a 'Text' next to one cuts between characters.
module Latti.Fields.Bytes
  ( lengthBytes
  , byteAt
  , takeBytes
  , dropBytes
  , sliceBytes
  , isPrefixAt
  , elemByte
  , countByte
  , anyByte
  , allByte
  , prefixBytes
  , shortBytes
  , shortSlice
  , lowerAscii
  ) where

import qualified Data.ByteString as B
import Data.ByteString.Short.Internal (ShortByteString (SBS))
import qualified Data.Text as T
import qualified Data.Text.Array as A
import Data.Text.Internal (Text (..))
import Data.Text.Unsafe (dropWord8, lengthWord8, takeWord8)
import Data.Word (Word8)
import GHC.Exts (Int (I#), copyByteArray#, newByteArray#, unsafeFreezeByteArray#, (+#), (-#))
import GHC.ST (ST (..), runST)

-- | The length in bytes. @O(1)@.
lengthBytes :: Text -> Int
lengthBytes = lengthWord8
{-# INLINE lengthBytes #-}

-- | The byte at an offset, which must be within the text.
byteAt :: Text -> Int -> Word8
byteAt (Text arr off _) i = A.unsafeIndex arr (off + i)
{-# INLINE byteAt #-}

-- | The first @n@ bytes, or all of the text if it is shorter. @O(1)@.
--
-- The cut must fall between two characters; it does when the byte on
-- either side of it is ASCII.
takeBytes :: Int -> Text -> Text
takeBytes n t
  | n <= 0 = T.empty
  | n >= lengthWord8 t = t
  | otherwise = takeWord8 n t

-- | The text without its first @n@ bytes. @O(1)@. The cut must fall
-- between two characters, as for 'takeBytes'.
dropBytes :: Int -> Text -> Text
dropBytes n t
  | n <= 0 = t
  | n >= lengthWord8 t = T.empty
  | otherwise = dropWord8 n t

-- | The bytes from one offset up to another. @O(1)@. Both offsets must be
-- within the text and between two characters, as for 'takeBytes'.
sliceBytes :: Text -> Int -> Int -> Text
sliceBytes (Text arr off _) i j = Text arr (off + i) (j - i)
{-# INLINE sliceBytes #-}

-- | Whether the first text is what the second holds at an offset, byte
-- for byte. Nothing is cut, so the offset may be anywhere.
isPrefixAt :: Text -> Text -> Int -> Bool
isPrefixAt p t i = i >= 0 && i + n <= lengthWord8 t && go 0
  where
    n = lengthWord8 p
    go !k = k >= n || (byteAt p k == byteAt t (i + k) && go (k + 1))

-- | How many bytes satisfy a predicate.
countBytes :: (Word8 -> Bool) -> Text -> Int
countBytes p t = go 0 0
  where
    n = lengthWord8 t
    go !i !k
      | i >= n = k
      | p (byteAt t i) = go (i + 1) (k + 1)
      | otherwise = go (i + 1) k
{-# INLINE countBytes #-}

-- | Whether some byte satisfies a predicate.
anyByte :: (Word8 -> Bool) -> Text -> Bool
anyByte p t = go 0
  where
    n = lengthWord8 t
    go !i = i < n && (p (byteAt t i) || go (i + 1))
{-# INLINE anyByte #-}

-- | Whether every byte satisfies a predicate.
allByte :: (Word8 -> Bool) -> Text -> Bool
allByte p = not . anyByte (not . p)
{-# INLINE allByte #-}

-- | Whether a byte occurs.
elemByte :: Word8 -> Text -> Bool
elemByte w = anyByte (== w)

-- | How often a byte occurs.
countByte :: Word8 -> Text -> Int
countByte w = countBytes (== w)

-- | A copy of the first @n@ bytes, or of all of them if there are fewer.
-- Unlike 'takeBytes' this may cut a character in two, which is why the
-- result is bytes: it is for quoting input in a message, byte for byte as
-- @Cabal-syntax@ does.
prefixBytes :: Int -> Text -> B.ByteString
prefixBytes n t = B.pack [byteAt t i | i <- [0 .. min n (lengthWord8 t) - 1]]

-- | A copy of the bytes, as a short byte string.
shortBytes :: Text -> ShortByteString
shortBytes t = shortSlice t 0 (lengthWord8 t)

-- | A copy of the bytes from one offset up to another, as a short byte
-- string. The offsets must be within the text; they may cut a character,
-- since the result is bytes.
shortSlice :: Text -> Int -> Int -> ShortByteString
shortSlice (Text (A.ByteArray src) (I# off) _) (I# i) (I# j) = runST $ ST $ \s0 ->
  let n = j -# i
   in case newByteArray# n s0 of
        (# s1, marr #) -> case copyByteArray# src (off +# i) marr 0# n s1 of
          s2 -> case unsafeFreezeByteArray# marr s2 of
            (# s3, arr #) -> (# s3, SBS arr #)

-- | Lower-case the letters @A@ to @Z@ and nothing else.
--
-- Every other character is kept as it is, so the result has the bytes of
-- the argument but for those letters, and is the argument itself when it
-- has none of them.
lowerAscii :: Text -> Text
lowerAscii t@(Text arr off len)
  | anyByte isUpper t = Text lowered 0 len
  | otherwise = t
  where
    isUpper w = w >= 0x41 && w <= 0x5A
    lowered = A.run $ do
      marr <- A.new len
      let go !i
            | i >= len = pure marr
            | otherwise = do
                let w = A.unsafeIndex arr (off + i)
                A.unsafeWrite marr i (if isUpper w then w + 0x20 else w)
                go (i + 1)
      go 0
