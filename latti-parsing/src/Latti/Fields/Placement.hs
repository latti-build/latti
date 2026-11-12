{-# LANGUAGE OverloadedStrings #-}

-- |
-- Module      :  Latti.Fields.Placement
-- License     :  BSD3
--
-- The placement rules of @EXACT.md@: which node holds which trivia token.
--
-- Exact printing works whatever node holds a token; editing needs one
-- answer, because which node holds a comment decides whether deleting the
-- node deletes the comment. The split is fixed here, once, and used twice:
-- by the grammar as it builds the tree, and by 'normalise' on a document
-- that edits have left in some other shape.
--
-- /Rule 1: a node spans from its first syntax token to its last; an item
-- also holds the whitespace in front of its name, and runs on to the end of
-- its last line./ Every other token is a child of the innermost node whose
-- span contains it, so trivia between two sibling nodes belongs to their
-- parent. The two exceptions let an item be edited on its own: it knows its
-- indentation, and the trivia after it on its last line (the whitespace
-- after an empty value, a comment after a header or a closing brace) goes
-- with it, so an edit that fills an empty item or adds a line after it has
-- the line to itself. The newline is the parent's. Within a section, the header holds what lies between the
-- name and the body, and a layout body starts at the newline that ends the
-- header line.
--
-- /Rule 2: comment lines at the end of a layout block belong to the block./
-- After the last syntax token of a layout section body or a layout field
-- value, the comment lines indented further than the block's name extend
-- the block, innermost block first, longest run, blank lines claimed only
-- when a claimed comment line follows them. The block ends at its last
-- claimed comment; the newline after it is the parent's.
--
-- This module also holds the line-level view of a sequence of children that
-- the editing and style modules share.
module Latti.Fields.Placement
  ( -- * Rule 2
    claimTrivia
  , indentWidth

    -- * Placing trailing trivia
  , absorbTrailing
  , absorbAll
  , absorbInterior

    -- * Normalising
  , normalise

    -- * Gaps and lines
  , gapsAndNodes
  , joinGaps
  , Gap (..)
  , splitGap
  , joinGap
  , lineIndent
  , isBlankLine
  , hasNewline
  , isNewlineToken
  ) where

import Data.Text (Text)
import qualified Data.Text as T
import Latti.Fields.Bytes (countByte, elemByte, lengthBytes)
import Data.List (findIndex)
import Latti.Fields.Syntax

-------------------------------------------------------------------------------
-- Rule 2
-------------------------------------------------------------------------------

-- | Rule 2 on the trivia after a layout block's last syntax token, given the
-- indentation level the block's lines must reach (the width of its name's
-- indentation plus one): the tokens the block claims, and the rest.
--
-- The claim is the longest prefix that ends in a comment line indented to
-- the level, holds no comment line indented less, and reaches no other
-- token. A comment on the block's last line, before any newline, is claimed
-- along with the first claimed comment line, as are the blank lines on the
-- way. A comment line indented less than the level ends the claim; so does
-- a comment after a run of indentation holding a non-breaking space, which
-- the lexer does not read as a comment line.
claimTrivia :: Int -> [Token] -> ([Token], [Token])
claimTrivia level ts0 = splitAt (go 0 0 Mid ts0) ts0
  where
    -- committed: how many tokens are claimed so far; i: tokens seen.
    go :: Int -> Int -> LineState -> [Token] -> Int
    go _ committed _ [] = committed
    go i committed st (Token k text : rest) = case k of
      Newline -> go (i + 1) committed (AtStart 0 False) rest
      Space -> case st of
        AtStart _ _ -> go (i + 1) committed (AtStart (indentWidth text) (hasNbsp text)) rest
        Mid -> go (i + 1) committed Mid rest
      Comment -> case st of
        AtStart w nbsp
          | nbsp -> committed
          | w >= level -> go (i + 1) (i + 1) Mid rest
          | otherwise -> committed
        Mid -> go (i + 1) committed Mid rest
      _ -> committed

data LineState
  = -- | at a line start, after its indentation of the given width, which
    -- holds a non-breaking space or not
    AtStart !Int !Bool
  | Mid

hasNbsp :: Text -> Bool
hasNbsp = elemByte 0xC2

-- | The width of a run of indentation in characters, as the lexer measures
-- it: a non-breaking space counts as one, and so does a tab. Bytes that are
-- not indentation count one each.
indentWidth :: Text -> Int
indentWidth t = lengthBytes t - countByte 0xC2 t

-------------------------------------------------------------------------------
-- Absorbing trailing trivia
-------------------------------------------------------------------------------

-- | Give a run of trivia that follows an item to the item, as far as the
-- rules say it is the item's: the rest of its header line, for a layout
-- item with nothing under it; then, innermost block first, the comment lines
-- Rule 2 claims. What is left is the enclosing block's.
--
-- The grammar calls this once the trivia after an item has been lexed by
-- whatever follows, so that nothing is consumed out of turn and error
-- positions stay those of @Cabal-syntax@; 'normalise' calls it on the trivia
-- an edit left behind.
absorbTrailing :: Item Token -> [Token] -> (Item Token, [Token])
absorbTrailing item run = case absorb item run of
  Nothing -> (item, run)
  Just r -> r

-- | 'absorbTrailing', with 'Nothing' when the item takes nothing, so that
-- nothing is rebuilt in the common case.
absorb :: Item Token -> [Token] -> Maybe (Item Token, [Token])
absorb item run = case item of
  ItemField f@(FieldItem _ _ _ _ (LayoutValue ts)) ->
    let (sameLine, rest)
          | any ((== Line) . tokenKind) ts = ([], run)
          | otherwise = splitAtNewline run
        (claimed, leftover) = claimTrivia level rest
     in if null sameLine && null claimed
          then Nothing
          else Just (ItemField f {fieldItemValue = LayoutValue (ts ++ sameLine ++ claimed)}, leftover)
  ItemSection s@(SectionItem _ _ header (LayoutBody cs)) -> case splitLastNode cs of
    Nothing ->
      let (sameLine, rest) = splitAtNewline ([t | Trivia t <- cs] ++ run)
          (claimed, leftover) = claimTrivia level rest
       in if null sameLine && null claimed
            then Nothing
            else Just (ItemSection s {sectionItemHeader = header ++ sameLine, sectionItemBody = LayoutBody (map Trivia claimed)}, leftover)
    Just (before, lastItem, trailing) ->
      let (lastItem', leftover1, lastChanged) = case absorb lastItem (trailing ++ run) of
            Nothing -> (lastItem, trailing ++ run, False)
            Just (i, l) -> (i, l, True)
          (claimed, leftover) = claimTrivia level leftover1
       in if not lastChanged && null claimed
            then Nothing
            else Just (ItemSection s {sectionItemBody = LayoutBody (before ++ Node lastItem' : map Trivia claimed)}, leftover)
  -- A braced item runs to the end of its closing brace's line, if the line
  -- ends within the run; a run with no newline in it is in front of an
  -- enclosing brace, and is the enclosing block's.
  ItemField f@(FieldItem _ _ _ _ (BracedValue t br)) -> case sameLineOf run of
    Just (sameLine, leftover) -> Just (ItemField f {fieldItemValue = BracedValue t br {bracedAfter = bracedAfter br ++ sameLine}}, leftover)
    Nothing -> Nothing
  ItemSection s@(SectionItem _ _ _ (BracedBody br)) -> case sameLineOf run of
    Just (sameLine, leftover) -> Just (ItemSection s {sectionItemBody = BracedBody br {bracedAfter = bracedAfter br ++ sameLine}}, leftover)
    Nothing -> Nothing
  _ -> Nothing
  where
    level = indentWidth (itemIndent item) + 1
    sameLineOf r = case splitAtNewline r of
      (sameLine, rest@(_ : _)) | not (null sameLine) -> Just (sameLine, rest)
      _ -> Nothing

-- | The children before the last node, the last node, and the trivia after
-- it; 'Nothing' if there is no node.
splitLastNode :: [Child Token (Item Token)] -> Maybe ([Child Token (Item Token)], Item Token, [Token])
splitLastNode cs = case lastNodeIndex of
  Nothing -> Nothing
  Just k -> case splitAt k cs of
    (before, Node i : trailing) -> Just (before, i, [t | Trivia t <- trailing])
    _ -> Nothing
  where
    lastNodeIndex = go 0 Nothing cs
    go :: Int -> Maybe Int -> [Child Token (Item Token)] -> Maybe Int
    go _ found [] = found
    go i found (c : rest) = case c of
      Node _ -> go (i + 1) (Just i) rest
      Trivia _ -> go (i + 1) found rest

-- | Give every item in a sequence the trivia after it that is its, by
-- 'absorbTrailing'. 'absorbAll' includes the last item; 'absorbInterior'
-- leaves the trivia after the last item alone, for a sequence inside a
-- section, whose enclosing block hands that trivia down together with what
-- follows it. Absorbing in two steps is not the same as absorbing once:
-- a blank line left behind by the first step would cut a comment line from
-- the second step's claim.
absorbAll, absorbInterior :: [Child Token (Item Token)] -> [Child Token (Item Token)]
absorbAll = absorbChildren True
absorbInterior = absorbChildren False

absorbChildren :: Bool -> [Child Token (Item Token)] -> [Child Token (Item Token)]
absorbChildren final = go
  where
    go [] = []
    go (Trivia t : rest) = Trivia t : go rest
    go (Node i : rest)
      | not final, all isTriviaChild rest = Node i : rest
      | otherwise =
          let (run, rest') = span isTriviaChild rest
              (i', leftover) = absorbTrailing i [t | Trivia t <- run]
           in Node i' : map Trivia leftover ++ go rest'

-------------------------------------------------------------------------------
-- Normalising
-------------------------------------------------------------------------------

-- | Re-apply the rules to a whole document. The rendering does not change;
-- only which node holds which trivia does.
--
-- > render . normalise == render
-- > normalise . normalise == normalise
--
-- Every item is first loosened: the whitespace in front of its name becomes
-- its indentation, the trivia after its last syntax token goes back to the
-- sequence, and the same is done inside it. Then 'absorbAll' places that
-- trivia as the grammar would have.
normalise :: Document Token -> Document Token
normalise (Document cs) = Document (normaliseChildren cs)

normaliseChildren :: [Child Token (Item Token)] -> [Child Token (Item Token)]
normaliseChildren = absorbAll . go []
  where
    go acc [] = reverse acc
    go acc (Trivia t : rest) = go (Trivia t : acc) rest
    go acc (Node i : rest) =
      -- The whitespace directly in front of the name is the item's.
      let (acc', i0) = case acc of
            Trivia t : acc'' | tokenKind t == Space -> (acc'', setIndent (indentTokens i ++ [t]) i)
            _ -> (acc, i)
          (i', loose) = loosen i0
       in go (map Trivia (reverse loose) ++ Node i' : acc') rest

-- | An item with the trivia after its last syntax token taken out, and its
-- insides normalised.
loosen :: Item Token -> (Item Token, [Token])
loosen item = case item of
  ItemField f -> case fieldItemValue f of
    LayoutValue ts -> let (inside, trailing) = spanEndTrivia ts in (ItemField f {fieldItemValue = LayoutValue inside}, trailing)
    InlineValue ts -> let (inside, trailing) = spanEndTrivia ts in (ItemField f {fieldItemValue = InlineValue inside}, trailing)
    BracedValue t br -> (ItemField f {fieldItemValue = BracedValue t br {bracedAfter = []}}, bracedAfter br)
  ItemSection s -> case sectionItemBody s of
    BracedBody (Braced open cs close after) ->
      (ItemSection s {sectionItemBody = BracedBody (Braced open (normaliseChildren cs) close [])}, after)
    LayoutBody cs ->
      let (hdr, hdrTrailing) = spanEndTrivia (sectionItemHeader s)
          cs' = normaliseChildren' cs
          (leadingT, rest) = span isTriviaChild cs'
          (middle, trailingC) = spanEndTriviaChildren rest
          leading = [t | Trivia t <- leadingT]
       in if null middle
            then (ItemSection s {sectionItemHeader = hdr, sectionItemBody = LayoutBody []}, hdrTrailing ++ leading)
            else
              -- The header runs to the end of its line.
              let (sameLine, afterLine) = splitAtNewline (hdrTrailing ++ leading)
               in ( ItemSection s {sectionItemHeader = hdr ++ sameLine, sectionItemBody = LayoutBody (map Trivia afterLine ++ middle)}
                  , [t | Trivia t <- trailingC]
                  )
  where
    -- Inside a body, the trailing trivia of the last item is left loose for
    -- the enclosing absorb to hand back down.
    normaliseChildren' = absorbInterior . go []
      where
        go acc [] = reverse acc
        go acc (Trivia t : rest) = go (Trivia t : acc) rest
        go acc (Node i : rest) =
          let (acc', i0) = case acc of
                Trivia t : acc'' | tokenKind t == Space -> (acc'', setIndent (indentTokens i ++ [t]) i)
                _ -> (acc, i)
              (i', loose) = loosen i0
           in go (map Trivia (reverse loose) ++ Node i' : acc') rest

indentTokens :: Item Token -> [Token]
indentTokens (ItemField f) = fieldItemIndent f
indentTokens (ItemSection s) = sectionItemIndent s

setIndent :: [Token] -> Item Token -> Item Token
setIndent ind (ItemField f) = ItemField f {fieldItemIndent = mergeSpaces ind}
setIndent ind (ItemSection s) = ItemSection s {sectionItemIndent = mergeSpaces ind}

-- | Adjacent spaces are one token.
mergeSpaces :: [Token] -> [Token]
mergeSpaces ts = case ts of
  [] -> []
  _ -> [Token Space (T.concat (map tokenText ts))]

isTriviaChild :: Child tok a -> Bool
isTriviaChild Trivia {} = True
isTriviaChild Node {} = False

-- | Split a token list after its last syntax token.
spanEndTrivia :: [Token] -> ([Token], [Token])
spanEndTrivia ts = case findIndex (not . isTrivia . tokenKind) (reverse ts) of
  Nothing -> ([], ts)
  Just k -> splitAt (length ts - k) ts

-- | Split children after the last node.
spanEndTriviaChildren :: [Child tok a] -> ([Child tok a], [Child tok a])
spanEndTriviaChildren cs = case findIndex (not . isTriviaChild) (reverse cs) of
  Nothing -> ([], cs)
  Just k -> splitAt (length cs - k) cs

-- | Split a token list before its first newline.
splitAtNewline :: [Token] -> ([Token], [Token])
splitAtNewline = break isNewlineToken

-------------------------------------------------------------------------------
-- Gaps and lines
-------------------------------------------------------------------------------

-- | A sequence of children as the trivia between its nodes: one gap more
-- than there are nodes.
gapsAndNodes :: [Child tok a] -> ([[tok]], [a])
gapsAndNodes = go []
  where
    go acc [] = ([reverse acc], [])
    go acc (Trivia t : rest) = go (t : acc) rest
    go acc (Node a : rest) = let (gs, as) = go [] rest in (reverse acc : gs, a : as)

-- | The inverse of 'gapsAndNodes'.
joinGaps :: [[tok]] -> [a] -> [Child tok a]
joinGaps (g : gs) (a : as) = map Trivia g ++ Node a : joinGaps gs as
joinGaps gs [] = concatMap (map Trivia) gs
joinGaps [] as = map Node as

-- | A gap seen as lines: the rest of the line the gap starts on, then the
-- whole lines that follow, each beginning with its newline, then the
-- partial line that ends the gap, if something follows the gap on that
-- line: the newline in front of an item, the newline and indentation in
-- front of a field line or a closing brace, or whatever ends the file.
--
-- A gap at the start of a document starts a line rather than ending one, so
-- its first line is given a newline that is not there ('gapVirtual'), which
-- 'joinGap' leaves out again. That keeps every line newline-led, so that an
-- edit that moves the first line down turns the virtual newline into a real
-- one, and one that moves another line up drops its newline.
data Gap = Gap
  { gapTail :: [Token]
  , gapWhole :: [[Token]]
  , gapPartial :: Maybe [Token]
  , gapVirtual :: Bool
  }
  deriving (Eq, Show)

-- | Split a gap into lines: whether it starts a line (the start of a
-- document), whether something follows it on its last line, and its tokens.
-- A byte-order mark is the tail of a line of its own.
splitGap :: Bool -> Bool -> [Token] -> Gap
splitGap startsLine hasPartial ts = Gap tl whole partial virtual
  where
    (tl, rest, virtual) = case ts of
      Token Bom _ : _ -> let (t, r) = break isNewlineToken ts in (t, if null r && startsLine then [virtualNewline] else r, null r && startsLine)
      _
        | startsLine -> ([], virtualNewline : ts, True)
        | otherwise -> let (t, r) = break isNewlineToken ts in (t, r, False)
    ls = linesOf rest
    (whole, partial)
      | hasPartial, not (null ls) = (init ls, Just (last ls))
      | otherwise = (ls, Nothing)
    -- Each line starts with its newline.
    linesOf [] = []
    linesOf (t : more) = let (l, more') = break isNewlineToken more in (t : l) : linesOf more'

virtualNewline :: Token
virtualNewline = Token Newline (T.singleton '\n')

joinGap :: Gap -> [Token]
joinGap (Gap tl whole partial virtual) = tl ++ dropVirtual (concat whole ++ maybe [] id partial)
  where
    dropVirtual (t : rest) | virtual, isNewlineToken t = rest
    dropVirtual ts = ts

-- | The indentation a line ends in: its space token, if it has one after
-- its newline, else nothing.
lineIndent :: [Token] -> Maybe Token
lineIndent l = case dropWhile isNewlineToken l of
  [t] | tokenKind t == Space -> Just t
  _ -> Nothing

-- | A whole line holding only whitespace.
isBlankLine :: [Token] -> Bool
isBlankLine l = case l of
  t : rest | isNewlineToken t -> all ((== Space) . tokenKind) rest
  _ -> False

hasNewline :: [Token] -> Bool
hasNewline = any isNewlineToken

isNewlineToken :: Token -> Bool
isNewlineToken t = tokenKind t == Newline
