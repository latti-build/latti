-- |
-- Module      :  Latti.Fields.Style
-- License     :  BSD3
--
-- Style inference: what new syntax should look like so that it matches the
-- file it goes into. See @EXACT.md@ §9.
--
-- 'Style' holds what is decided once per document. Everything else is decided
-- by each edit from the container it edits ('Local'): new items copy the
-- indentation bytes of a sibling (bytes, not a width, so tab-indented files
-- stay tab-indented), pad their colon to the column their siblings align
-- their values to, and copy the shape of a sibling's multi-line value.
module Latti.Fields.Style
  ( -- * Per document
    Style (..)
  , NameCase (..)
  , ValueShape (..)
  , inferStyle
  , defaultStyle

    -- * Per container
  , Local (..)
  , inferLocal
  , itemsAtLineStart
  , itemIndents
  , valueColumn
  , multiLineShape
  , firstLineInline
  , continuationIndents
  , indentWidth
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.Foldable (toList)
import Data.List (sortOn)
import qualified Data.Map.Strict as Map
import Data.Maybe (listToMaybe, mapMaybe)
import Latti.Fields.Optics (Container (..), blockOf, universe)
import Latti.Fields.Placement
import Latti.Fields.Syntax

-------------------------------------------------------------------------------
-- Per document
-------------------------------------------------------------------------------

-- | What is decided once per document.
data Style = Style
  { styleNewline :: !ByteString
  -- ^ the most frequent line ending; @\\n@ if the file has none
  , styleIndentStep :: !ByteString
  -- ^ the most frequent child-minus-parent indentation; four spaces if none
  , styleNameCase :: !NameCase
  -- ^ 'TitleCase' if most field names start upper-case
  , styleValueShape :: !ValueShape
  -- ^ for multi-line values when no sibling shows one
  }
  deriving (Eq, Show)

-- | How to spell the name of a new field.
data NameCase
  = -- | as the caller gave it
    AsGiven
  | -- | each hyphen-separated word capitalised: @Build-Depends@
    TitleCase
  deriving (Eq, Show)

-- | Where the first line of a multi-line value goes.
data ValueShape
  = -- | on the name's line
    FirstLineInline
  | -- | on a line of its own, like the rest
    FirstLineBelow
  deriving (Eq, Show)

-- | The style for a new file: LF, four spaces, names as given, multi-line
-- values starting below the name.
defaultStyle :: Style
defaultStyle = Style (B8.pack "\n") (B8.pack "    ") AsGiven FirstLineBelow

-- | Infer a document's style; anything the document does not show is taken
-- from 'defaultStyle'.
inferStyle :: Document Token -> Style
inferStyle doc =
  Style
    { styleNewline = mostFrequent (styleNewline defaultStyle) [tokenText t | t <- toList doc, tokenKind t == Newline]
    , styleIndentStep = mostFrequent (styleIndentStep defaultStyle) (indentSteps B.empty doc)
    , styleNameCase = if upper > lower then TitleCase else AsGiven
    , styleValueShape = if inline > below then FirstLineInline else FirstLineBelow
    }
  where
    allItems = universe doc
    names = [tokenText (fieldItemName f) | ItemField f <- allItems]
    upper = length (filter (startsWith (`elem` ['A' .. 'Z'])) names)
    lower = length (filter (startsWith (`elem` ['a' .. 'z'])) names)
    startsWith p n = maybe False (p . fst) (B8.uncons n)
    shapes = mapMaybe (fmap fst . multiLineShape) [f | ItemField f <- allItems]
    inline = length (filter (== FirstLineInline) shapes)
    below = length (filter (== FirstLineBelow) shapes)

-- | Every child-minus-parent indentation in a container, recursively, for
-- children that start their own line and whose indentation extends their
-- parent's.
indentSteps :: Container c => ByteString -> c Token -> [ByteString]
indentSteps parent c =
  concat
    [ [ B.drop (B.length parent) ind
      | atStart
      , parent `B.isPrefixOf` ind
      , B.length ind > B.length parent
      ]
        ++ case i of
          ItemSection s -> indentSteps ind s
          ItemField _ -> []
    | (atStart, ind, i) <- zip3 (itemsAtLineStart c) (itemIndents c) (nodes (blockOf c))
    ]

-- | The most frequent element, the first seen winning a tie; the default if
-- there are none.
mostFrequent :: ByteString -> [ByteString] -> ByteString
mostFrequent def xs = case sortOn (\(k, (n, firstSeen)) -> (negate n, firstSeen, k)) (Map.toList counts) of
  (k, _) : _ -> k
  [] -> def
  where
    counts = Map.fromListWith merge [(x, (1 :: Int, i)) | (i, x) <- zip [0 :: Int ..] xs]
    merge (n, i) (m, j) = (n + m, min i j)

-------------------------------------------------------------------------------
-- Per container
-------------------------------------------------------------------------------

-- | What a new item copies from the items around it.
data Local = Local
  { localIndent :: !ByteString
  -- ^ the indentation bytes for a new item
  , localAlign :: !(Maybe Int)
  -- ^ the column sibling fields align their values to, if they do
  , localShape :: !(Maybe (ValueShape, ByteString))
  -- ^ the shape of a sibling's multi-line value, and the indentation bytes
  -- of its continuation lines
  }
  deriving (Eq, Show)

-- | What a new item at the given index of a container copies.
--
-- The indentation is a sibling's that starts its own line: the item at the
-- index, else the one before it, else the nearest. With no such sibling it is
-- the container's own indentation plus the indentation step, or none at the
-- top level.
inferLocal :: Container c => Style -> Maybe ByteString -> Int -> c Token -> Local
inferLocal style containerIndent k c =
  Local
    { localIndent = maybe fallback id (listToMaybe (map snd byDistance))
    , localAlign = alignment [f | ItemField f <- is]
    , localShape = listToMaybe (mapMaybe (\(_, i) -> fieldShape i) byDistance')
    }
  where
    is = nodes (blockOf c)
    starts = itemsAtLineStart c
    indents = itemIndents c
    -- Siblings that start their own line, nearest the index first: the one
    -- at the index, then the one before it, then outwards.
    byDistance = sortOn fst [(distance j, ind) | (j, (True, ind)) <- zip [0 ..] (zip starts indents)]
    byDistance' = sortOn fst [(distance j, i) | (j, i) <- zip [0 ..] is]
    distance j = if j >= k then 2 * (j - k) else 2 * (k - j) - 1 :: Int
    fallback = maybe B.empty (<> styleIndentStep style) containerIndent
    fieldShape (ItemField f) = multiLineShape f
    fieldShape _ = Nothing

-- | The column sibling fields align their values to: the most common value
-- column among fields with their first line on the name's line, provided at
-- least two share it and at least one of those is padded.
alignment :: [FieldItem Token] -> Maybe Int
alignment fs = case sortOn (\(col, (n, _)) -> (negate n, col)) (Map.toList counts) of
  (col, (n, padded)) : _ | n >= 2, padded -> Just col
  _ -> Nothing
  where
    counts = Map.fromListWith (\(a, p) (b, q) -> (a + b, p || q)) [(col, (1 :: Int, pad)) | Just (col, pad) <- map valueColumn fs]

-- | The column a field's value starts at, if its first line is on the
-- name's line, and whether the colon is padded (more than one byte of
-- whitespace after it, or any before it). A tab before the value makes the
-- column ambiguous, and counts as unaligned.
valueColumn :: FieldItem Token -> Maybe (Int, Bool)
valueColumn f@(FieldItem ind name bc colon value) = case value of
  LayoutValue ts
    | firstLineInline f
    , not (B.any (== 0x09) before) ->
        Just (indentWidth before, B.length afterColon > 1 || not (null bc))
    where
      afterColon = B.concat [tokenText t | t <- takeWhile ((/= Line) . tokenKind) ts]
      before = B.concat (map tokenText ind ++ [tokenText name] ++ map tokenText bc ++ [tokenText colon, afterColon])
  _ -> Nothing

-- | Whether a field's first value line is on the name's line.
firstLineInline :: FieldItem Token -> Bool
firstLineInline f = case fieldItemValue f of
  LayoutValue ts -> case break ((== Line) . tokenKind) ts of
    (before, _ : _) -> not (any isNewlineToken before)
    _ -> False
  _ -> False

-- | The indentation of each continuation line of a value: the space after
-- the newline in front of each line but an inline first one.
continuationIndents :: FieldItem Token -> [ByteString]
continuationIndents f = [maybe B.empty tokenText (lineIndent l) | l <- ls, any ((== Line) . tokenKind) l]
  where
    (Gap _ ls _ _) = splitGap False False (toList (fieldItemValue f))

-- | The shape of a multi-line layout value: where its first line is, and the
-- indentation of its first continuation line.
multiLineShape :: FieldItem Token -> Maybe (ValueShape, ByteString)
multiLineShape f@(FieldItem _ _ _ _ (LayoutValue _)) = case continuationIndents f of
  ind : _ : _ | not inline -> Just (FirstLineBelow, ind)
  ind : _ | inline -> Just (FirstLineInline, ind)
  _ -> Nothing
  where
    inline = firstLineInline f
multiLineShape _ = Nothing

-- | For each item of a container, whether it starts its own line: whether
-- the trivia in front of it holds a newline. The first item of a document
-- starts its line, byte-order mark or not.
itemsAtLineStart :: Container c => c Token -> [Bool]
itemsAtLineStart c = zipWith starts [0 :: Int ..] (init gaps)
  where
    (gaps, _) = gapsAndNodes (blockOf c)
    starts j g
      | j == 0 && blockStartsLine c = True
      | otherwise = hasNewline g

-- | The indentation of each item of a container.
itemIndents :: Container c => c Token -> [ByteString]
itemIndents c = map itemIndent (nodes (blockOf c))
