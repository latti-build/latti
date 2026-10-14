{-# LANGUAGE BangPatterns #-}

-- | Turning byte offsets into 1-indexed @row:column@ 'Position's.
--
-- The parser reports an error at a raw byte offset, and this module resolves
-- it. Rows are a matter of counting line terminators, and columns count
-- __bytes__, exactly as @Cabal-syntax@'s Alex lexer does — so a multi-byte
-- UTF-8 character makes every later column on its line too large, in both
-- implementations. The one exception in the original, a UTF-8 non-breaking
-- space used as indentation counting as a single column, depends on the
-- parse, and is applied by "Latti.Fields.Project" when it walks a parsed
-- document; an error abandons the parse, so nothing is known about which
-- runs of whitespace were indentation, and its position gets no correction.
module Latti.Fields.LineMap
  ( LineMap
  , mkLineMap
  , offsetToPosition
  ) where

import Data.Array.Unboxed (UArray, bounds, listArray, (!))
import qualified Data.ByteString as B
import Data.Word (Word8)
import Latti.Fields.Position (Position (..))

-- | A precomputed index of an input's lines: the offset of the first byte of
-- each line.
newtype LineMap = LineMap (UArray Int Int)

-- | Index the lines of an input. @O(n)@ in the length of the input.
--
-- A final line is always recorded for the offset just past the last line
-- terminator, so that the end-of-input offset has a position too.
mkLineMap :: B.ByteString -> LineMap
mkLineMap bs = LineMap (listArray (0, length starts - 1) starts)
  where
    n = B.length bs
    starts = 0 : scanLines 0

    scanLines :: Int -> [Int]
    scanLines !i = case findEol i of
      Nothing -> []
      Just next -> next : scanLines next

    -- Offset of the start of the next line, if this one is terminated.
    -- Line terminators are @\n@, @\r\n@ and a lone @\r@ (Alex's @nl@).
    findEol :: Int -> Maybe Int
    findEol !i = case B.findIndex isEol (B.drop i bs) of
      Nothing -> Nothing
      Just k
        | B.index bs j == 0x0A -> Just (j + 1)
        | j + 1 < n && B.index bs (j + 1) == 0x0A -> Just (j + 2)
        | otherwise -> Just (j + 1)
        where
          j = i + k

    isEol :: Word8 -> Bool
    isEol w = w == 0x0A || w == 0x0D

-- | The 1-indexed @row:column@ of a byte offset.
offsetToPosition :: LineMap -> Int -> Position
offsetToPosition lm@(LineMap starts) !o = Position (li + 1) (o - starts ! li + 1)
  where
    li = lineIndex lm o

-- | Index of the line containing an offset: the largest @i@ with
-- @starts ! i <= o@.
lineIndex :: LineMap -> Int -> Int
lineIndex (LineMap starts) !o = go lo hi
  where
    (lo, hi) = bounds starts
    go !a !b
      | a >= b = a
      | starts ! m <= o = go m b
      | otherwise = go a (m - 1)
      where
        m = (a + b + 1) `div` 2
