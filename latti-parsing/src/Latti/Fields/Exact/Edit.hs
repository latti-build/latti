{-# LANGUAGE OverloadedStrings #-}

-- |
-- Module      :  Latti.Fields.Exact.Edit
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
-- "Latti.Fields.Exact.Style" supplies it.
--
-- Types cannot rule out every broken edit: a new line beginning with @--@ is
-- a comment, not a value line; a newline inside a token splits it; a @}@ in a
-- layout field line becomes part of the value; a section argument may need
-- quoting. So every result is rendered, parsed again, and compared with what
-- the edit built ('checkedRender').
module Latti.Fields.Exact.Edit
  ( -- * Describing new syntax
    NewItem (..)
  , NewArg (..)
  , Placement (..)

    -- * Items in a container
  , insertItem
  , deleteItems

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

    -- * The canonical split of trivia
  , normalise
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.Char (toUpper)
import Data.Foldable (toList)
import Data.List (findIndex, sortOn)
import Data.Maybe (listToMaybe)
import Data.Traversable (mapAccumL)
import Latti.Fields.Exact.Optics (Container (..), items, set, toListOf)
import Latti.Fields.Exact.Ownership (resplit)
import Latti.Fields.Exact.Parse (ParseError, parseDocument)
import Latti.Fields.Exact.Style
import Latti.Fields.Exact.Syntax
import Latti.Fields.Exact.Trivia (hasNewline, indentWidth, lastLine, spanHorizontal, splitLines)
import Latti.Fields.Field (FieldName)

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

-- | A new section argument. An 'ArgString' is given unquoted; it is quoted,
-- and escapes in it are not interpreted.
data NewArg = NewArg ArgKind ByteString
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

placementIndex :: Placement -> [Item Token] -> Int
placementIndex p is = case p of
  First -> 0
  Last -> n
  AfterFields -> maybe n id (findIndex isSection is)
  Before f -> maybe n id (findIndex f is)
  After f -> maybe n (\j -> n - j) (findIndex f (reverse is))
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

-- | Re-apply the ownership rules of @EXACT.md@ §4 to a whole document. The
-- rendering does not change; only the split of trivia between tokens does.
--
-- > render . normalise == render
-- > normalise . normalise == normalise
--
-- Edits only promise to leave trivia in /some/ gap; this restores the split
-- 'Latti.Fields.Exact.Parse.parseDocument' would have made.
normalise :: Document Token -> Document Token
normalise = resplit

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
  | braced && not (and starts) = Left (NoLayout "a braced block written on one line has no layout to copy")
  | otherwise = fixLineBefore (set block (Block items' end') c)
  where
    Block is end = blockOf c
    n = length is
    k = placementIndex placement is
    starts = blockLineStarts c
    braced = tokenText end == "}"
    nl = styleNewline style
    local = inferLocal style (containerIndent c) k c
    built = buildItem style local new
    copied = copySpacing (isSectionNew new) is k

    (items', end') = case drop k is of
      f : rest ->
        let (kept, blanks, owned) = splitForInsert (itemLeading f)
            b1 = length blanks
            s
              | not (B.null kept) = max 1 (min copied b1)
              | otherwise = min copied b1
            new' = prependLeading (kept <> blankLines nl s) built
            f' = setItemLeading (B.concat blanks <> owned) f
         in (take k is ++ [new', f'] ++ rest, end)
      [] -> (is ++ [prependLeading (blankLines nl copied) built], end)

    -- The newline before the new item: if the bytes in front of it do not
    -- end a line, that can only be the end of a file without a final
    -- newline. The newline moves: the token before gains one, and the new
    -- item's last line goes without, so the file still ends without one.
    fixLineBefore c' =
      let toks = toList c'
          start = headerLength c' + sum (map (length . toList) (take k items'))
          len = length (toList (items' !! k))
          before = [j | (j, t) <- zip [0 ..] (take start toks), not (B.null (renderBytes t)), renderBytes t /= bom]
          inNew = [j | (j, t) <- zip [start ..] (take len (drop start toks)), not (B.null (renderBytes t))]
       in case (reverse before, reverse inNew) of
            (j : _, l : _)
              | endsInNewline (renderBytes (toks !! j)) == Just False ->
                  if k < n
                    then Left (NoLayout "the item there shares a line with the one before it")
                    else Right (modifyAt j (addNewline nl) (modifyAt l dropFinalNewline c'))
            _ -> Right c'

-- | Delete every item, directly in a container, that satisfies a predicate.
--
-- Comment lines directly above an item belong to it and go with it.
-- Everything in its leading trivia up to and including the last blank line
-- is not the item's, and stays, moved to the next token; where it meets that
-- token's own leading trivia, the blank lines between them are the larger of
-- the two counts, not their sum. Blank lines kept in front of the end of the
-- block are dropped, since nothing follows them. Trailing trivia goes with
-- the item. An item that shared the deleted item's last line takes over
-- that line's start and indentation; a line the deleted item shared with
-- the item before it keeps its newline. A next item indented further than
-- the deleted one takes the deleted one's indentation, which keeps it from
-- becoming part of the field before.
deleteItems :: Container c => (Item Token -> Bool) -> c Token -> c Token
deleteItems p c
  | not (any p is) = c
  | otherwise = fixFinalNewline c (set block (Block kept end') c)
  where
    Block is end = blockOf c
    (kept, leftover, owedEnd) = go B.empty Nothing B.empty Nothing (zip (itemsAtLineStart c) is)
    end' = case leftover of
      Nothing -> end {tokenLeading = owedEnd <> tokenLeading end}
      Just k -> end {tokenLeading = owedEnd <> mergeIntoEnd k (tokenLeading end)}

    -- owed: the newline of a deleted item that ended a line it did not start
    -- (an @else { }@ after @if { }@); the line it shared still needs ending.
    -- It is not a blank line, so it stays out of the blank-line collapsing.
    -- carry: what deleted items left behind, for the next token to take.
    -- handOn: the line start and indentation of a deleted item that did not
    -- end its line, for the next item, which shared that line. The end of the
    -- block never takes it: a last item without a newline ends the file.
    -- narrow: the narrowest indentation of the deleted items that started
    -- their lines. A next item indented further takes it: its indentation
    -- may only have been valid because a deleted item ended the field before
    -- it, and narrowing a sibling never moves it out of its block.
    go owed carry _ _ [] = ([], carry, owed)
    go owed carry handOn narrow ((starts, i) : rest)
      | p i =
          let (notOwned, owned) = splitOwned (mergeKept carry (handOn <> itemLeading i))
              rendered = renderAll i
              handOn'
                | endsInNewline rendered == Just False = snd (lastLine owned)
                | otherwise = B.empty
              owed'
                | not starts, endsInNewline rendered == Just True = owed <> finalNewline rendered
                | otherwise = owed
              narrow'
                | starts = Just (maybe indent (narrower indent) narrow)
                | otherwise = narrow
                where
                  indent = snd (lastLine owned)
           in go owed' (Just notOwned) handOn' narrow' rest
      | otherwise =
          let (rest', carry', owed') = go B.empty Nothing B.empty Nothing rest
              l = owed <> mergeKept carry (handOn <> itemLeading i)
              l' = case narrow of
                Just n
                  | starts
                  , (whole, ind) <- lastLine l
                  , indentWidth ind > indentWidth n ->
                      whole <> n
                _ -> l
           in (setItemLeading l' i : rest', carry', owed')

    narrower a b = if indentWidth b < indentWidth a then b else a

    finalNewline bs
      | B8.pack "\r\n" `B.isSuffixOf` bs = B8.pack "\r\n"
      | otherwise = B.drop (B.length bs - 1) bs

-------------------------------------------------------------------------------
-- Building new items
-------------------------------------------------------------------------------

buildItem :: Style -> Local -> NewItem -> Item Token
buildItem style local new = case new of
  Commented cs x ->
    prependLeading
      (B.concat [localIndent local <> comment line <> styleNewline style | line <- cs])
      (buildItem style local x)
  NewField name ls -> ItemField (buildField style local name ls)
  NewSection name args children -> ItemSection (buildSection style (localIndent local) name args children)
  where
    comment line = if B.null line then "--" else "-- " <> line

buildField :: Style -> Local -> FieldName -> [ByteString] -> FieldItem Token
buildField style local name0 ls = case ls of
  [] -> FieldItem nameTok (Token "" ":" nl) (LayoutValue (Lines [] end))
  [l] -> FieldItem nameTok (Token "" ":" pad) (LayoutValue (Lines [Token "" l nl] end))
  l : rest -> case shape of
    FirstLineInline ->
      FieldItem nameTok (Token "" ":" pad) (LayoutValue (Lines (Token "" l nl : map continuation rest) end))
    FirstLineBelow ->
      FieldItem nameTok (Token "" ":" nl) (LayoutValue (Lines (map continuation (l : rest)) end))
  where
    nl = styleNewline style
    ind = localIndent local
    name = case styleNameCase style of
      AsGiven -> name0
      TitleCase -> titleCase name0
    nameTok = Token ind name ""
    end = zeroWidth ""
    col0 = indentWidth ind + indentWidth name + 1
    pad = case localAlign local of
      Just col | col > col0 -> B8.replicate (col - col0) ' '
      _ -> " "
    (shape, contIndent) = maybe (styleValueShape style, ind <> styleIndentStep style) id (localShape local)
    continuation l = Token contIndent l nl

buildSection :: Style -> ByteString -> FieldName -> [NewArg] -> [NewItem] -> SectionItem Token
buildSection style ind name args children =
  SectionItem (Token ind name nameTrailing) args' (LayoutBody (Block children' (zeroWidth "")))
  where
    nl = styleNewline style
    nameTrailing = if null args then nl else " "
    args' = zipWith arg [1 :: Int ..] args
    arg j (NewArg kind b) = Arg kind (Token "" (argText kind b) (if j == length args then nl else " "))
    childLocal = Local (ind <> styleIndentStep style) Nothing Nothing
    children' = snd (mapAccumL child (0 :: Int) children)
    child j x =
      let blanks = if j > 0 && isSectionNew x then 1 else 0
       in (j + 1, prependLeading (blankLines nl blanks) (buildItem style childLocal x))

argText :: ArgKind -> ByteString -> ByteString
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
copySpacing :: Bool -> [Item Token] -> Int -> Int
copySpacing section is k =
  case [itemSpacing i | (_, j, i) <- sortOn (\(d, _, _) -> d) candidates, j >= 1] of
    s : _ -> s
    [] -> if section && k > 0 then 1 else 0
  where
    candidates = [(distance j, j, i) | (j, i) <- zip [0 ..] is, isSection i == section]
    distance j = if j >= k then 2 * (j - k) else 2 * (k - j) - 1 :: Int
    isSection ItemSection {} = True
    isSection _ = False
    itemSpacing i = let (_, blanks, _) = splitForInsert (itemLeading i) in length blanks

-------------------------------------------------------------------------------
-- Lines in a field value
-------------------------------------------------------------------------------

-- | Replace a field's whole value.
--
-- The shape is kept: a first line on the name's line stays there, and
-- continuation lines keep their indentation. An empty value takes the shape
-- of 'styleValueShape'. Comments between the old lines are dropped, because
-- there is no old line left to attach them to; comments at the end of the
-- value (Rule 2) are kept. An inline value takes at most one line.
setValueLines :: Style -> [ByteString] -> FieldItem Token -> Either EditError (FieldItem Token)
setValueLines style new f@(FieldItem name colon value) = case value of
  InlineValue old -> case new of
    [] -> Right (FieldItem name colon (InlineValue Nothing))
    [l] ->
      Right $
        FieldItem
          name
          (if old == Nothing && B.null (tokenTrailing colon) then colon {tokenTrailing = " "} else colon)
          (InlineValue (Just (Token (maybe "" tokenLeading old) l (maybe "" tokenTrailing old))))
    _ -> Left (NoLayout "an inline value takes at most one line")
  BracedValue open (Lines old close) ->
    Right (FieldItem name colon (BracedValue open (Lines (braced old) close)))
  LayoutValue (Lines old end) -> Right $ case new of
    [] -> FieldItem name colon {tokenTrailing = if null old then tokenTrailing colon else eol} (LayoutValue (Lines [] end))
    l : rest
      | inline ->
          FieldItem
            name
            colon {tokenTrailing = if null old then padding else tokenTrailing colon}
            (LayoutValue (Lines (lastEol (Token "" l nl : map continuation rest)) end))
      | otherwise ->
          FieldItem
            name
            colon {tokenTrailing = if null old then lineEnd (tokenTrailing colon) `orIfEmpty` nl else tokenTrailing colon}
            (LayoutValue (Lines (lastEol (map continuation (l : rest))) end))
    where
      -- Whitespace already after the colon of an empty value is kept as the
      -- padding before the new first line; it is often alignment.
      padding = case fst (spanHorizontal (tokenTrailing colon)) of
        ws | B.null ws -> " "
        ws -> ws
      inline
        | null old = length new == 1 || styleValueShape style == FirstLineInline
        | otherwise = firstInline f
      contIndent
        | null old = fieldIndent f <> styleIndentStep style
        | otherwise = continuationIndent style f
      continuation l = Token contIndent l nl
      -- The end of the value's last line, which the new last line inherits:
      -- its newline, or nothing at the end of a file without one.
      eol
        | null old = lineEnd (tokenTrailing colon)
        | otherwise = lineEnd (tokenTrailing (last old))
      lastEol ts = case reverse ts of
        t : ts' -> reverse (t {tokenTrailing = eol} : ts')
        [] -> []
  where
    nl = styleNewline style
    braced old = case (old, new) of
      (_, []) -> []
      (o : _, l : rest) ->
        let lastTrailing = tokenTrailing (last old)
            firstTok = Token (tokenLeading o) l (if null rest then lastTrailing else nl)
         in firstTok : zipWith (\j x -> Token (continuationIndent style f) x (if j == length rest then lastTrailing else nl)) [1 :: Int ..] rest
      ([], l : rest) -> Token "" l (if null rest then "" else nl) : zipWith (\j x -> Token (fieldIndent f <> styleIndentStep style) x (if j == length rest then "" else nl)) [1 :: Int ..] rest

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
insertValueLine style i0 l f@(FieldItem name colon value) = case value of
  InlineValue Nothing -> setValueLines style [l] f
  InlineValue (Just _) -> Left (NoLayout "an inline value takes at most one line")
  BracedValue open (Lines old close)
    | hasNewline (tokenTrailing open) && all (hasNewline . tokenTrailing) old ->
        Right (FieldItem name colon (BracedValue open (Lines (insertAt False old) close)))
    | otherwise -> Left (NoLayout "a braced value written on one line has no layout to copy")
  LayoutValue (Lines [] _) -> setValueLines style [l] f
  LayoutValue (Lines old@(first : rest) end)
    | i == 0 && firstInline f ->
        let first' = Token (continuationIndent style f) (tokenText first) (tokenTrailing first)
         in Right (FieldItem name colon (LayoutValue (Lines (Token "" l nl : first' : rest) end)))
    | otherwise -> Right (FieldItem name colon (LayoutValue (Lines (insertAt (firstInline f) old) end)))
  where
    nl = styleNewline style
    i = max 0 (min i0 (length (valueTokens value)))
    insertAt inlineFirst old =
      let continuationAt j = j >= 0 && j < length old && not (j == 0 && inlineFirst)
          indent
            | continuationAt (i - 1) = tokenIndent (old !! (i - 1))
            | continuationAt i = tokenIndent (old !! i)
            | otherwise = continuationIndent style f
          (before, after) = splitAt i old
       in case after of
            next : after' ->
              let (notOwned, owned) = splitOwned (tokenLeading next)
               in before ++ [Token (notOwned <> indent) l nl, next {tokenLeading = owned}] ++ after'
            [] ->
              let prev = last before
               in init before
                    ++ [ prev {tokenTrailing = if hasNewline (tokenTrailing prev) then tokenTrailing prev else tokenTrailing prev <> nl}
                       , Token indent l (if hasNewline (tokenTrailing prev) then tokenTrailing prev else "")
                       ]

-- | Delete every value line whose bytes satisfy a predicate.
--
-- Comment lines directly above a deleted line go with it; comments separated
-- from it by a blank line stay. Deleting every line of a layout value leaves
-- the name and the colon with no value, which is valid syntax.
deleteValueLines :: (ByteString -> Bool) -> FieldItem Token -> FieldItem Token
deleteValueLines p f@(FieldItem name colon value)
  | not (any (p . tokenText) (valueTokens value)) = f
  | otherwise = fixFinalNewline f $ case value of
      InlineValue _ -> FieldItem name colon (InlineValue Nothing)
      BracedValue open (Lines old close) ->
        let (kept, close') = deleteLines old close
         in FieldItem name colon (BracedValue open (Lines kept close'))
      LayoutValue (Lines old end) -> case old of
        first : rest
          | firstInline f && p (tokenText first) ->
              let (kept, end') = deleteLines rest end
               in FieldItem name colon {tokenTrailing = lineEnd (tokenTrailing first)} (LayoutValue (Lines kept end'))
        _ ->
          let (kept, end') = deleteLines old end
           in FieldItem name colon (LayoutValue (Lines kept end'))
  where
    deleteLines old close =
      let (kept, carry) = go Nothing old
       in (kept, maybe close (\k -> close {tokenLeading = mergeIntoEnd k (tokenLeading close)}) carry)
    go carry [] = ([], carry)
    go carry (t : rest)
      | p (tokenText t) =
          let (notOwned, _) = splitOwned (mergeKept carry (tokenLeading t))
           in go (Just notOwned) rest
      | otherwise =
          let (rest', carry') = go Nothing rest
           in (t {tokenLeading = mergeKept carry (tokenLeading t)} : rest', carry')

-- | Whether a field's first value line is on the name's line.
firstInline :: FieldItem Token -> Bool
firstInline (FieldItem _ colon value) = not (null (valueTokens value)) && not (hasNewline (tokenTrailing colon))

-- | The indentation of a field's name.
fieldIndent :: FieldItem Token -> ByteString
fieldIndent = tokenIndent . fieldItemName

-- | The indentation for a new continuation line: an existing continuation
-- line's; else aligned under an inline first line with spaces; else, when
-- tabs or non-breaking spaces make that column ambiguous, the name's
-- indentation plus the indentation step.
continuationIndent :: Style -> FieldItem Token -> ByteString
continuationIndent style f@(FieldItem name colon value) =
  case [tokenIndent t | t <- drop (if firstInline f then 1 else 0) (valueTokens value)] of
    ind : _ -> ind
    []
      | firstInline f, B.all (\w -> w /= 0x09 && w /= 0xC2) before -> B8.replicate (indentWidth before) ' '
      | otherwise -> fieldIndent f <> styleIndentStep style
  where
    before = B.concat [tokenIndent name, tokenText name, tokenTrailing name, tokenLeading colon, tokenText colon, tokenTrailing colon]

-------------------------------------------------------------------------------
-- Sections
-------------------------------------------------------------------------------

-- | Replace a section's arguments. The first keeps the spacing the old first
-- argument had after the name (one space if there were none); the rest are
-- separated by one space. Whatever ended the header line (a comment, the
-- newline, the space before a brace) still ends it.
setSectionArgs :: [NewArg] -> SectionItem Token -> SectionItem Token
setSectionArgs new (SectionItem name args body) = case new of
  [] -> SectionItem name {tokenTrailing = headerEnd} [] body
  _ ->
    SectionItem
      name {tokenTrailing = if null args then " " else tokenTrailing name}
      (zipWith arg [1 :: Int ..] new)
      body
  where
    headerEnd = tokenTrailing (last (name : [t | Arg _ t <- args]))
    arg j (NewArg kind b) = Arg kind (Token "" (argText kind b) (if j == length new then headerEnd else " "))

-------------------------------------------------------------------------------
-- New files
-------------------------------------------------------------------------------

-- | A new file, built by the same printer edits use, so that one code path
-- decides what Lattice's output looks like.
newDocument :: Style -> [NewItem] -> Document Token
newDocument style = normalise . foldl' add (Document Nothing (Block [] (zeroWidth "")))
  where
    -- Inserting at the end of the top level cannot fail: it is a layout
    -- block, and nothing in it shares a line.
    add doc new = either (const doc) id (insertItem style Last new doc)

-------------------------------------------------------------------------------
-- Trivia helpers
-------------------------------------------------------------------------------

-- | Split leading trivia into the part that is not the item's (everything up
-- to and including the last blank line) and the part that is (the comment
-- lines directly above it, then its indentation).
splitOwned :: ByteString -> (ByteString, ByteString)
splitOwned l = B.splitAt cut l
  where
    ls = splitLines l
    ends = scanl1 (+) (map B.length ls)
    cut = case [e | (line, e) <- zip ls ends, isBlankLine line] of
      [] -> 0
      es -> last es

-- | Split leading trivia for an insertion in front of its token: the part
-- that is not the item's without its trailing blank lines, those blank
-- lines, and the part that is the item's.
splitForInsert :: ByteString -> (ByteString, [ByteString], ByteString)
splitForInsert l = (B.concat (reverse kept), reverse blanks, owned)
  where
    (notOwned, owned) = splitOwned l
    (blanks, kept) = span isBlankLine (reverse (splitLines notOwned))

-- | Join kept trivia onto a token's leading trivia, collapsing the blank
-- lines where they meet to the larger of the two runs.
mergeKept :: Maybe ByteString -> ByteString -> ByteString
mergeKept Nothing l = l
mergeKept (Just k) l = B.concat (kept ++ longer ++ rest)
  where
    (kept, blanks1) = breakEnd (splitLines k)
    (blanks2, rest) = span isBlankLine (splitLines l)
    -- On a tie, the token's own blank lines, so that nothing changes.
    longer = if length blanks1 > length blanks2 then blanks1 else blanks2
    breakEnd ls = let (bs, ks) = span isBlankLine (reverse ls) in (reverse ks, reverse bs)

-- | Join kept trivia onto the leading trivia of a block's end: blank lines
-- at the end of the kept trivia separated an item from the one before it,
-- and nothing follows them any more, so they go.
mergeIntoEnd :: ByteString -> ByteString -> ByteString
mergeIntoEnd k l = B.concat (reverse (dropWhile isBlankLine (reverse (splitLines k)))) <> l

-- | A whole line holding only horizontal whitespace.
isBlankLine :: ByteString -> Bool
isBlankLine line = hasNewline line && not (B.null nl) && B.all (\w -> w == 0x0A || w == 0x0D) nl
  where
    nl = snd (spanHorizontal line)

-- | The newline at the end of some trailing trivia, without any horizontal
-- whitespace before it; empty if there is none.
lineEnd :: ByteString -> ByteString
lineEnd = snd . B.break (\w -> w == 0x0A || w == 0x0D)

blankLines :: ByteString -> Int -> ByteString
blankLines nl n = B.concat (replicate n nl)

orIfEmpty :: ByteString -> ByteString -> ByteString
orIfEmpty a b = if B.null a then b else a

-------------------------------------------------------------------------------
-- Token helpers
-------------------------------------------------------------------------------

itemLeading :: Item Token -> ByteString
itemLeading = maybe "" tokenLeading . listToMaybe . toList

setItemLeading :: ByteString -> Item Token -> Item Token
setItemLeading l = onFirst (\t -> t {tokenLeading = l})

prependLeading :: ByteString -> Item Token -> Item Token
prependLeading p = onFirst (\t -> t {tokenLeading = p <> tokenLeading t})

onFirst :: Traversable t => (a -> a) -> t a -> t a
onFirst f = snd . mapAccumL (\first a -> (False, if first then f a else a)) True

modifyAt :: Traversable t => Int -> (a -> a) -> t a -> t a
modifyAt i f = snd . mapAccumL (\j a -> (j + 1, if j == i then f a else a)) 0

-- | The byte-order mark. It is a token, but it starts no line of its own.
bom :: ByteString
bom = B.pack [0xEF, 0xBB, 0xBF]

renderBytes :: Token -> ByteString
renderBytes (Token l t r) = B.concat [l, t, r]

renderAll :: Foldable t => t Token -> ByteString
renderAll = B.concat . map renderBytes . toList

endsInNewline :: ByteString -> Maybe Bool
endsInNewline bs = case B.unsnoc bs of
  Nothing -> Nothing
  Just (_, w) -> Just (w == 0x0A || w == 0x0D)

addNewline :: ByteString -> Token -> Token
addNewline nl t = t {tokenTrailing = tokenTrailing t <> nl}

-- | Remove the newline a token's rendering ends in, if it ends in one.
dropFinalNewline :: Token -> Token
dropFinalNewline t
  | not (B.null (tokenTrailing t)) = t {tokenTrailing = stripNl (tokenTrailing t)}
  | B.null (tokenText t) = t {tokenLeading = stripNl (tokenLeading t)}
  | otherwise = t
  where
    stripNl bs = case reverse (splitLines bs) of
      l : ls | hasNewline l -> B.concat (reverse ls) <> fst (B.break (\w -> w == 0x0A || w == 0x0D) l)
      _ -> bs

-- | After a deletion: if the old rendering did not end in a newline and the
-- new one does, the deleted item ended the file, and the token now before
-- the end of the file gives up its newline.
fixFinalNewline :: Traversable t => t Token -> t Token -> t Token
fixFinalNewline old new
  | endsInNewline (renderAll old) == Just False
  , endsInNewline (renderAll new) == Just True
  , j : _ <- reverse [j | (j, t) <- zip [0 ..] (toList new), not (B.null (renderBytes t))] =
      modifyAt j dropFinalNewline new
  | otherwise = new

-------------------------------------------------------------------------------
-- Containers
-------------------------------------------------------------------------------

blockOf :: Container c => c Token -> Block Token
blockOf c = case toListOf block c of
  b : _ -> b
  [] -> Block [] (zeroWidth "") -- every container has a block

-- | How many tokens come before the block: the byte-order mark, or a
-- section's header.
headerLength :: Container c => c Token -> Int
headerLength c = length (toList c) - length (toList (blockOf c))

-- | The indentation of a section's name; nothing for a document.
containerIndent :: Container c => c Token -> Maybe ByteString
containerIndent c = case [t | t <- take (headerLength c) (toList c), tokenText t /= bom] of
  t : _ -> Just (tokenIndent t)
  [] -> Nothing

-- | Whether each item, and then the block's end, starts its own line.
blockLineStarts :: Container c => c Token -> [Bool]
blockLineStarts c = starts ++ [endStarts]
  where
    starts = itemsAtLineStart c
    is = toListOf items c
    endStarts = case reverse (zip starts is) of
      [] -> endsInNewline (renderAll (take (headerLength c) (toList c))) /= Just False
      (s, i) : _ -> maybe s id (endsInNewline (renderAll i))
