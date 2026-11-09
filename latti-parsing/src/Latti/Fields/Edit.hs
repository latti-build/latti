{-# LANGUAGE OverloadedStrings #-}

-- |
-- Module      :  Latti.Fields.Edit
-- License     :  BSD3
--
-- Editing a 'Document', and checking the result. See @EXACT.md@ §8 and §10.
--
-- All editing functions are pure. A function that can meet a layout it
-- cannot write into returns @'Either' 'EditError'@, and composes through a
-- traversal in the 'Either' applicative:
--
-- > L.sectionsNamed "library" [] (insertItem s AfterFields new) doc
--
-- Deletion never fails. Callers describe new syntax without any whitespace;
-- "Latti.Fields.Style" supplies it.
--
-- Edits work on lines. An item's indentation is its own, but the newline in
-- front of it, the comment lines above it and the blank lines between it
-- and its neighbours are its siblings in the container, so the edits that
-- add or remove items take the container; the edits to the lines of a
-- field's value take the field, which holds every token of its value.
--
-- Types cannot rule out every broken edit: a new line beginning with @--@ is
-- a comment, not a value line; a newline inside a token splits it; a @}@ in a
-- layout field line becomes part of the value; a section argument may need
-- quoting. So every result is rendered, parsed again, and compared with what
-- the edit built ('checkedRender').
module Latti.Fields.Edit
  ( -- * Describing new syntax
    NewItem (..)
  , NewArg (..)
  , Placement (..)

    -- * Items in a container
  , insertItem
  , deleteItems
  , deleteItemAt

    -- * Lines in a field value
  , setValueLines
  , insertValueLine
  , deleteValueLines

    -- * Sections
  , setSectionArgs

    -- * New files
  , newDocument

    -- * Checked edits
  , EditError (..)
  , checkedRender
  , editDocument

    -- * The canonical placement of trivia
  , normalise
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.Char (toUpper)
import Data.Either (fromRight)
import Data.List (findIndex, sortOn, zip4)
import Data.Maybe (fromMaybe, isJust, isNothing)
import Latti.Fields.Field (FieldName)
import Latti.Fields.Optics (Container (..), blockOf, set)
import Latti.Fields.Parser (ParseError, parseDocument)
import Latti.Fields.Placement
import Latti.Fields.Style
import Latti.Fields.Syntax

-------------------------------------------------------------------------------
-- Describing new syntax
-------------------------------------------------------------------------------

-- | New syntax, without whitespace.
data NewItem
  = -- | a field: its name, and its value lines
    NewField FieldName [ByteString]
  | -- | a section: its name, its arguments, and its items
    NewSection FieldName [NewArg] [NewItem]
  | -- | an item with comment lines above it, given without the @--@
    Commented [ByteString] NewItem
  deriving (Eq, Show)

-- | A new section argument: its kind ('ArgName', 'ArgString' or 'ArgOther')
-- and its bytes. An 'ArgString' is given unquoted; it is quoted, and escapes
-- in it are not interpreted.
data NewArg = NewArg Kind ByteString
  deriving (Eq, Show)

-- | Where a new item goes among the items of a container.
data Placement
  = First
  | Last
  | -- | after the last field that precedes the first section, which is to
    -- say before the first section; 'Last' if there are no sections
    AfterFields
  | -- | before the first match; 'Last' if none matches
    Before (Item Token -> Bool)
  | -- | after the last match; 'Last' if none matches
    After (Item Token -> Bool)
  | -- | before the item with this index among the container's items, clamped
    -- to their number; what "Latti.Fields.Cursor" uses
    AtIndex Int

placementIndex :: Placement -> [Item Token] -> Int
placementIndex p is = case p of
  First -> 0
  Last -> n
  AfterFields -> fromMaybe n (findIndex isSection is)
  Before f -> fromMaybe n (findIndex f is)
  After f -> maybe n (\j -> n - j) (findIndex f (reverse is))
  AtIndex k -> max 0 (min n k)
  where
    n = length is
    isSection ItemSection {} = True
    isSection _ = False

-------------------------------------------------------------------------------
-- Errors and checking
-------------------------------------------------------------------------------

-- | Why an edit was not written.
data EditError
  = -- | the edit needs lines of its own and the target has none
    NoLayout String
  | -- | the input of 'editDocument' does not parse
    InputUnparseable ParseError
  | -- | the rendered result does not parse
    ResultUnparseable ParseError
  | -- | the result parses, but not to the structure the edit built
    ResultDiffers
  deriving (Eq, Show)

-- | Render a document and check that the result parses back to the same
-- fields.
checkedRender :: Document Token -> Either EditError ByteString
checkedRender doc = do
  let bytes = render (normalise doc)
  doc' <- either (Left . ResultUnparseable) Right (parseDocument bytes)
  if documentFields doc' == documentFields doc
    then Right bytes
    else Left ResultDiffers

-- | Parse, edit, and render with 'checkedRender'.
editDocument
  :: (Document Token -> Either EditError (Document Token))
  -> ByteString
  -> Either EditError ByteString
editDocument edit input = do
  doc <- either (Left . InputUnparseable) Right (parseDocument input)
  edit doc >>= checkedRender

-------------------------------------------------------------------------------
-- A container as gaps and items
-------------------------------------------------------------------------------

-- | The gaps of a container, as lines, and its items. The first gap starts
-- a line in a document. The last gap ends in a partial line in a document
-- (what ends the file) and in a braced section (the line of the closing
-- brace); in a layout section its last line is a whole one.
lined :: Container c => c Token -> ([Gap], [Item Token])
lined c = (zipWith3 splitGap starts partials gaps, is)
  where
    (gaps, is) = gapsAndNodes (blockOf c)
    n = length is
    starts = blockStartsLine c : repeat False
    partials = replicate n True ++ [blockStartsLine c || blockBraced c]

unlined :: Container c => [Gap] -> [Item Token] -> c Token -> c Token
unlined gaps is = set block (joinGaps (map joinGap gaps) is)

-- | The indentation of a container's name; nothing for a document.
containerIndent :: Container c => c Token -> Maybe ByteString
containerIndent c
  | blockStartsLine c = Nothing
  | otherwise = Just (B.concat [tokenText t | t <- headTokens, tokenKind t == Space])
  where
    -- A section's tokens before its name are its indentation.
    headTokens = takeWhile ((/= Name) . tokenKind) (foldr (:) [] c)

-------------------------------------------------------------------------------
-- Items in a container
-------------------------------------------------------------------------------

-- | Insert an item. It produces whole lines, indented, aligned and spaced
-- like the items around it (see @EXACT.md@ §8 and §9).
--
-- It fails with 'NoLayout' when the new item cannot have lines of its own:
-- in a braced block whose items or closing brace share a line, or in front
-- of an item that shares a line with the one before it.
insertItem :: Container c => Style -> Placement -> NewItem -> c Token -> Either EditError (c Token)
insertItem style placement new c
  | blockBraced c && any (isNothing . gapPartial) gaps = Left (NoLayout "a braced block written on one line has no layout to copy")
  | k < n && isNothing (gapPartial gap) = Left (NoLayout "the item there shares a line with the one before it")
  | otherwise = Right (unlined (take k gaps ++ [before, after] ++ drop (k + 1) gaps) (take k is ++ built : drop k is) c)
  where
    (gaps, is) = lined c
    n = length is
    k = placementIndex placement is
    gap = gaps !! k
    nl = styleNewline style
    local = inferLocal style (containerIndent c) k c
    (comments, built) = buildItem style local new
    copied = copySpacing (isSectionNew new) gaps is k
    newLine = [Token Newline nl]
    blankLines s = replicate s [Token Newline nl]

    -- The new item goes after the lines that are not the next item's
    -- (everything up to its last blank line) and before the comment lines
    -- that are; at the end of a block, in front of the lines that end it.
    (before, after)
      | k < n =
          let (kept, blanks, owned) = splitForInsert (gapWhole gap)
              s
                | not (null kept) = max 1 (min copied (length blanks))
                | otherwise = min copied (length blanks)
           in ( gap {gapWhole = kept ++ blankLines s ++ comments, gapPartial = Just newLine}
              , Gap [] (blanks ++ owned) (gapPartial gap) False
              )
      | otherwise =
          ( gap {gapWhole = blankLines copied ++ comments, gapPartial = Just newLine}
          , Gap [] (gapWhole gap) (gapPartial gap) False
          )

-- | Delete every item, directly in a container, that satisfies a predicate.
--
-- An item takes with it the comment lines directly above it, the newline
-- in front of it, and the trivia after it on its last line. The lines above
-- it up to and including the last blank line are not the item's, and stay;
-- where they meet the lines above the next item, the blank lines between
-- them are the larger of the two counts, not their sum. Blank lines kept
-- in front of the end of the block are dropped, since nothing follows them.
-- An item that shared the deleted item's last line takes over that line's
-- start and indentation. A next item indented further than the deleted one
-- takes the deleted one's indentation, which keeps it from becoming part of
-- the field before.
deleteItems :: Container c => (Item Token -> Bool) -> c Token -> c Token
deleteItems p = deleteItemsWhere (const p)

-- | Delete the item with the given index among a container's items, and
-- nothing else, by the rules of 'deleteItems'. Out of range, nothing
-- changes.
deleteItemAt :: Container c => Int -> c Token -> c Token
deleteItemAt k = deleteItemsWhere (\j _ -> j == k)

-- | 'deleteItems', with the predicate also given each item's index.
deleteItemsWhere :: Container c => (Int -> Item Token -> Bool) -> c Token -> c Token
deleteItemsWhere p c
  | not (or (zipWith p [0 ..] is)) = c
  | otherwise = unlined gaps' is' c
  where
    (gaps, is) = lined c
    final = last gaps
    (gaps', is') = go (gapTail (firstGap gaps)) (gapVirtual (firstGap gaps)) Nothing Nothing Nothing (zip4 [0 ..] gaps is (drop 1 gaps))

    -- tailKept: the tail for the next kept gap.
    -- virtual: whether the next kept gap starts the document.
    -- carry: what deleted items left behind, for the next kept gap.
    -- handOn: the line start and indentation of a deleted item that did not
    -- end its line, for the next item, which shared that line.
    -- narrow: the narrowest indentation of the deleted items that started
    -- their lines, for the next item if it is indented further.
    go tailKept virtual carry handOn narrow triples = case triples of
      [] -> ([Gap tailKept (mergeIntoEnd carry (gapWhole final)) (gapPartial final) virtual], [])
      (j, g, i, next) : rest
        | p j i ->
            let (notOwned, _) = splitOwned (mergeKept carry (gapWhole g))
                starts = isJust (gapPartial g)
                nextShares = not (null rest) && isNothing (gapPartial next)
                handOn'
                  | nextShares && starts = Just (gapPartial g, itemIndent i)
                  | nextShares = handOn
                  | otherwise = Nothing
                narrow'
                  | starts = Just (maybe (itemIndent i) (narrower (itemIndent i)) narrow)
                  | otherwise = narrow
             in go tailKept virtual (Just notOwned) handOn' narrow' rest
        | otherwise ->
            let whole = mergeKept carry (gapWhole g)
                (partial, i') = case (gapPartial g, handOn) of
                  (Just l, _) -> (Just l, i)
                  (Nothing, Just (l, ind)) -> (l, setItemIndent ind i)
                  (Nothing, Nothing) -> (Nothing, i)
                i'' = case narrow of
                  Just nar | isJust partial, indentWidth (itemIndent i') > indentWidth nar -> setItemIndent nar i'
                  _ -> i'
                (gs, rest') = go (gapTail next) False Nothing Nothing Nothing rest
             in (Gap tailKept whole partial virtual : gs, i'' : rest')

    narrower a b = if indentWidth b < indentWidth a then b else a

setItemIndent :: ByteString -> Item Token -> Item Token
setItemIndent ind i = case i of
  ItemField f -> ItemField f {fieldItemIndent = tokens}
  ItemSection s -> ItemSection s {sectionItemIndent = tokens}
  where
    tokens = [Token Space ind | not (B.null ind)]

-------------------------------------------------------------------------------
-- Building new items
-------------------------------------------------------------------------------

-- | A new item: the comment lines above it, and the item itself.
buildItem :: Style -> Local -> NewItem -> ([[Token]], Item Token)
buildItem style local new = case new of
  Commented cs x ->
    let (more, item) = buildItem style local x
     in ([Token Newline nl : indentTokens ind ++ [Token Comment (comment line)] | line <- cs] ++ more, item)
  NewField name ls -> ([], ItemField (buildField style local name ls))
  NewSection name args items -> ([], ItemSection (buildSection style ind name args items))
  where
    nl = styleNewline style
    ind = localIndent local
    comment line = if B.null line then "--" else "-- " <> line

indentTokens :: ByteString -> [Token]
indentTokens ind = [Token Space ind | not (B.null ind)]

buildField :: Style -> Local -> FieldName -> [ByteString] -> FieldItem Token
buildField style local name0 ls = FieldItem (indentTokens ind) (Token Name name) [] (Token Colon ":") $ LayoutValue $ case ls of
  [] -> []
  [l] -> pad ++ [Token Line l]
  l : rest -> case shape of
    FirstLineInline -> pad ++ Token Line l : concatMap continuation rest
    FirstLineBelow -> concatMap continuation (l : rest)
  where
    nl = styleNewline style
    ind = localIndent local
    name = case styleNameCase style of
      AsGiven -> name0
      TitleCase -> titleCase name0
    col0 = indentWidth ind + indentWidth name + 1
    pad = case localAlign local of
      Just col | col > col0 -> [Token Space (B8.replicate (col - col0) ' ')]
      _ -> [Token Space " "]
    (shape, contIndent) = fromMaybe (styleValueShape style, ind <> styleIndentStep style) (localShape local)
    continuation l = Token Newline nl : indentTokens contIndent ++ [Token Line l]

buildSection :: Style -> ByteString -> FieldName -> [NewArg] -> [NewItem] -> SectionItem Token
buildSection style ind name args items =
  SectionItem (indentTokens ind) (Token Name name) (concatMap arg args) (LayoutBody (concat (zipWith child [0 :: Int ..] items)))
  where
    nl = styleNewline style
    arg (NewArg k b) = [Token Space " ", Token k (argText k b)]
    childLocal = Local (ind <> styleIndentStep style) Nothing Nothing
    child j x =
      let (comments, item) = buildItem style childLocal x
          blanks = [[Token Newline nl] | j > 0, isSectionNew x]
       in map Trivia (concat (blanks ++ comments) ++ [Token Newline nl]) ++ [Node item]

argText :: Kind -> ByteString -> ByteString
argText ArgString b = "\"" <> b <> "\""
argText _ b = b

titleCase :: ByteString -> ByteString
titleCase = snd . B8.mapAccumL step True
  where
    step atStart ch = (ch == '-', if atStart then toUpper ch else ch)

isSectionNew :: NewItem -> Bool
isSectionNew (Commented _ x) = isSectionNew x
isSectionNew NewSection {} = True
isSectionNew NewField {} = False

-- | How many blank lines go in front of a new item: as many as in front of
-- the nearest item of the same kind, starting with the item it goes in front
-- of. The first item of a block does not count: its blank lines separate it
-- from what comes before the block, not from a sibling. With nothing to copy,
-- a section that is not first gets one, and anything else none.
copySpacing :: Bool -> [Gap] -> [Item Token] -> Int -> Int
copySpacing section gaps is k =
  case [itemSpacing g | (_, j, g) <- sortOn (\(d, _, _) -> d) candidates, j >= 1] of
    s : _ -> s
    [] -> if section && k > 0 then 1 else 0
  where
    candidates = [(distance j, j, g) | (j, (g, i)) <- zip [0 ..] (zip gaps is), isSection i == section]
    distance j = if j >= k then 2 * (j - k) else 2 * (k - j) - 1 :: Int
    isSection ItemSection {} = True
    isSection _ = False
    itemSpacing g = let (_, blanks, _) = splitForInsert (gapWhole g) in length blanks

-------------------------------------------------------------------------------
-- Lines in a field value
-------------------------------------------------------------------------------

-- | A value as gaps and lines. The first gap is the rest of the colon's
-- line; the last one ends in a partial line only in a braced value (the
-- line of the closing brace).
valueLined :: Value Token -> ([Gap], [Token])
valueLined value = (zipWith (splitGap False) partials gaps, ls)
  where
    (gaps, ls) = gapsAndNodes (children Line (valueTokens value))
    partials = replicate (length ls) True ++ [isBraced value]

valueTokens :: Value Token -> [Token]
valueTokens value = case value of
  LayoutValue ts -> ts
  BracedValue _ (Braced _ ts _ _) -> ts
  InlineValue ts -> ts

isBraced :: Value tok -> Bool
isBraced BracedValue {} = True
isBraced _ = False

valueUnlined :: Value Token -> [Gap] -> [Token] -> Value Token
valueUnlined value gaps ls = case value of
  LayoutValue _ -> LayoutValue ts
  BracedValue t (Braced open _ close after) -> BracedValue t (Braced open ts close after)
  InlineValue _ -> InlineValue ts
  where
    ts = [t | c <- joinGaps (map joinGap gaps) ls, t <- case c of Trivia x -> [x]; Node x -> [x]]

fieldIndent :: FieldItem Token -> ByteString
fieldIndent = itemIndent . ItemField

-- | Replace a field's whole value.
--
-- The shape is kept: a first line on the name's line stays there, and
-- continuation lines keep their indentation. An empty value given one line
-- puts it on the name's line; given more, it takes the shape of
-- 'styleValueShape'. Comments between the old lines are dropped, because
-- there is no old line left to attach them to; comments at the end of the
-- value (Rule 2) are kept. An inline value takes at most one line. The
-- whitespace after the colon of an empty value is kept as the padding before
-- the new first line; it is often alignment.
setValueLines :: Style -> [ByteString] -> FieldItem Token -> Either EditError (FieldItem Token)
setValueLines style new f@(FieldItem ind name bc colon value) = case value of
  InlineValue ts -> case new of
    [] -> Right (FieldItem ind name bc colon (InlineValue []))
    [l] -> Right (FieldItem ind name bc colon (InlineValue (padOrOld ts ++ [Token Line l])))
    _ -> Left (NoLayout "an inline value takes at most one line")
  BracedValue {} -> Right $ FieldItem ind name bc colon $ case new of
    [] -> valueUnlined value [Gap (gapTail firstGap') (gapWhole lastGap) (gapPartial lastGap) False] []
    _ -> valueUnlined value (firstGap' : replicate (length new - 1) (continuation (continuationIndent style f)) ++ [lastGap]) (map (Token Line) new)
  LayoutValue _ -> Right $ FieldItem ind name bc colon $ case new of
    [] ->
      -- Emptied: the comment lines that end the value stay.
      valueUnlined value [Gap (if null old then gapTail firstGap' else []) (gapWhole lastGap) Nothing False] []
    _ -> valueUnlined value (first : replicate (length new - 1) (continuation contIndent) ++ [lastGap]) (map (Token Line) new)
    where
      inline
        | null old = length new == 1 || styleValueShape style == FirstLineInline
        | otherwise = firstLineInline f
      contIndent
        | null old = fieldIndent f <> styleIndentStep style
        | otherwise = continuationIndent style f
      first
        | inline = Gap (padOrOld (gapTail firstGap')) [] Nothing False
        | otherwise = Gap (if null old then [] else gapTail firstGap') [] (Just (continuationLine contIndent)) False
  where
    (gaps, old) = valueLined value
    firstGap' = firstGap gaps
    -- With no old line there is one gap, whose tail the first line takes
    -- and whose other lines the last one keeps.
    lastGap
      | null old = firstGap' {gapTail = []}
      | otherwise = last gaps
    nl = styleNewline style
    continuationLine cont = Token Newline nl : indentTokens cont
    continuation cont = Gap [] [] (Just (continuationLine cont)) False
    -- The whitespace already after the colon, else one space.
    padOrOld ts = case takeWhile ((== Space) . tokenKind) ts of
      [] -> [Token Space " "]
      sp -> sp

-- | Insert a value line before the line at an index, clamped to the line
-- count.
--
-- It copies the indentation of the adjacent continuation line, the previous
-- one, else the next. If the only line is on the name's line, the new line
-- is aligned under it with spaces, or, if tabs or non-breaking spaces make
-- that column ambiguous, indented by the name's indentation plus the
-- indentation step. An inline value that already has a line cannot take
-- another.
insertValueLine :: Style -> Int -> ByteString -> FieldItem Token -> Either EditError (FieldItem Token)
insertValueLine style i0 l f@(FieldItem ind name bc colon value) = case value of
  InlineValue [] -> setValueLines style [l] f
  InlineValue _ -> Left (NoLayout "an inline value takes at most one line")
  BracedValue {}
    | all (isJust . gapPartial) gaps -> Right (insertAt False)
    | otherwise -> Left (NoLayout "a braced value written on one line has no layout to copy")
  LayoutValue _
    | null old -> setValueLines style [l] f
    | i == 0 && firstLineInline f ->
        -- The new line takes the name's line, and the old first line moves
        -- under it, indented as a continuation line.
        Right (FieldItem ind name bc colon (valueUnlined value (firstGap gaps : continuation (continuationIndent style f) : drop 1 gaps) (Token Line l : old)))
    | otherwise -> Right (insertAt (firstLineInline f))
  where
    (gaps, old) = valueLined value
    n = length old
    i = max 0 i0
    nl = styleNewline style
    continuation cont = Gap [] [] (Just (Token Newline nl : indentTokens cont)) False
    insertAt inlineFirst =
      let k = min i n
          continuationAt j = j >= 0 && j < n && not (j == 0 && inlineFirst)
          indentAt j = maybe B.empty tokenText (gapPartial (gaps !! j) >>= lineIndent)
          cont
            | continuationAt (k - 1) = indentAt (k - 1)
            | continuationAt k = indentAt k
            | otherwise = continuationIndent style f
          line = Token Newline nl : indentTokens cont
          gap = gaps !! k
          (before, after)
            | k < n =
                let (notOwned, owned) = splitOwned (gapWhole gap)
                 in (gap {gapWhole = notOwned, gapPartial = Just line}, Gap [] owned (gapPartial gap) False)
            | otherwise = (gap {gapWhole = [], gapPartial = Just line}, Gap [] (gapWhole gap) (gapPartial gap) False)
          gaps' = take k gaps ++ [before, after] ++ drop (k + 1) gaps
       in FieldItem ind name bc colon (valueUnlined value gaps' (take k old ++ Token Line l : drop k old))

-- | Delete every value line whose bytes satisfy a predicate.
--
-- Comment lines directly above a deleted line go with it; comments separated
-- from it by a blank line stay. Deleting a first line on the name's line
-- gives the line to the colon. Deleting every line of a layout value leaves
-- the name and the colon with no value, which is valid syntax.
deleteValueLines :: (ByteString -> Bool) -> FieldItem Token -> FieldItem Token
deleteValueLines p f@(FieldItem ind name bc colon value)
  | not (any (p . tokenText) old) = f
  | otherwise = case value of
      InlineValue _ -> FieldItem ind name bc colon (InlineValue [])
      _ -> FieldItem ind name bc colon (valueUnlined value gaps' old')
  where
    (gaps, old) = valueLined value
    (gaps', old') = go (gapTail (firstGap gaps)) Nothing (zip old (drop 1 gaps)) (firstGap gaps)
    -- The padding after the colon goes with a deleted first line.
    go tl carry pairs g = case pairs of
      [] -> ([Gap tl (mergeIntoEnd carry (gapWhole g)) (gapPartial g) False], [])
      (t, next) : rest
        | p (tokenText t) ->
            let (notOwned, _) = splitOwned (mergeKept carry (gapWhole g))
             in go [] (Just notOwned) rest next
        | otherwise ->
            let (gs, ts) = go (gapTail next) Nothing rest next
             in (Gap tl (mergeKept carry (gapWhole g)) (gapPartial g) False : gs, t : ts)

-- | The indentation for a new continuation line: an existing continuation
-- line's; else aligned under an inline first line with spaces; else, when
-- tabs or non-breaking spaces make that column ambiguous, the name's
-- indentation plus the indentation step.
continuationIndent :: Style -> FieldItem Token -> ByteString
continuationIndent style f@(FieldItem ind name bc colon value) =
  case drop (if firstLineInline f then 1 else 0) (continuationIndents f) of
    cont : _ -> cont
    []
      | firstLineInline f, B.all (\w -> w /= 0x09 && w /= 0xC2) before -> B8.replicate (indentWidth before) ' '
      | otherwise -> fieldIndent f <> styleIndentStep style
  where
    afterColon = case value of
      LayoutValue ts -> B.concat [tokenText t | t <- takeWhile ((/= Line) . tokenKind) ts]
      _ -> B.empty
    before = B.concat (map tokenText ind ++ [tokenText name] ++ map tokenText bc ++ [tokenText colon, afterColon])

-------------------------------------------------------------------------------
-- Sections
-------------------------------------------------------------------------------

-- | Replace a section's arguments. The first keeps the spacing the old first
-- argument had after the name (one space if there were none); the rest are
-- separated by one space. Whatever ended the header line (a comment, the
-- newline, the space before a brace) still ends it.
setSectionArgs :: [NewArg] -> SectionItem Token -> SectionItem Token
setSectionArgs new (SectionItem ind name header body) = SectionItem ind name header' body
  where
    isArg = argKind . tokenKind
    hadArgs = any isArg header
    beforeFirst = takeWhile (not . isArg) header
    afterLast = reverse (takeWhile (not . isArg) (reverse header))
    header' = case new of
      [] -> if hadArgs then afterLast else header
      _ -> (if hadArgs then beforeFirst else [Token Space " "]) ++ concat (zipWith arg [1 :: Int ..] new) ++ (if hadArgs then afterLast else header)
    arg j (NewArg k b) = [Token Space " " | j > 1] ++ [Token k (argText k b)]

-------------------------------------------------------------------------------
-- New files
-------------------------------------------------------------------------------

-- | A new file, built by the same printer edits use, so that one code path
-- decides what Lattice's output looks like.
newDocument :: Style -> [NewItem] -> Document Token
newDocument style = normalise . foldl add (Document [])
  where
    -- Inserting at the end of the top level cannot fail: a document is not
    -- braced, and 'Last' goes in front of no item.
    add doc new = fromRight doc (insertItem style Last new doc)

-------------------------------------------------------------------------------
-- Line helpers
-------------------------------------------------------------------------------

-- | There is always one gap more than there are items.
firstGap :: [Gap] -> Gap
firstGap (g : _) = g
firstGap [] = Gap [] [] Nothing False

-- | Split whole lines into the part that is not the item's (everything up
-- to and including the last blank line) and the part that is (the comment
-- lines directly above it).
splitOwned :: [[Token]] -> ([[Token]], [[Token]])
splitOwned ls = case [j | (j, l) <- zip [1 ..] ls, isBlankLine l] of
  [] -> ([], ls)
  js -> splitAt (last js) ls

-- | Split whole lines for an insertion in front of their item: the part
-- that is not the item's without its trailing blank lines, those blank
-- lines, and the part that is the item's.
splitForInsert :: [[Token]] -> ([[Token]], [[Token]], [[Token]])
splitForInsert ls = (reverse kept, reverse blanks, owned)
  where
    (notOwned, owned) = splitOwned ls
    (blanks, kept) = span isBlankLine (reverse notOwned)

-- | Join kept lines onto the lines above an item, collapsing the blank
-- lines where they meet to the larger of the two runs.
mergeKept :: Maybe [[Token]] -> [[Token]] -> [[Token]]
mergeKept Nothing ls = ls
mergeKept (Just k) ls = kept ++ longer ++ rest
  where
    (blanks1, kept) = (\(b, r) -> (reverse b, reverse r)) (span isBlankLine (reverse k))
    (blanks2, rest) = span isBlankLine ls
    -- On a tie, the item's own blank lines, so that nothing changes.
    longer = if length blanks1 > length blanks2 then blanks1 else blanks2

-- | Join kept lines onto the lines that end a block: blank lines at the end
-- of the kept lines separated an item from the one before it, and nothing
-- follows them any more, so they go.
mergeIntoEnd :: Maybe [[Token]] -> [[Token]] -> [[Token]]
mergeIntoEnd Nothing ls = ls
mergeIntoEnd (Just k) ls = reverse (dropWhile isBlankLine (reverse k)) ++ ls
