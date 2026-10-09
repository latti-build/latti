-- |
-- Module      :  Latti.Fields.Exact.Trivia
-- License     :  BSD3
--
-- Structured views of trivia.
--
-- A 'Latti.Fields.Exact.Syntax.Token' stores its trivia as raw bytes. These
-- are total functions on those bytes, for code that has to look inside them.
-- Each view round-trips: @'renderLeading' . 'viewLeading' == id@, and the same
-- for 'Trailing', on any input, not only on well-formed trivia.
--
-- Horizontal whitespace is what the lexer accepts as indentation: space, tab,
-- and the UTF-8 non-breaking space (@C2 A0@). A newline is @\\n@, @\\r\\n@ or a
-- lone @\\r@.
module Latti.Fields.Exact.Trivia
  ( -- * Lines
    TriviaLine (..)
  , viewLine
  , renderLine

    -- * Leading trivia
  , Leading (..)
  , viewLeading
  , renderLeading

    -- * Trailing trivia
  , Trailing (..)
  , viewTrailing
  , renderTrailing

    -- * Measuring and splitting
  , indentWidth
  , spanHorizontal
  , breakNewline
  , splitLines
  , lastLine
  , hasNewline
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import Data.Word (Word8)

-- | One line of trivia.
--
-- For trivia that came from a parse, the indentation is followed either by a
-- comment or directly by the newline. A view of arbitrary bytes puts whatever
-- else follows the indentation in 'triviaComment' too, so that nothing is
-- lost.
data TriviaLine = TriviaLine
  { triviaIndent :: !ByteString
  -- ^ spaces, tabs and non-breaking spaces
  , triviaComment :: !(Maybe ByteString)
  -- ^ from @--@ to the end of the line, without the newline
  , triviaNewline :: !ByteString
  -- ^ @\\n@, @\\r\\n@, @\\r@, or empty for a final partial line
  }
  deriving (Eq, Show)

-- | Leading trivia: whole lines, then the indentation of the token.
--
-- The end-of-file token's leading trivia may end in a partial line rather
-- than in indentation; that line is the last element of 'leadingLines', with
-- an empty 'triviaNewline', and 'leadingIndent' is then empty.
data Leading = Leading
  { leadingLines :: [TriviaLine]
  , leadingIndent :: !ByteString
  }
  deriving (Eq, Show)

-- | Trailing trivia: the rest of a token's line.
data Trailing = Trailing
  { trailingSpace :: !ByteString
  , trailingComment :: !(Maybe ByteString)
  , trailingNewline :: !ByteString
  }
  deriving (Eq, Show)

-------------------------------------------------------------------------------
-- Views
-------------------------------------------------------------------------------

-- | View one line, up to and including its newline if it has one.
viewLine :: ByteString -> TriviaLine
viewLine bs = TriviaLine indent comment nl
  where
    (indent, rest) = spanHorizontal bs
    (body, nl) = breakNewline rest
    comment = if B.null body then Nothing else Just body

renderLine :: TriviaLine -> ByteString
renderLine (TriviaLine i c n) = B.concat [i, maybe B.empty id c, n]

viewLeading :: ByteString -> Leading
viewLeading bs = case lastLine bs of
  (whole, partial)
    | isIndentation partial ->
        Leading (map viewLine (splitLines whole)) partial
    | otherwise -> Leading (map viewLine (splitLines bs)) B.empty

renderLeading :: Leading -> ByteString
renderLeading (Leading ls i) = B.concat (map renderLine ls ++ [i])

viewTrailing :: ByteString -> Trailing
viewTrailing bs = Trailing sp comment nl
  where
    (sp, rest) = spanHorizontal bs
    (body, nl) = breakNewline rest
    comment = if B.null body then Nothing else Just body

renderTrailing :: Trailing -> ByteString
renderTrailing (Trailing s c n) = B.concat [s, maybe B.empty id c, n]

-------------------------------------------------------------------------------
-- Measuring and splitting
-------------------------------------------------------------------------------

-- | The width of a run of indentation in characters, as the lexer measures
-- it: a non-breaking space counts as one, and so does a tab. Bytes that are
-- not indentation count one each.
indentWidth :: ByteString -> Int
indentWidth bs = B.length bs - nbsps bs
  where
    nbsps b = case B.breakSubstring nbsp b of
      (_, r) | B.null r -> 0
      (_, r) -> 1 + nbsps (B.drop 2 r)

-- | Split off the longest prefix of horizontal whitespace: spaces, tabs and
-- whole non-breaking spaces.
spanHorizontal :: ByteString -> (ByteString, ByteString)
spanHorizontal bs = B.splitAt (go 0) bs
  where
    go i
      | i < B.length bs, isSpaceTab (B.index bs i) = go (i + 1)
      | i + 1 < B.length bs, B.index bs i == 0xC2, B.index bs (i + 1) == 0xA0 = go (i + 2)
      | otherwise = i

-- | Split at the first newline: the bytes before it, and the newline with
-- everything after it. A @\\r\\n@ is one newline.
breakNewline :: ByteString -> (ByteString, ByteString)
breakNewline = B.break isNewlineByte

-- | Split into lines, each with its newline. Only the last may lack one, and
-- it is left out if it is empty. @B.concat . splitLines == id@.
splitLines :: ByteString -> [ByteString]
splitLines bs
  | B.null bs = []
  | otherwise = case B.findIndex isNewlineByte bs of
      Nothing -> [bs]
      Just i ->
        let n
              | B.index bs i == 0x0D, i + 1 < B.length bs, B.index bs (i + 1) == 0x0A = i + 2
              | otherwise = i + 1
            (l, rest) = B.splitAt n bs
         in l : splitLines rest

-- | Split after the last newline: the whole lines, and the partial line after
-- them.
lastLine :: ByteString -> (ByteString, ByteString)
lastLine bs = case B.findIndexEnd isNewlineByte bs of
  Nothing -> (B.empty, bs)
  Just i -> B.splitAt (i + 1) bs

-- | Whether the bytes contain a newline.
hasNewline :: ByteString -> Bool
hasNewline = B.any isNewlineByte

-------------------------------------------------------------------------------
-- Bytes
-------------------------------------------------------------------------------

nbsp :: ByteString
nbsp = B.pack [0xC2, 0xA0]

isSpaceTab :: Word8 -> Bool
isSpaceTab w = w == 0x20 || w == 0x09

isNewlineByte :: Word8 -> Bool
isNewlineByte w = w == 0x0A || w == 0x0D

-- | Whether the bytes are all horizontal whitespace.
isIndentation :: ByteString -> Bool
isIndentation bs = B.null (snd (spanHorizontal bs))
