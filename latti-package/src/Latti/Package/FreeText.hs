{-# LANGUAGE OverloadedStrings #-}

-- | The value of a descriptive field (@synopsis@, @description@, …), read
-- as cabal reads it: from the field's lines and where they are in the
-- file, since the indentation of a line may be part of the text.
module Latti.Package.FreeText
  ( freeText
  , trimSpace
  ) where

import qualified Data.ByteString as B
import qualified Data.ByteString.Short as SBS
import Data.Word (Word8)

import Latti.Fields.Field (FieldLine (..))
import Latti.Fields.Position (Position (..))
import Latti.Package (SpecVersion (..))

-- | A free-text field's value, from the position of its name and its
-- lines. One line is as written. More are joined two ways, by the file's
-- @cabal-version@:
--
-- * before 3.0, each line without the white space around it, and a line
--   that is only @.@ is an empty one, which is how a paragraph break was
--   written;
-- * from 3.0, each line keeps its indentation beyond the least indented
--   one, the first included unless it is beside the field's name, and an
--   empty line of the file is an empty line of the text.
--
-- White space is what Haskell's 'Data.Char.isSpace' is in UTF-8, the
-- no-break space and the other spaces of Unicode among it, as cabal trims
-- the text it decoded. The text is valid UTF-8: cabal decodes the file's
-- bytes with each invalid one replaced ('replaceInvalid').
freeText :: SpecVersion -> Position -> [FieldLine Position] -> SBS.ShortByteString
freeText spec name fls = SBS.toShort (replaceInvalid (joined spec name fls))

joined :: SpecVersion -> Position -> [FieldLine Position] -> B.ByteString
joined spec (Position nameRow _) fls = case fls of
  [] -> B.empty
  [FieldLine _ bs] -> bs
  FieldLine (Position row1 col1) bs1 : rest
    | spec >= SpecVersion [3, 0] ->
        let least = minimum (col1 : [c | FieldLine (Position _ c) _ <- rest])
            first
              | row1 == nameRow = bs1
              | otherwise = spaces (col1 - least) <> bs1
         in B.concat (first : following least row1 rest)
    | otherwise -> B.intercalate "\n" (map dotted fls)
  where
    following _ _ [] = []
    following least prevRow (FieldLine (Position row col) bs : more) =
      B.replicate (row - prevRow) 10 : spaces (col - least) : bs : following least row more
    spaces n = B.replicate (max 0 n) 32
    dotted (FieldLine _ bs) = case trimSpace bs of
      "." -> B.empty
      s -> s

-- | Bytes without the white space at either end, white space being what
-- 'Data.Char.isSpace' takes, in UTF-8: what cabal's parser of a field's
-- value skips around it, and its trim of a line of free text.
trimSpace :: B.ByteString -> B.ByteString
trimSpace = dropEnd . dropStart
  where
    dropStart s = case leadingSpace s of
      0 -> s
      n -> dropStart (B.drop n s)
    dropEnd s = case trailingSpace s of
      0 -> s
      n -> dropEnd (B.take (B.length s - n) s)

-- | The length of the white space character a string starts with, or 0.
leadingSpace :: B.ByteString -> Int
leadingSpace s
  | n >= 1, asciiSpace (at 0) = 1
  | n >= 2, at 0 == 0xC2, at 1 == 0xA0 = 2
  | n >= 3, wide (at 0) (at 1) (at 2) = 3
  | otherwise = 0
  where
    n = B.length s
    at = B.index s

-- | The length of the white space character a string ends with, or 0.
trailingSpace :: B.ByteString -> Int
trailingSpace s
  | n >= 1, asciiSpace (at 1) = 1
  | n >= 2, at 2 == 0xC2, at 1 == 0xA0 = 2
  | n >= 3, wide (at 3) (at 2) (at 1) = 3
  | otherwise = 0
  where
    n = B.length s
    at i = B.index s (n - i)

asciiSpace :: Word8 -> Bool
asciiSpace c = c == 32 || (c >= 9 && c <= 13)

-- | The spaces of Unicode in three bytes: U+1680, U+2000 to U+200A,
-- U+202F, U+205F and U+3000.
wide :: Word8 -> Word8 -> Word8 -> Bool
wide a b c =
  (a == 0xE1 && b == 0x9A && c == 0x80)
    || (a == 0xE2 && b == 0x80 && ((c >= 0x80 && c <= 0x8A) || c == 0xAF))
    || (a == 0xE2 && b == 0x81 && c == 0x9F)
    || (a == 0xE3 && b == 0x80 && c == 0x80)

-- | UTF-8 with every byte that does not start a well-formed sequence
-- replaced by U+FFFD, as @text@'s lenient decoding replaces it, which is
-- how cabal reads free text: @Grönroos@ in Latin-1 is @Gr\xEF\xBF\xBDnroos@.
-- A sequence is well-formed as the Unicode standard's table 3-7 has it:
-- no overlong form, no surrogate, nothing above U+10FFFF.
replaceInvalid :: B.ByteString -> B.ByteString
replaceInvalid s
  | B.all (< 0x80) s = s
  | valid 0 = s
  | otherwise = B.pack (go 0)
  where
    n = B.length s
    valid i
      | i >= n = True
      | otherwise = case wellFormed i of
          0 -> False
          k -> valid (i + k)
    go i
      | i >= n = []
      | otherwise = case wellFormed i of
          0 -> 0xEF : 0xBF : 0xBD : go (i + 1)
          k -> map (B.index s) [i .. i + k - 1] ++ go (i + k)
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
