{-# LANGUAGE RankNTypes #-}

-- |
-- Module      :  Latti.Fields.Cursor
-- License     :  BSD3
--
-- A cursor into a 'Document': one item in focus, and everything around it.
-- See @EXACT.md@ §15.
--
-- The traversals of "Latti.Fields.Optics" edit every match at once, and the
-- edits of "Latti.Fields.Edit" take a container. A cursor is for what falls
-- between them: one of several items with the same name, an edit relative to
-- a position, keeping hold of an item an edit produced, and the byte offset
-- of an item, which the tree does not store because an edit would make it
-- stale.
--
-- A cursor is a zipper. 'fromCursor' after any number of moves gives back
-- the document the cursor was made from, edits included.
--
-- /Paths./ The fields format is, if you squint, XML without mixed content:
-- items with names that repeat, sections holding items, one document order.
-- A 'Path' is a sequence of steps in the manner of XPath: each step is an
-- axis, a test and predicates, and yields the items it reaches in document
-- order without duplicates. A path that uses only the 'Child' axis is also a
-- traversal ('traversal'), and
-- @L.sectionsNamed "library" [] . L.fieldsNamed "build-depends"@ is
-- @/library/build-depends@. Positions are zero-based and always count in
-- document order, so on a backward axis @At 0@ is the first in the file and
-- 'AtLast' the nearest to the focus.
--
-- /Editing./ The edits here delegate to the container edits of
-- "Latti.Fields.Edit", so the whitespace rules have one implementation. A
-- cursor holds the whole rest of the tree as its context, so after an edit
-- through one cursor every other cursor from the same 'select' is stale:
-- re-select after each edit.
module Latti.Fields.Cursor
  ( -- * Cursors
    Cursor
  , toCursor
  , fromCursor
  , focus
  , indexPath

    -- * Moves
  , up
  , down
  , left
  , right

    -- * Axes
    -- | Each yields its items in document order.
  , self
  , parent
  , ancestor
  , child
  , descendant
  , followingSibling
  , precedingSibling

    -- * Offsets
  , offset
  , extent
  , cursorAt

    -- * Paths
  , Path (..)
  , Step (..)
  , Axis (..)
  , Test (..)
  , Pred (..)
  , select
  , selectFrom
  , showPath
  , traversal

    -- * Editing through a cursor
  , insertBefore
  , insertAfter
  , insertFirst
  , insertLast
  , delete
  , modify
  , modifyM
  , modifyField
  , modifySection
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.Foldable (toList)
import Data.List (intercalate, sortOn)
import Data.Maybe (fromMaybe, maybeToList)
import Latti.Fields.Edit (EditError (..), NewItem, Placement (AtIndex), deleteItemAt, insertItem)
import qualified Latti.Fields.Edit as E
import Latti.Fields.Field (FieldName, SectionArg (..), getName, mkName)
import Latti.Fields.Optics (Container (..), blockOf, items, set)
import Latti.Fields.Style (Style)
import Latti.Fields.Syntax

-------------------------------------------------------------------------------
-- Cursors
-------------------------------------------------------------------------------

type Children = [Child Token (Item Token)]

-- | An item, and everything around it: its siblings on either side, and the
-- section that holds them, with its own surroundings, up to the document.
data Cursor = Cursor
  { cursorFocus :: Item Token
  , cursorLefts :: Children
  -- ^ the children before the focus, nearest first
  , cursorRights :: Children
  -- ^ the children after the focus, nearest first
  , cursorFrame :: Maybe Frame
  -- ^ the enclosing section; 'Nothing' at the top level
  }
  deriving (Eq, Show)

-- | The section that holds the focus, with its children taken out, and its
-- own place among its siblings.
data Frame = Frame
  { frameSection :: SectionItem Token
  -- ^ with an empty block
  , frameLefts :: Children
  , frameRights :: Children
  , frameFrame :: Maybe Frame
  }
  deriving (Eq, Show)

-- | The first item of a document, if it has one.
toCursor :: Document Token -> Maybe Cursor
toCursor (Document cs) = focusNth 0 cs Nothing

-- | The document the cursor is in, edits included.
fromCursor :: Cursor -> Document Token
fromCursor c = case up c of
  Just p -> fromCursor p
  Nothing -> Document (levelChildren c)

-- | The item in focus.
focus :: Cursor -> Item Token
focus = cursorFocus

-- | The focus's place as indices from the root: the index of each enclosing
-- section among its container's items, then the focus's own. Lexicographic
-- order on paths is document order.
indexPath :: Cursor -> [Int]
indexPath c = reverse (nodeCount (cursorLefts c) : maybe [] framePath (cursorFrame c))
  where
    framePath fr = nodeCount (frameLefts fr) : maybe [] framePath (frameFrame fr)

nodeCount :: Children -> Int
nodeCount cs = length [() | Node _ <- cs]

-- | The children of the focus's level, in order.
levelChildren :: Cursor -> Children
levelChildren c = reverse (cursorLefts c) ++ Node (cursorFocus c) : cursorRights c

-- | Focus the item with the given index among some children, in a frame.
focusNth :: Int -> Children -> Maybe Frame -> Maybe Cursor
focusNth k0 cs0 fr = go [] k0 cs0
  where
    go _ _ [] = Nothing
    go acc k (Trivia t : rest) = go (Trivia t : acc) k rest
    go acc k (Node i : rest)
      | k <= 0 = Just (Cursor i acc rest fr)
      | otherwise = go (Node i : acc) (k - 1) rest

-- | Cursors at every item among some children, in order, in a frame.
siblingsOf :: Children -> Maybe Frame -> [Cursor]
siblingsOf cs fr = maybe [] (\c -> c : iterateMaybe right c) (focusNth 0 cs fr)

iterateMaybe :: (a -> Maybe a) -> a -> [a]
iterateMaybe f x = case f x of
  Nothing -> []
  Just y -> y : iterateMaybe f y

-------------------------------------------------------------------------------
-- Moves
-------------------------------------------------------------------------------

-- | The enclosing section; 'Nothing' at the top level.
up :: Cursor -> Maybe Cursor
up c = fill <$> cursorFrame c
  where
    fill fr = Cursor (ItemSection (set block (levelChildren c) (frameSection fr))) (frameLefts fr) (frameRights fr) (frameFrame fr)

-- | The first item in the focus, if the focus is a section with items.
down :: Cursor -> Maybe Cursor
down c = case cursorFocus c of
  ItemSection s -> focusNth 0 (blockOf s) (Just (Frame (set block [] s) (cursorLefts c) (cursorRights c) (cursorFrame c)))
  ItemField _ -> Nothing

-- | The previous item at the same level.
left :: Cursor -> Maybe Cursor
left c = go [] (cursorLefts c)
  where
    go _ [] = Nothing
    go passed (Trivia t : rest) = go (t : passed) rest
    go passed (Node i : rest) = Just (Cursor i rest (map Trivia passed ++ Node (cursorFocus c) : cursorRights c) (cursorFrame c))

-- | The next item at the same level.
right :: Cursor -> Maybe Cursor
right c = go [] (cursorRights c)
  where
    go _ [] = Nothing
    go passed (Trivia t : rest) = go (t : passed) rest
    go passed (Node i : rest) = Just (Cursor i (map Trivia passed ++ Node (cursorFocus c) : cursorLefts c) rest (cursorFrame c))

-------------------------------------------------------------------------------
-- Axes
-------------------------------------------------------------------------------

self :: Cursor -> [Cursor]
self c = [c]

parent :: Cursor -> [Cursor]
parent = maybeToList . up

-- | Every enclosing section, outermost first.
ancestor :: Cursor -> [Cursor]
ancestor = reverse . iterateMaybe up

-- | The items directly in the focus.
child :: Cursor -> [Cursor]
child c = maybe [] (\d -> d : iterateMaybe right d) (down c)

-- | Every item in the focus at any depth, each before the items inside it.
descendant :: Cursor -> [Cursor]
descendant = concatMap (\d -> d : descendant d) . child

followingSibling :: Cursor -> [Cursor]
followingSibling = iterateMaybe right

precedingSibling :: Cursor -> [Cursor]
precedingSibling = reverse . iterateMaybe left

-------------------------------------------------------------------------------
-- Offsets
-------------------------------------------------------------------------------

-- | The byte at which the focus starts in the rendered document: the start
-- of its indentation.
offset :: Cursor -> Int
offset c = childrenLength (cursorLefts c) + maybe 0 frameOffset (cursorFrame c)

-- | Where a frame's children start: the frame's own offset, plus its tokens
-- in front of them.
frameOffset :: Frame -> Int
frameOffset fr = childrenLength (frameLefts fr) + maybe 0 frameOffset (frameFrame fr) + prefix (frameSection fr)
  where
    prefix s =
      tokensLength (sectionItemIndent s) + tokenLength (sectionItemName s) + tokensLength (sectionItemHeader s) + case sectionItemBody s of
        LayoutBody _ -> 0
        BracedBody br -> tokenLength (bracedOpen br)

-- | The bytes the focus covers: its offset, and the byte after its last
-- token.
extent :: Cursor -> (Int, Int)
extent c = (o, o + itemLength (cursorFocus c))
  where
    o = offset c

-- | The innermost item whose extent holds the byte at the given offset. A
-- byte in the trivia between two items is in neither, so the answer is the
-- section around them, or 'Nothing' at the top level.
cursorAt :: Int -> Document Token -> Maybe Cursor
cursorAt i doc = toCursor doc >>= \c -> search (c, offset c)
  where
    search (c, o)
      | i < o = Nothing
      | i < o + itemLength (cursorFocus c) = Just (fromMaybe c (down c >>= \d -> search (d, offset d)))
      | otherwise = next (c, o) >>= search
    -- The next sibling and its offset, without summing from the start again.
    next (c, o) = (\c' -> (c', o + itemLength (cursorFocus c) + between)) <$> right c
      where
        between = childrenLength (takeWhile isTriviaChild (cursorRights c))
    isTriviaChild Trivia {} = True
    isTriviaChild Node {} = False

itemLength :: Item Token -> Int
itemLength = sum . map tokenLength . toList

childrenLength :: Children -> Int
childrenLength = sum . map childLength
  where
    childLength (Trivia t) = tokenLength t
    childLength (Node i) = itemLength i

tokensLength :: [Token] -> Int
tokensLength = sum . map tokenLength

tokenLength :: Token -> Int
tokenLength = B.length . tokenText

-------------------------------------------------------------------------------
-- Paths
-------------------------------------------------------------------------------

-- | A sequence of steps. From the document, the first step's context is the
-- document itself, which is not an item: 'Child' reaches the top-level
-- items, 'Descendant' every item, and the other axes nothing.
newtype Path = Path [Step]

-- | Where to look, which items count, and which of those to keep.
data Step = Step Axis Test [Pred]

data Axis
  = Child
  | Descendant
  | Parent
  | Ancestor
  | FollowingSibling
  | PrecedingSibling
  | Self
  deriving (Eq, Show, Enum, Bounded)

-- | Which items a step counts. Names are compared as 'mkName' compares them.
data Test
  = -- | @*@
    AnyItem
  | -- | @field()@
    AnyField
  | -- | @section()@
    AnySection
  | -- | a field or a section with this name
    Named FieldName
  | -- | @field(name)@
    FieldNamed FieldName
  | -- | @section(name)@
    SectionNamed FieldName
  deriving (Eq, Show)

-- | Which of a step's items to keep. Predicates apply in sequence, each to
-- what the previous one kept, per context item: @build-depends[0]@ from two
-- sections is the first @build-depends@ of each.
data Pred
  = -- | @[i]@: the i-th, zero-based, in document order
    At Int
  | -- | @[last()]@
    AtLast
  | -- | @[path]@: the path, from the item, yields something
    Has Path
  | -- | @[args(…)]@: a section whose projected arguments (quotes stripped)
    -- are exactly these
    Args [ByteString]
  | -- | the escape hatch; prints as @[?]@
    Where (Item Token -> Bool)

-- | Evaluate a path from the document.
select :: Path -> Document Token -> [Cursor]
select (Path steps) doc = case steps of
  [] -> []
  s : rest -> selectSteps rest (fromDocument s)
  where
    fromDocument (Step axis test preds) = applyPreds preds (filter (matchesTest test . cursorFocus) start)
      where
        start = case axis of
          Child -> topLevel
          Descendant -> concatMap (\c -> c : descendant c) topLevel
          _ -> []
    topLevel = siblingsOf (documentChildren doc) Nothing

-- | Evaluate a path from a cursor. The empty path yields the cursor.
selectFrom :: Path -> Cursor -> [Cursor]
selectFrom (Path steps) c = selectSteps steps [c]

selectSteps :: [Step] -> [Cursor] -> [Cursor]
selectSteps = flip (foldl' (\cs s -> documentOrder (concatMap (step s) cs)))

step :: Step -> Cursor -> [Cursor]
step (Step axis test preds) c = applyPreds preds (filter (matchesTest test . cursorFocus) (along axis c))

along :: Axis -> Cursor -> [Cursor]
along axis = case axis of
  Child -> child
  Descendant -> descendant
  Parent -> parent
  Ancestor -> ancestor
  FollowingSibling -> followingSibling
  PrecedingSibling -> precedingSibling
  Self -> self

matchesTest :: Test -> Item Token -> Bool
matchesTest test i = case test of
  AnyItem -> True
  AnyField -> isField
  AnySection -> not isField
  Named n -> named n
  FieldNamed n -> isField && named n
  SectionNamed n -> not isField && named n
  where
    isField = case i of
      ItemField _ -> True
      ItemSection _ -> False
    named n = itemName i == getName (mkName () n)

applyPreds :: [Pred] -> [Cursor] -> [Cursor]
applyPreds = flip (foldl' (flip applyPred))

applyPred :: Pred -> [Cursor] -> [Cursor]
applyPred p cs = case p of
  At i
    | i < 0 -> []
    | otherwise -> take 1 (drop i cs)
  AtLast -> [last cs | not (null cs)]
  Has path -> filter (not . null . selectFrom path) cs
  Args as -> filter ((== Just as) . sectionArgBytes . cursorFocus) cs
  Where f -> filter (f . cursorFocus) cs

-- | A section's arguments as the bytes 'Latti.Fields.Parser.readFields'
-- would return; 'Nothing' for a field.
sectionArgBytes :: Item Token -> Maybe [ByteString]
sectionArgBytes (ItemField _) = Nothing
sectionArgBytes (ItemSection s) = Just [bytes (argSectionArg t) | t <- sectionItemHeader s, argKind (tokenKind t)]
  where
    bytes a = case a of
      SecArgName _ b -> b
      SecArgStr _ b -> b
      SecArgOther _ b -> b

-- | Sort into document order and drop duplicates: a step on any axis but
-- 'Child' and 'Self' can reach one item from two contexts.
documentOrder :: [Cursor] -> [Cursor]
documentOrder cs = dedupe (sortOn fst [(indexPath c, c) | c <- cs])
  where
    dedupe ((k, c) : rest@((k', _) : _))
      | k == k' = dedupe rest
      | otherwise = c : dedupe rest
    dedupe [(_, c)] = [c]
    dedupe [] = []

-- | A path as XPath would write it: @\/library\/build-depends[1]@. The leading
-- slash stands for the document; a path in a 'Has' predicate is relative and
-- has none.
showPath :: Path -> String
showPath (Path steps) = '/' : showSteps steps

showSteps :: [Step] -> String
showSteps = intercalate "/" . map showStep

showStep :: Step -> String
showStep (Step axis test preds) = prefix ++ showTest test ++ concatMap showPred preds
  where
    prefix = case axis of
      Child -> ""
      Descendant -> "descendant::"
      Parent -> "parent::"
      Ancestor -> "ancestor::"
      FollowingSibling -> "following-sibling::"
      PrecedingSibling -> "preceding-sibling::"
      Self -> "self::"

showTest :: Test -> String
showTest test = case test of
  AnyItem -> "*"
  AnyField -> "field()"
  AnySection -> "section()"
  Named n -> B8.unpack n
  FieldNamed n -> "field(" ++ B8.unpack n ++ ")"
  SectionNamed n -> "section(" ++ B8.unpack n ++ ")"

showPred :: Pred -> String
showPred p = "[" ++ inside ++ "]"
  where
    inside = case p of
      At i -> show i
      AtLast -> "last()"
      Has (Path steps) -> showSteps steps
      Args as -> "args(" ++ intercalate ", " (map (show . B8.unpack) as) ++ ")"
      Where _ -> "?"

-- | A path as a traversal over the items it selects, for an edit that
-- applies to every match in one pass. Defined only for paths whose axes,
-- in predicates too, are all 'Child': in a step, another axis can reach one
-- item from two contexts, and a traversal that visits a focus twice is not
-- lawful; in a predicate, it would look outside the container being
-- traversed. As
-- with 'Latti.Fields.Optics.fieldsNamed', an update must keep the match.
--
-- > map focus (select p d) == L.toListOf t d    -- whenever traversal p == Just t
traversal :: Applicative f => Path -> Maybe ((Item Token -> f (Item Token)) -> Document Token -> f (Document Token))
traversal (Path steps)
  | childOnly steps = Just (pathTraversal steps)
  | otherwise = Nothing

childOnly :: [Step] -> Bool
childOnly = all (\(Step axis _ preds) -> axis == Child && all predChildOnly preds)
  where
    predChildOnly (Has (Path inner)) = childOnly inner
    predChildOnly _ = True

pathTraversal :: (Container c, Applicative f) => [Step] -> (Item Token -> f (Item Token)) -> c Token -> f (c Token)
pathTraversal [] _ c = pure c
pathTraversal (s : rest) f c = stepTraversal s visit c
  where
    visit i = case rest of
      [] -> f i
      _ -> case i of
        ItemSection sec -> ItemSection <$> pathTraversal rest f sec
        ItemField _ -> pure i

-- | One step as a traversal over a container's items. The items a step keeps
-- are decided by the same code 'select' uses, on cursors over the
-- container's own children; a child-only predicate never looks past them.
stepTraversal :: (Container c, Applicative f) => Step -> (Item Token -> f (Item Token)) -> c Token -> f (c Token)
stepTraversal (Step _ test preds) f c = runIndexing (items visit c) 0
  where
    kept = map (nodeCount . cursorLefts) (applyPreds preds (filter (matchesTest test . cursorFocus) (siblingsOf (blockOf c) Nothing)))
    visit a = Indexing $ \j -> (j + 1, if j `elem` kept then f a else pure a)

-- | An applicative that numbers the foci of a traversal as it goes.
newtype Indexing f a = Indexing {runIndexing' :: Int -> (Int, f a)}

runIndexing :: Indexing f a -> Int -> f a
runIndexing m = snd . runIndexing' m

instance Functor f => Functor (Indexing f) where
  fmap g (Indexing m) = Indexing $ \i -> fmap g <$> m i

instance Applicative f => Applicative (Indexing f) where
  pure a = Indexing $ \i -> (i, pure a)
  Indexing mf <*> Indexing ma = Indexing $ \i ->
    let (j, ff) = mf i
        (k, fa) = ma j
     in (k, ff <*> fa)

-------------------------------------------------------------------------------
-- Editing through a cursor
-------------------------------------------------------------------------------

-- | Apply a container edit to the focus's level: the document, or the
-- enclosing section with the level's children put back in. What comes back
-- is the new children and the frame, whose section may have changed.
editLevel :: (forall c. Container c => c Token -> Either e (c Token)) -> Children -> Maybe Frame -> Either e (Children, Maybe Frame)
editLevel f cs Nothing = (\(Document cs') -> (cs', Nothing)) <$> f (Document cs)
editLevel f cs (Just fr) = (\s' -> (blockOf s', Just fr {frameSection = set block [] s'})) <$> f (set block cs (frameSection fr))

-- | Insert an item in front of the focus, and focus it.
insertBefore :: Style -> NewItem -> Cursor -> Either EditError Cursor
insertBefore style new c = insertAtLevel style k new c
  where
    k = nodeCount (cursorLefts c)

-- | Insert an item after the focus, and focus it.
insertAfter :: Style -> NewItem -> Cursor -> Either EditError Cursor
insertAfter style new c = insertAtLevel style (nodeCount (cursorLefts c) + 1) new c

insertAtLevel :: Style -> Int -> NewItem -> Cursor -> Either EditError Cursor
insertAtLevel style k new c = do
  (cs', fr') <- editLevel (insertItem style (AtIndex k) new) (levelChildren c) (cursorFrame c)
  refocus k cs' fr'

-- | Insert an item as the first in the focused section, and focus it. A
-- field has no block to lay items out in, so on a field this fails with
-- 'NoLayout'.
insertFirst :: Style -> NewItem -> Cursor -> Either EditError Cursor
insertFirst = insertInto E.First 0

-- | Insert an item as the last in the focused section, and focus it. Fails
-- as 'insertFirst' does.
insertLast :: Style -> NewItem -> Cursor -> Either EditError Cursor
insertLast = insertInto E.Last maxBound

insertInto :: Placement -> Int -> Style -> NewItem -> Cursor -> Either EditError Cursor
insertInto placement k style new c = case cursorFocus c of
  ItemField _ -> Left (NoLayout "a field has no items")
  ItemSection s -> do
    s' <- insertItem style placement new s
    let cs' = blockOf s'
    refocus (min k (nodeCount cs' - 1)) cs' (Just (Frame (set block [] s') (cursorLefts c) (cursorRights c) (cursorFrame c)))

-- | Focus the item at an index after an insertion. The item is there by
-- construction; the error is never reached.
refocus :: Int -> Children -> Maybe Frame -> Either EditError Cursor
refocus k cs fr = maybe (Left (NoLayout "the inserted item was not found")) Right (focusNth k cs fr)

-- | Delete the focus, by 'Latti.Fields.Edit.deleteItemAt'. The focus moves
-- to the following sibling, else the preceding one, else the enclosing
-- section. When the deleted item was the only item at the top level, no
-- item is left to focus, and the document comes back instead.
delete :: Cursor -> Either (Document Token) Cursor
delete c
  | m > 0 = maybe (Left (Document cs')) Right (focusNth (min k (m - 1)) cs' fr')
  | otherwise = case fr' of
      Just fr -> Right (Cursor (ItemSection (set block cs' (frameSection fr))) (frameLefts fr) (frameRights fr) (frameFrame fr))
      Nothing -> Left (Document cs')
  where
    k = nodeCount (cursorLefts c)
    (cs', fr') = deleteLevel (levelChildren c) (cursorFrame c)
    m = nodeCount cs'
    deleteLevel cs Nothing = (documentChildren (deleteItemAt k (Document cs)), Nothing)
    deleteLevel cs (Just fr) =
      let s' = deleteItemAt k (set block cs (frameSection fr))
       in (blockOf s', Just fr {frameSection = set block [] s'})

-- | Rewrite the focus: for the token lenses and the line edits of
-- "Latti.Fields.Edit", which take the item. It cannot change how many items
-- there are.
modify :: (Item Token -> Item Token) -> Cursor -> Cursor
modify f c = c {cursorFocus = f (cursorFocus c)}

-- | 'modify' with an effect.
modifyM :: Functor f => (Item Token -> f (Item Token)) -> Cursor -> f Cursor
modifyM f c = (\i -> c {cursorFocus = i}) <$> f (cursorFocus c)

-- | Rewrite the focus if it is a field, for the line edits of
-- "Latti.Fields.Edit": @modifyField (insertValueLine s 2 line)@. A section
-- is left as it is, as 'Latti.Fields.Optics.fields' leaves it.
modifyField :: Applicative f => (FieldItem Token -> f (FieldItem Token)) -> Cursor -> f Cursor
modifyField f = modifyM $ \i -> case i of
  ItemField x -> ItemField <$> f x
  ItemSection _ -> pure i

-- | Rewrite the focus if it is a section, for 'Latti.Fields.Edit.setSectionArgs'.
-- A field is left as it is.
modifySection :: Applicative f => (SectionItem Token -> f (SectionItem Token)) -> Cursor -> f Cursor
modifySection f = modifyM $ \i -> case i of
  ItemSection x -> ItemSection <$> f x
  ItemField _ -> pure i
