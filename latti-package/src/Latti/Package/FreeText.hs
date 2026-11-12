{-# LANGUAGE OverloadedStrings #-}

-- | The value of a descriptive field (@synopsis@, @description@, …), read
-- as cabal reads it: from the field's lines and where they are in the
-- file, since the indentation of a line may be part of the text.
module Latti.Package.FreeText
  ( freeText
  , trimSpace
  ) where

import qualified Data.ByteString.Short as SBS
import Data.Text (Text)
import qualified Data.Text as T

import Latti.Fields.Bytes (shortBytes)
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
-- The result is the UTF-8 of the text: the file is text (DESIGN.md §14),
-- so there is no byte to repair.
freeText :: SpecVersion -> Position -> [FieldLine Position] -> SBS.ShortByteString
freeText spec name fls = shortBytes (joined spec name fls)

joined :: SpecVersion -> Position -> [FieldLine Position] -> Text
joined spec (Position nameRow _) fls = case fls of
  [] -> T.empty
  [FieldLine _ line] -> line
  FieldLine (Position row1 col1) line1 : rest
    | spec >= SpecVersion [3, 0] ->
        let least = minimum (col1 : [c | FieldLine (Position _ c) _ <- rest])
            first
              | row1 == nameRow = line1
              | otherwise = spaces (col1 - least) <> line1
         in T.concat (first : following least row1 rest)
    | otherwise -> T.intercalate "\n" (map dotted fls)
  where
    following _ _ [] = []
    following least prevRow (FieldLine (Position row col) line : more) =
      T.replicate (row - prevRow) "\n" : spaces (col - least) : line : following least row more
    spaces n = T.replicate (max 0 n) " "
    dotted (FieldLine _ line) = case trimSpace line of
      "." -> T.empty
      s -> s

-- | Text without the white space at either end: what cabal's parser of a
-- field's value skips around it, and its trim of a line of free text.
--
-- White space is the characters 'Data.Char.isSpace' takes, written out:
-- the ASCII ones, the no-break space, and the spaces of Unicode (U+1680,
-- U+2000 to U+200A, U+202F, U+205F and U+3000). They are listed, not
-- asked of 'Data.Char.isSpace', so that what a file means does not follow
-- the Unicode tables of the compiler that built Lattice.
trimSpace :: Text -> Text
trimSpace = T.dropAround space
  where
    space c =
      c == ' '
        || (c >= '\t' && c <= '\r')
        || c == '\xA0'
        || c == '\x1680'
        || (c >= '\x2000' && c <= '\x200A')
        || c == '\x202F'
        || c == '\x205F'
        || c == '\x3000'
