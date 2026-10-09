{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}

-- | The editing laws of @latti-parsing/EXACT.md@ §12, run on every container
-- of a file:
--
-- * insert a field and a section; check that deleting them again gives back
--   the original (law 5), that the result renders and parses back to what
--   was built ('checkedRender', law 3), and that the new item is indented and
--   aligned like its siblings;
-- * insert and delete a value line in every field, the same way;
-- * delete every item, one at a time, and require 'checkedRender' to succeed.
module Edits (editViolations, EditStats (..), noStats, addStats) where

import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Latti.Fields.Exact.Edit
import qualified Latti.Fields.Exact.Optics as L
import Latti.Fields.Exact.Parse (parseDocument)
import Latti.Fields.Exact.Style
import Latti.Fields.Exact.Syntax
import Latti.Fields.Exact.Trivia (indentWidth)

-- | How many edits were checked, and how many could not be expressed.
data EditStats = EditStats {statChecked :: !Int, statNoLayout :: !Int}

noStats :: EditStats
noStats = EditStats 0 0

addStats :: EditStats -> EditStats -> EditStats
addStats (EditStats a b) (EditStats c d) = EditStats (a + c) (b + d)

testName :: B.ByteString
testName = "x-latti-test"

-- | Every law an edit of the file breaks, and how many edits were tried.
editViolations :: B.ByteString -> ([String], EditStats)
editViolations input = case parseDocument input of
  Left _ -> ([], noStats)
  Right doc -> foldr combine ([], noStats) (map (checkContainer doc) [0 .. countSections doc])
  where
    combine (a, s) (b, t) = (a ++ b, addStats s t)

checkContainer :: Document Token -> Int -> ([String], EditStats)
checkContainer doc i =
  foldr combine ([], noStats) $
    [ insertion "field" (NewField testName ["a"]) AfterFields
    , insertion "section" (NewSection testName [NewArg ArgName "t"] [NewField "a" ["b"]]) Last
    ]
      ++ map lineEdits [0 .. fieldCount - 1]
      ++ map deletion [0 .. itemCount - 1]
  where
    style = inferStyle doc
    combine (a, s) (b, t) = (a ++ b, addStats s t)
    here = "container " ++ show i ++ ": "
    containerItems = maybe [] id (query i (L.toListOf L.items) doc)
    itemCount = length containerItems
    fieldCount = length [() | ItemField _ <- containerItems]

    insertion what new placement = case at i (insertItem style placement new) doc of
      Left (NoLayout _) -> ([], EditStats 1 1)
      Left e -> ([here ++ "insert " ++ what ++ ": " ++ show e], EditStats 1 0)
      Right doc1 ->
        ( concat
            [ law3 ("insert " ++ what) doc1
            , [ here ++ "insert " ++ what ++ ", then delete: not the original (law 5)"
              | (normalise <$> at i (Right . deleteItems ((== testName) . itemName)) doc1) /= (Right (normalise doc) :: Either EditError (Document Token))
              ]
            , styleOf what doc1
            ]
        , EditStats 1 0
        )

    -- The new item starts its line, is indented like a sibling that starts
    -- its line, and is aligned to the column its siblings align to.
    styleOf what doc1 =
      case query i (L.toListOf L.items) (normalise doc1) of
        Just is ->
          let starts = itemsAtLineStart' doc1
              siblings = [itemIndentOf x | (True, x) <- zip starts is, itemName x /= testName]
              new = [x | x <- is, itemName x == testName]
           in concat
                [ [ here ++ "insert " ++ what ++ ": indented " ++ show (itemIndentOf x) ++ ", siblings " ++ show siblings
                  | x <- new
                  , not (null siblings)
                  , itemIndentOf x `notElem` siblings
                  ]
                , [ here ++ "insert " ++ what ++ ": value at column " ++ show (fst <$> valueColumn f) ++ ", siblings align to " ++ show col
                  | ItemField f <- new
                  , Just col <- [localAlign (local doc)]
                  , Just (c, _) <- [valueColumn f]
                  , c /= col
                  , c /= nameEnd f + 1
                  ]
                ]
        Nothing -> []
      where
        itemsAtLineStart' d = maybe [] id (query i itemsAtLineStart d)
        local d = maybe (Local "" Nothing Nothing) id (query i (inferLocal style Nothing 0) d)
        nameEnd f = indentWidth (tokenIndent (fieldItemName f)) + indentWidth (tokenText (fieldItemName f)) + 1

    lineEdits j = case at i (\c -> snd (runCounter (L.fields (onNth j (insertValueLine style maxBound testName)) c) 0)) doc of
      Left (NoLayout _) -> ([], EditStats 1 1)
      Left e -> ([here ++ "insert line in field " ++ show j ++ ": " ++ show e], EditStats 1 0)
      Right doc1 ->
        ( concat
            [ law3 ("insert line in field " ++ show j) doc1
            , [ here ++ "insert line in field " ++ show j ++ ", then delete: not the original (law 5)"
              | not (consumesPadding j)
              , normalise (either (const doc1) id (at i (Right . L.over L.fields (deleteValueLines (== testName))) doc1)) /= normalise doc
              ]
            ]
        , EditStats 1 0
        )

    -- The one stated exception to law 5 (EXACT.md §12): an empty value with
    -- whitespace after its colon gives that whitespace to the first line
    -- inserted, and deleting the line does not put it back.
    consumesPadding j = case drop j [f | ItemField f <- containerItems] of
      FieldItem _ colon value : _ ->
        null (valueTokens value) && B.any (\w -> w == 0x20 || w == 0x09 || w == 0xC2) (B.takeWhile (\w -> w /= 0x0A && w /= 0x0D) (tokenTrailing colon))
      [] -> False

    deletion j = case at i (\c -> Right (deleteNth j c)) doc :: Either EditError (Document Token) of
      Right doc1 -> (law3 ("delete item " ++ show j) doc1, EditStats 1 0)
      Left e -> ([here ++ "delete item " ++ show j ++ ": " ++ show e], EditStats 1 0)

    law3 what doc1 = case checkedRender doc1 of
      Left e -> [here ++ what ++ ": " ++ show e ++ "\n" ++ indent (render doc1)]
      Right bytes
        | parseDocument bytes /= Right (normalise doc1) -> [here ++ what ++ ": parse . render /= normalise (law 3)"]
        | otherwise -> []
    indent = unlines . map ("    | " ++) . lines . B8.unpack

-- | Read something off the container with the given number, by passing it
-- out through 'at''s 'Left'.
query :: Int -> (forall c. L.Container c => c Token -> r) -> Document Token -> Maybe r
query i f doc = either Just (const Nothing) (at i (Left . f) doc)

-- | Apply an edit to the container with the given number: 0 is the
-- document, and its sections follow in pre-order.
at :: Int -> (forall c. L.Container c => c Token -> Either e (c Token)) -> Document Token -> Either e (Document Token)
at 0 f doc = f doc
at target f doc = snd (runCounter (L.items (step f) doc) 1)
  where
    step :: (forall c. L.Container c => c Token -> Either e (c Token)) -> Item Token -> Counter e (Item Token)
    step g (ItemSection s) = Counter $ \n ->
      if n == target
        then (n + 1 + countSections s, ItemSection <$> g s)
        else
          let (n', r) = runCounter (L.items (step g) s) (n + 1)
           in (n', ItemSection <$> r)
    step _ x = pure x

-- | Number the foci of a traversal in pre-order while it runs.
newtype Counter e a = Counter {runCounter :: Int -> (Int, Either e a)}

instance Functor (Counter e) where
  fmap g (Counter m) = Counter $ \n -> fmap (fmap g) (m n)

instance Applicative (Counter e) where
  pure a = Counter $ \n -> (n, Right a)
  Counter mf <*> Counter ma = Counter $ \n ->
    let (n1, f) = mf n
        (n2, a) = ma n1
     in (n2, f <*> a)

countSections :: L.Container c => c Token -> Int
countSections c = sum [1 + countSections s | ItemSection s <- L.toListOf L.items c]

-- | Apply an edit to the nth focus of a traversal only.
onNth :: Int -> (a -> Either e a) -> a -> Counter e a
onNth j f x = Counter $ \n -> (n + 1, if n == j then f x else Right x)

-- | Delete the item with the given index, and nothing else: items can be
-- equal, so it is renamed to a marker first and deleted by name.
deleteNth :: L.Container c => Int -> c Token -> c Token
deleteNth j c = deleteItems ((== marker) . itemName) marked
  where
    marker = "x-latti-deleted"
    marked = either (const c) id (snd (runCounter (L.items (onNth j (Right . L.set (L.itemNameToken . L.text) marker)) c) 0))

itemIndentOf :: Item Token -> B.ByteString
itemIndentOf (ItemField f) = tokenIndent (fieldItemName f)
itemIndentOf (ItemSection s) = tokenIndent (sectionItemName s)
