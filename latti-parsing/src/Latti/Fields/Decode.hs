{-# LANGUAGE BangPatterns #-}

-- |
-- Module      :  Latti.Fields.Decode
-- License     :  BSD3
--
-- The bytes of a file as the text the parser reads.
--
-- A file in the fields format is UTF-8, and "Latti.Fields.Parser" takes
-- 'Text', which is UTF-8 by construction: no parser can be handed bytes
-- that are not. What becomes of such bytes is decided here, by whoever
-- decodes the file. 'decode' refuses them and says where the first one
-- is. A reader that must take what @Cabal-syntax@ takes decodes with
-- @text@'s lenient decoding instead, which makes each such byte U+FFFD as
-- cabal's own repair does.
--
-- Read the file as bytes and decode them: reading it as text through
-- "Data.Text.IO" decodes in the locale's encoding and translates line
-- endings.
module Latti.Fields.Decode
  ( decode
  , InvalidUtf8 (..)
  ) where

import qualified Data.ByteString as B
import Data.Text (Text)
import qualified Data.Text.Encoding as T
import Data.Word (Word8)
import Latti.Fields.Position (Position (..), showPos)

-- | Where a file stops being UTF-8: the offset of the first byte that
-- starts no well-formed sequence, and its row and column, both from 1 and
-- the column in bytes, as every position of the parser is.
data InvalidUtf8 = InvalidUtf8
  { invalidOffset :: !Int
  , invalidPosition :: !Position
  }
  deriving (Eq, Ord)

instance Show InvalidUtf8 where
  show (InvalidUtf8 _ pos) = showPos pos ++ ": not UTF-8"

-- | The text of a file's bytes, or where they are not UTF-8.
decode :: B.ByteString -> Either InvalidUtf8 Text
decode bytes = case T.decodeUtf8' bytes of
  Right text -> Right text
  Left _ -> Left (InvalidUtf8 offset (position offset))
  where
    offset = firstInvalid bytes
    -- Rows end at @\\n@, @\\r\\n@ and a lone @\\r@, as the lexer has them.
    position o = go 0 1 0
      where
        go !i !row !start
          | i >= o = Position row (o - start + 1)
          | c == 0x0A = go (i + 1) (row + 1) (i + 1)
          | c == 0x0D, i + 1 < o, B.index bytes (i + 1) == 0x0A = go (i + 2) (row + 1) (i + 2)
          | c == 0x0D = go (i + 1) (row + 1) (i + 1)
          | otherwise = go (i + 1) row start
          where
            c = B.index bytes i

-- | The offset of the first byte that starts no well-formed UTF-8
-- sequence, or the length if there is none. A sequence is well-formed as
-- the Unicode standard's table 3-7 has it: no overlong form, no surrogate,
-- nothing above U+10FFFF.
firstInvalid :: B.ByteString -> Int
firstInvalid s = go 0
  where
    n = B.length s
    go !i
      | i >= n = n
      | otherwise = case wellFormed i of
          0 -> i
          k -> go (i + k)
    at :: Int -> Word8
    at i = if i < n then B.index s i else 0
    -- The length of the well-formed sequence at an offset, or 0.
    wellFormed i
      | a < 0x80 = 1
      | a >= 0xC2 && a <= 0xDF = if tail1 (i + 1) then 2 else 0
      | a == 0xE0 = three 0xA0 0xBF
      | a >= 0xE1 && a <= 0xEC = three 0x80 0xBF
      | a == 0xED = three 0x80 0x9F
      | a >= 0xEE && a <= 0xEF = three 0x80 0xBF
      | a == 0xF0 = four 0x90 0xBF
      | a >= 0xF1 && a <= 0xF3 = four 0x80 0xBF
      | a == 0xF4 = four 0x80 0x8F
      | otherwise = 0
      where
        a = at i
        b = at (i + 1)
        three lo hi = if b >= lo && b <= hi && tail1 (i + 2) then 3 else 0
        four lo hi = if b >= lo && b <= hi && tail1 (i + 2) && tail1 (i + 3) then 4 else 0
    tail1 j = at j >= 0x80 && at j <= 0xBF
