{-# LANGUAGE MultiWayIf #-}

-- |
-- Module      :  Latti.Fields.Exact.Ownership
-- License     :  BSD3
--
-- The ownership rules of @EXACT.md@ §4: which token owns which trivia.
--
-- Exact printing works with any split of the trivia between neighbouring
-- tokens; editing does not, because which token owns a comment decides
-- whether deleting an item deletes the comment. The split is fixed here, once,
-- and used twice: by 'Latti.Fields.Exact.Parse.parseDocument' on the gaps
-- between the tokens the parser found, and by
-- 'Latti.Fields.Exact.Edit.normalise' on a document flattened back to tokens
-- and gaps.
--
-- The three rules:
--
-- 1. /Split at the end of the line./ Of the gap between two consecutive
--    tokens, the first owns everything up to and including the first newline
--    (all of it, if there is none) as trailing trivia, and the second owns the
--    rest as leading trivia.
--
-- 2. /Comments at the end of a block belong to the block./ Comment lines after
--    the last line of a layout section or a layout field value, indented
--    further than the section's or the field's name, belong to the zero-width
--    token that ends it. When several blocks end at the same point the
--    innermost claims first. Blank lines are claimed only when a claimed
--    comment line follows them.
--
-- 3. /What's left at the end of the file goes to the end-of-file token./
module Latti.Fields.Exact.Ownership
  ( -- * Roles
    Role (..)
  , withRoles

    -- * The rules
  , assign

    -- * Re-splitting a document
  , resplit
  , refill
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import Data.Foldable (toList)
import Data.Traversable (mapAccumL)
import Latti.Fields.Exact.Syntax
import Latti.Fields.Exact.Trivia (breakNewline, hasNewline, indentWidth, lastLine, spanHorizontal, splitLines)

-------------------------------------------------------------------------------
-- Roles
-------------------------------------------------------------------------------

-- | What a token is to the ownership rules.
data Role
  = -- | an ordinary token
    Plain
  | -- | the name of a layout item: a field with a layout value or a section
    -- with a layout body. Its indentation is what Rule 2 compares against.
    Opener
  | -- | the zero-width token that ends the value or the body of the most
    -- recent 'Opener' not yet closed
    Closer
  deriving (Eq, Show)

-- | Tag every token with its role. The result has the same shape, so
-- 'toList' gives the roles in source order.
withRoles :: Document a -> Document (Role, a)
withRoles (Document bom block) =
  Document (fmap ((,) Plain) bom) (blockWith Plain block)
  where
    blockWith endRole (Block items end) = Block (map item items) (endRole, end)

    item (ItemField (FieldItem name colon value)) =
      ItemField (FieldItem (opener value name) (Plain, colon) (valueWith value))
      where
        opener LayoutValue {} = (,) Opener
        opener _ = (,) Plain
    item (ItemSection (SectionItem name args body)) =
      ItemSection (SectionItem (opener body name) (map (fmap ((,) Plain)) args) (bodyWith body))
      where
        opener LayoutBody {} = (,) Opener
        opener BracedBody {} = (,) Plain

    valueWith (LayoutValue ls) = LayoutValue (linesWith Closer ls)
    valueWith (BracedValue open ls) = BracedValue (Plain, open) (linesWith Plain ls)
    valueWith (InlineValue l) = InlineValue (fmap ((,) Plain) l)

    linesWith endRole (Lines ts end) = Lines (map ((,) Plain) ts) (endRole, end)

    bodyWith (LayoutBody b) = LayoutBody (blockWith Closer b)
    bodyWith (BracedBody open b) = BracedBody (Plain, open) (blockWith Plain b)

-------------------------------------------------------------------------------
-- The rules
-------------------------------------------------------------------------------

-- | Apply the rules to a sequence of tokens in source order: each one's role,
-- the trivia directly before it, and its text. The last argument is any
-- trivia after the last token. The result has one token per input, and its
-- rendering is the concatenation of the input.
--
-- A 'Closer' with non-empty text is not zero-width, so it cannot be given
-- trivia the way Rule 2 says; it is treated like any other token, and still
-- closes its block.
assign :: [(Role, ByteString, ByteString)] -> ByteString -> [Token]
assign entries0 final = go Nothing [] 0 [] entries0
  where
    -- prev: the last token that is not zero-width, with its leading trivia;
    -- it still waits for its trailing trivia.
    -- stack: the indentation of every open 'Opener', innermost first.
    -- pending: how many zero-width closers since prev.
    -- gap: the trivia since prev, most recent first.
    go
      :: Maybe (ByteString, ByteString)
      -> [Int]
      -> Int
      -> [ByteString]
      -> [(Role, ByteString, ByteString)]
      -> [Token]
    go prev stack pending gap entries = case entries of
      (Closer, before, text) : rest
        | B.null text -> go prev stack (pending + 1) (before : gap) rest
      (role, before, text) : rest ->
        let (trail, after) = splitGap prev (B.concat (reverse (before : gap)))
            (claims, leading, stack') = claimAll pending stack after
            stack'' = case role of
              Plain -> stack'
              Opener -> indentWidth (snd (lastLine leading)) : stack'
              Closer -> drop 1 stack'
         in flush prev trail
              ++ map zeroWidth claims
              ++ go (Just (leading, text)) stack'' 0 [] rest
      [] ->
        -- Nothing follows to take the rest, so it all stays with prev. For a
        -- document that does not happen: end of file comes last.
        flush prev (B.concat (reverse (final : gap)))
          ++ replicate pending (zeroWidth B.empty)

    flush prev trail = [Token l t trail | Just (l, t) <- [prev]]

-- | Rule 1. With no token before the gap, all of it is leading trivia.
splitGap :: Maybe a -> ByteString -> (ByteString, ByteString)
splitGap Nothing gap = (B.empty, gap)
splitGap (Just _) gap = case splitLines gap of
  l : _ | hasNewline l -> B.splitAt (B.length l) gap
  _ -> (gap, B.empty)

-- | Rule 2, for @n@ blocks ending at the same point, innermost first: each
-- takes its run of lines from the front of what is left, and the rest is the
-- next token's.
claimAll :: Int -> [Int] -> ByteString -> ([ByteString], ByteString, [Int])
claimAll n stack0 bs0 = go n stack0 bs0
  where
    go 0 stack bs = ([], bs, stack)
    go k stack bs = case stack of
      [] -> let (cs, r, s) = go (k - 1) [] bs in (B.empty : cs, r, s)
      indent : stack' ->
        let (c, bs') = claimRun indent bs
            (cs, r, s) = go (k - 1) stack' bs'
         in (c : cs, r, s)

-- | The longest run of whole lines at the front that ends in a comment line,
-- and holds only comment lines indented further than @n@ and blank lines.
claimRun :: Int -> ByteString -> (ByteString, ByteString)
claimRun n bs = B.splitAt (go 0 0 (splitLines whole)) bs
  where
    (whole, _) = lastLine bs
    go :: Int -> Int -> [ByteString] -> Int
    go _ committed [] = committed
    go off committed (l : ls) =
      let off' = off + B.length l
          (indent, rest) = spanHorizontal l
          (body, _) = breakNewline rest
       in if
            | B.null body -> go off' committed ls
            | B.pack [0x2D, 0x2D] `B.isPrefixOf` body, indentWidth indent > n -> go off' off' ls
            | otherwise -> committed

-------------------------------------------------------------------------------
-- Re-splitting a document
-------------------------------------------------------------------------------

-- | Re-apply the rules to a whole document. The rendering does not change.
resplit :: Document Token -> Document Token
resplit doc = refill doc (assign entries final)
  where
    tagged = toList (withRoles doc)
    (final, entries) = mapAccumL step B.empty tagged
    step prevTrailing (role, Token l t r) = (r, (role, prevTrailing <> l, t))

-- | Put new tokens into a document's shape, in source order. There must be at
-- least as many as the document has tokens.
refill :: Traversable t => t a -> [b] -> t b
refill shape new = snd (mapAccumL step new shape)
  where
    step (b : bs) _ = (bs, b)
    step [] _ = error "Latti.Fields.Exact.Ownership.refill: too few tokens"
