{-# LANGUAGE BangPatterns #-}

-- | Turning byte offsets into 1-indexed @row:column@ 'Position's.
--
-- The @flatparse@ parser in "Distribution.Fields.Parser" annotates everything
-- it builds with a raw byte offset, and only converts those offsets to
-- 'Position's once, at the end. This module holds the conversion.
--
-- Rows are just a matter of counting line terminators, and columns count
-- __bytes__, exactly as @Cabal-fields@' Alex lexer does — so a multi-byte UTF-8
-- character makes every later column on its line too large, in both
-- implementations. The one exception is a UTF-8 non-breaking space (@0xC2
-- 0xA0@) used as indentation, which counts as a single column: after consuming
-- a line's indentation the Alex lexer nudges its position by
-- @characters - bytes@, so every position from the end of that run onwards
-- shifts left by the number of non-breaking spaces in it.
--
-- Which runs of whitespace count as indentation is not decidable from the bytes
-- alone — it depends on the lexer mode, and hence on the parse — so the parser
-- reports them ('ColumnFix') and this module simply applies what it is told.
module Distribution.Fields.LineMap
  ( ColumnFix (..)
  , LineMap
  , mkLineMap
  , offsetToPosition
  ) where

import Data.Array.Unboxed (UArray, bounds, listArray, (!))
import qualified Data.ByteString as B
import qualified Data.IntMap.Strict as IM
import Data.Word (Word8)
import Distribution.Fields.Position (Position (..))

-- | One run of leading whitespace that the lexer consumed as indentation and
-- that contained at least one non-breaking space: where the run starts, where
-- it ends, and how many non-breaking spaces it holds. Offsets are from the
-- start of the input.
data ColumnFix = ColumnFix !Int !Int !Int
  deriving (Eq, Show)

-- | A precomputed index of an input's lines, built once per parse.
data LineMap = LineMap
  { lmInput :: !B.ByteString
  , lmStarts :: !(UArray Int Int)
  -- ^ offset of the first byte of each line
  , lmFixes :: !(IM.IntMap ColumnFix)
  -- ^ line index (0-based) to the column correction on that line, if any
  }

-- | Index the lines of an input, and record the column corrections the parse
-- reported. @O(n)@ in the length of the input.
--
-- A final line is always recorded for the offset just past the last line
-- terminator, so that the end-of-input offset has a position too.
mkLineMap :: B.ByteString -> [ColumnFix] -> LineMap
mkLineMap bs fixes = lm {lmFixes = IM.fromList (map keyed fixes)}
  where
    lm =
      LineMap
        { lmInput = bs
        , lmStarts = listArray (0, length starts - 1) starts
        , lmFixes = IM.empty
        }
    keyed fix@(ColumnFix start _ _) = (lineIndex lm start, fix)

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
offsetToPosition lm !o = Position (li + 1) (o - st + 1 - correction)
  where
    li = lineIndex lm o
    st = lmStarts lm ! li
    correction = case IM.lookup li (lmFixes lm) of
      Nothing -> 0
      Just (ColumnFix runStart runEnd nbsp)
        | o >= runEnd -> nbsp
        | o <= runStart -> 0
        -- Inside the run. No token starts here in practice, but the run is
        -- short, so a linear count is cheaper than another table.
        | otherwise -> countNbsp runStart
      where
        countNbsp !i
          | i >= o = 0
          | B.index (lmInput lm) i == 0xC2 = 1 + countNbsp (i + 2)
          | otherwise = countNbsp (i + 1)

-- | Index of the line containing an offset: the largest @i@ with
-- @starts ! i <= o@.
lineIndex :: LineMap -> Int -> Int
lineIndex lm !o = go lo hi
  where
    (lo, hi) = bounds (lmStarts lm)
    go !a !b
      | a >= b = a
      | lmStarts lm ! m <= o = go m b
      | otherwise = go a (m - 1)
      where
        m = (a + b + 1) `div` 2
