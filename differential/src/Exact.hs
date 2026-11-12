-- | The laws of @latti-parsing/EXACT.md@ §12 that hold for any input, the
-- token invariants of its §5, and the cursor laws of its §15. None of them
-- needs the reference: they compare 'parseDocument' with @latti-parsing@'s
-- own 'readFields'.
module Exact (exactViolations) where

import qualified Data.ByteString as B
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import Data.Word (Word8)
import Data.Foldable (toList)
import Data.Functor (void)
import Latti.Fields.Cursor
import Latti.Fields.Edit (normalise)
import qualified Latti.Fields.Optics as L
import qualified Latti.Fields.Parser as New
import Latti.Fields.Syntax

-- | Every law the input breaks, described; empty if it breaks none.
--
-- * Law 1, round trip: rendering the parsed document gives the input back.
-- * Law 2, same parser: 'readFields' is a projection of 'parseDocument', so
--   it cannot disagree; what is checked is that 'documentFields' agrees with
--   the positioned projection.
-- * Law 4: 'normalise' is the identity on what 'parseDocument' returns.
-- * The token invariants, and that the tree's shape places every token
--   where the placement rules say.
-- * Laws 7, 8 and 9 of §15, on every item: zipping a cursor up, after any
--   move, gives the document back; a child-axis path agrees with its
--   traversal; the offset of every item finds it again, and its extent
--   slices its bytes out of the input.
exactViolations :: T.Text -> [String]
exactViolations input = case (New.readFields input, New.parseDocument input) of
  (Left e, Left e')
    | e == e' -> []
    | otherwise -> ["errors differ: " ++ show e ++ " / " ++ show e']
  (Left _, Right _) -> ["parseDocument accepts what readFields rejects"]
  (Right _, Left e) -> ["parseDocument rejects what readFields accepts: " ++ show e]
  (Right fs, Right d) ->
    concat
      [ ["round trip: " ++ show (render d) | render d /= input]
      , ["fields differ: " ++ show (documentFields d) | documentFields d /= map void fs]
      , ["normalise changes a parsed document" | normalise d /= d]
      , tokenInvariants d
      , shapeInvariants d
      , cursorLaws (T.encodeUtf8 input) d
      ]

-- | Laws 7, 8 and 9 of @EXACT.md@ §15.
cursorLaws :: B.ByteString -> Document Token -> [String]
cursorLaws bs d =
  concat
    [ ["law 7: zipping up cursor " ++ show (indexPath c) ++ " is not the identity" | c <- cursors, fromCursor c /= d]
    , ["law 7: a move from cursor " ++ show (indexPath c) ++ " changes the document" | c <- cursors, m <- moves c, fromCursor m /= d]
    , ["law 8: path " ++ showPath p ++ " disagrees with its traversal" | p <- lawfulPaths, not (agrees p)]
    , ["law 9: cursorAt (offset) misses cursor " ++ show (indexPath c) | c <- cursors, cursorAt (offset c) d /= Just c]
    , ["law 9: the extent of cursor " ++ show (indexPath c) ++ " does not slice its bytes" | c <- cursors, let (a, b) = extent c, B.take (b - a) (B.drop a bs) /= T.encodeUtf8 (renderTokens (focus c))]
    ]
  where
    cursors = select (Path [Step Descendant AnyItem []]) d
    moves c = concatMap ($ c) [parent, child, followingSibling, precedingSibling, ancestor, descendant]
    agrees p = case traversal p of
      Just t -> map focus (select p d) == L.toListOf t d
      Nothing -> False
    -- Child-axis paths: the shapes, and every name in the file.
    lawfulPaths =
      [ Path [Step Child AnyItem []]
      , Path [Step Child AnySection [], Step Child AnyField []]
      , Path [Step Child AnySection [At 0], Step Child AnyItem [AtLast]]
      ]
        ++ [Path [Step Child AnySection [Has (Path [Step Child (Named n) []])], Step Child (Named n) []] | n <- names]
        ++ [Path [Step Child (Named n) [At 1]] | n <- names]
    names = dedupe (map itemName (L.universe d))
    dedupe (x : xs) = x : dedupe (filter (/= x) xs)
    dedupe [] = []

tokenInvariants :: Document Token -> [String]
tokenInvariants d = concat (zipWith check [0 :: Int ..] tokens) ++ adjacency
  where
    tokens = toList d
    check i t@(Token k text) =
      let x = T.encodeUtf8 text in
      map (\m -> "token " ++ show i ++ " " ++ show t ++ ": " ++ m) $
        concat
          [ ["empty" | B.null x]
          , ["not UTF-8: cut inside a character" | not (B.isValidUtf8 x)]
          , ["newline in text" | k /= Newline, B.any isNewlineByte x]
          , ["not a newline" | k == Newline, x `notElem` map B.pack [[0x0A], [0x0D, 0x0A], [0x0D]]]
          , ["not whitespace" | k == Space, not (allSpace x)]
          , ["not a comment" | k == Comment, not (B.pack [0x2D, 0x2D] `B.isPrefixOf` x)]
          , ["not the byte-order mark" | k == Bom, x /= B.pack [0xEF, 0xBB, 0xBF]]
          , ["byte-order mark not first" | k == Bom, i /= 0]
          ]
    adjacency = ["adjacent spaces at token " ++ show i | (i, (a, b)) <- zip [0 :: Int ..] (zip tokens (drop 1 tokens)), tokenKind a == Space, tokenKind b == Space]

-- | Every slot holds the kinds it is meant to: names where names go, lines
-- in values, arguments and trivia in headers, trivia only among children.
shapeInvariants :: Document Token -> [String]
shapeInvariants (Document cs) = concatMap kid cs
  where
    kid (Trivia t) = ["syntax token among children: " ++ show t | not (isTrivia (tokenKind t))]
    kid (Node i) = item i
    item (ItemField (FieldItem ind name bc colon value)) =
      concat
        [ indent ind
        , ["field name is " ++ show name | tokenKind name /= Name]
        , ["before the colon: " ++ show t | t <- bc, tokenKind t /= Space]
        , ["colon is " ++ show colon | tokenKind colon /= Colon]
        , case value of
            LayoutValue ts -> lines' ts
            BracedValue t (Braced open ts close after) -> trivia t ++ brace OpenBrace open ++ lines' ts ++ brace CloseBrace close ++ trivia after
            InlineValue ts -> lines' ts ++ ["inline value with several lines" | length (filter ((== Line) . tokenKind) ts) > 1]
        ]
    item (ItemSection (SectionItem ind name header body)) =
      concat
        [ indent ind
        , ["section name is " ++ show name | tokenKind name /= Name]
        , ["in a header: " ++ show t | t <- header, not (argKind (tokenKind t) || isTrivia (tokenKind t))]
        , case body of
            LayoutBody cs' -> concatMap kid cs'
            BracedBody (Braced open cs' close after) -> brace OpenBrace open ++ concatMap kid cs' ++ brace CloseBrace close ++ trivia after
        ]
    lines' ts = ["in a value: " ++ show t | t <- ts, tokenKind t /= Line, not (isTrivia (tokenKind t))]
    indent ts = ["indentation is " ++ show ts | not (all ((== Space) . tokenKind) ts) || length ts > 1]
    trivia ts = ["expected trivia: " ++ show t | t <- ts, not (isTrivia (tokenKind t))]
    brace k t = ["expected " ++ show k ++ ": " ++ show t | tokenKind t /= k]

isNewlineByte :: Word8 -> Bool
isNewlineByte w = w == 0x0A || w == 0x0D

allSpace :: B.ByteString -> Bool
allSpace bs = go 0
  where
    go i
      | i >= B.length bs = True
      | B.index bs i == 0x20 || B.index bs i == 0x09 = go (i + 1)
      | i + 1 < B.length bs, B.index bs i == 0xC2, B.index bs (i + 1) == 0xA0 = go (i + 2)
      | otherwise = False
