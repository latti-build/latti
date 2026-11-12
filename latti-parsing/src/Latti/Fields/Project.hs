{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE TupleSections #-}

-- |
-- Module      :  Latti.Fields.Project
-- License     :  BSD3
--
-- The projection of the lossless tree to what @Cabal-syntax@ returns:
-- @['Field' 'Position']@, and the lexer warnings.
--
-- The parser records nothing on the side; both come from the tree. Positions
-- come from counting bytes and newline tokens, with the column correction
-- that the Alex lexer applies after a run of indentation holding
-- non-breaking spaces. Warnings come from the trivia tokens and the braces:
-- the byte-order mark, the indentation runs with tabs or non-breaking
-- spaces, the blank lines with non-breaking spaces, and the open braces;
-- inconsistent indentation comes from the fields' positions.
--
-- What counts, and where it is reported, follows the Alex rules exactly
-- (see "Latti.Fields.Lexer"); the differential test against @Cabal-syntax@
-- is what keeps it so. In particular, the original reports nothing for the
-- whitespace after the last token of a file, because it only ever lexes
-- that in a lookahead it then discards.
module Latti.Fields.Project
  ( projectFields
  ) where

import Data.Text (Text)
import Latti.Fields.Bytes (countByte, elemByte, lengthBytes)
import Latti.Fields.Field (Field (..), FieldLine (..), SectionArg (..), mkName, nameAnn)
import Latti.Fields.Lexer (LexWarning (..), LexWarningType (..))
import Latti.Fields.Position (Position (..), positionCol)
import Latti.Fields.Syntax hiding (children)

-- | The fields and the warnings of a parsed document.
--
-- One walk over the tree does everything: it counts bytes and lines, so
-- that every syntax token gets its position; it follows the lexer's
-- start-of-line rules over the trivia, collecting the warnings and applying
-- the column corrections; and it builds the fields.
projectFields :: Document Token -> ([Field Position], [LexWarning])
projectFields (Document cs) = (fields, warnings)
  where
    (hasBom, cs') = case cs of
      Trivia (Token Bom _) : rest -> (True, rest)
      _ -> (False, cs)
    -- Offsets count from the start of the input without its byte-order
    -- mark, as the lexer's positions do.
    (_, st, fields) = children 0 start cs'
    warnings =
      [LexWarning LexWarningBOM (Position 1 1) | hasBom]
        ++ reverse (stWarnings st)
        ++ checkIndentation fields []

-- | The state of the walk: where the lexer's start-of-line rules stand,
-- where the current line is, and what has been collected, most recent
-- first.
data St = St
  { stBol :: !Bool
  -- ^ at a line start, in the lexer's sense: after a newline, or after a
  -- comment line or a brace that the start-of-line rules took
  , stPending :: !(Maybe (Int, Token))
  -- ^ a run of whitespace at a line start, not yet classified
  , stLine :: !Int
  -- ^ the current row, from 1
  , stLineStart :: !Int
  -- ^ the offset of the current line's first byte
  , stCorrection :: !Int
  -- ^ how many columns to shift left, after an indentation run on this
  -- line that held non-breaking spaces
  , stWarnings :: [LexWarning]
  , stProvisional :: [LexWarning]
  -- ^ warnings since the last syntax token; the original reports nothing
  -- after the last token of a file, because it only ever lexes that in a
  -- lookahead it then discards
  }

start :: St
start = St True Nothing 1 0 0 [] []

-- | The position of an offset on the current line.
position :: St -> Int -> Position
position st o = Position (stLine st) (o - stLineStart st + 1 - stCorrection st)
{-# INLINE position #-}

-- | A sequence of children.
children :: Int -> St -> [Child Token (Item Token)] -> (Int, St, [Field Position])
children !o !st cs = case cs of
  [] -> (o, st, [])
  Trivia t : rest -> let (o', st') = trivia o st t in children o' st' rest
  Node i : rest ->
    let (o', st', f) = item o st i
        (o'', st'', fs) = children o' st' rest
     in (o'', st'', f : fs)

-- | One item.
item :: Int -> St -> Item Token -> (Int, St, Field Position)
item !o !st i = case i of
  ItemField (FieldItem ind name bc colon value) ->
    let (o1, st1) = tokens o st ind
        (o2, st2) = syntax o1 st1 name
        (o3, st3) = tokens o2 st2 bc
        (o4, st4) = syntax o3 st3 colon
        (o5, st5, ls) = case value of
          LayoutValue ts -> valueLines False o4 st4 ts
          BracedValue t (Braced open ts close after) ->
            let (a, sa) = tokens o4 st4 t
                (b, sb) = syntax a sa open
                (c, sc, ls') = valueLines True b sb ts
                (d, sd) = syntax c sc close
                (e, se) = tokens d sd after
             in (e, se, ls')
          InlineValue ts -> valueLines True o4 st4 ts
     in (o5, st5, Field (mkName (position st2 o1) (tokenText name)) ls)
  ItemSection (SectionItem ind name header body) ->
    let (o1, st1) = tokens o st ind
        (o2, st2) = syntax o1 st1 name
        (o3, st3, args) = headerTokens o2 st2 header
        (o4, st4, fs) = case body of
          LayoutBody cs -> children o3 st3 cs
          BracedBody (Braced open cs close after) ->
            let (a, sa) = syntax o3 st3 open
                (b, sb, fs') = children a sa cs
                (c, sc) = syntax b sb close
                (d, sd) = tokens c sc after
             in (d, sd, fs')
     in (o4, st4, Section (mkName (position st2 o1) (tokenText name)) args fs)

-- | The tokens of a value: the field lines, with their positions.
valueLines :: Bool -> Int -> St -> [Token] -> (Int, St, [FieldLine Position])
valueLines braces = go
  where
    go !o !st ts = case ts of
      [] -> (o, st, [])
      t : rest
        | tokenKind t == Line ->
            let (o', st') = syntaxLine braces o st t
                (o'', st'', ls) = go o' st' rest
             in (o'', st'', FieldLine (position st' o) (tokenText t) : ls)
        | otherwise -> let (o', st') = trivia o st t in go o' st' rest

-- | The tokens of a header: the arguments, with their positions.
headerTokens :: Int -> St -> [Token] -> (Int, St, [SectionArg Position])
headerTokens !o !st ts = case ts of
  [] -> (o, st, [])
  t : rest
    | argKind (tokenKind t) ->
        let (o', st') = syntax o st t
            (o'', st'', as) = headerTokens o' st' rest
            pos = position st' o
            arg = case argSectionArg t of
              SecArgName _ b -> SecArgName pos b
              SecArgStr _ b -> SecArgStr pos b
              SecArgOther _ b -> SecArgOther pos b
         in (o'', st'', arg : as)
    | otherwise -> let (o', st') = trivia o st t in headerTokens o' st' rest

tokens :: Int -> St -> [Token] -> (Int, St)
tokens !o !st ts = case ts of
  [] -> (o, st)
  t : rest -> let (o', st') = trivia o st t in tokens o' st' rest

-------------------------------------------------------------------------------
-- The lexer's start-of-line rules
--
-- At a line start the lexer looks at the run of whitespace and what follows
-- it. A run holding a non-breaking space is always indentation. Otherwise a
-- comment or a brace after it makes it the whitespace of a comment line or
-- of a brace at the line start, which leaves the mode unchanged; a newline
-- makes the line blank; anything else makes it indentation, checked for
-- tabs and non-breaking spaces, except inside a brace-delimited field value.
-------------------------------------------------------------------------------

advance :: Int -> Token -> Int
advance o t = o + lengthBytes (tokenText t)
{-# INLINE advance #-}

-- | A trivia token, or a brace, which the start-of-line rules may take.
trivia :: Int -> St -> Token -> (Int, St)
trivia !o !st t = (o', st')
  where
    o' = advance o t
    st' = case tokenKind t of
      Newline -> (blank st) {stBol = True, stPending = Nothing, stLine = stLine st + 1, stLineStart = o', stCorrection = 0}
      Space
        | stBol st -> st {stPending = Just (o, t)}
        | otherwise -> st {stBol = False, stPending = Nothing}
      Comment
        | stBol st && plainRun st -> st {stPending = Nothing}
        | stBol st -> (indentation st) {stBol = False, stPending = Nothing}
        | otherwise -> st
      OpenBrace
        | stBol st && plainRun st -> (commit (warn LexBraces (maybe o fst (stPending st)) st)) {stPending = Nothing}
        | stBol st -> let st1 = indentation st in (commit (warn LexBraces o st1)) {stBol = False, stPending = Nothing}
        | otherwise -> commit (warn LexBraces o st)
      CloseBrace
        | stBol st && plainRun st -> (commit st) {stPending = Nothing}
        | stBol st -> (commit (indentation st)) {stBol = False, stPending = Nothing}
        | otherwise -> commit st
      Bom -> st {stBol = True, stPending = Nothing}
      _ -> syntaxState st

-- | A syntax token other than a field line.
syntax :: Int -> St -> Token -> (Int, St)
syntax !o !st t = case tokenKind t of
  OpenBrace -> trivia o st t
  CloseBrace -> trivia o st t
  _ -> (advance o t, syntaxState st)

-- | A field line, which inside braces is not checked for its indentation.
syntaxLine :: Bool -> Int -> St -> Token -> (Int, St)
syntaxLine braces !o !st t
  | braces && stBol st = (advance o t, (commit st) {stBol = False, stPending = Nothing})
  | otherwise = (advance o t, syntaxState st)

-- | The state once a syntax token is reached: a pending run was its
-- indentation, and the warnings so far count.
syntaxState :: St -> St
syntaxState st
  | stBol st = (commit (indentation st)) {stBol = False, stPending = Nothing}
  | otherwise = commit st

-- | Spaces and tabs only: the run a comment line or a brace rule takes.
plainRun :: St -> Bool
plainRun st = maybe True (\(_, t) -> not (hasNbsp (tokenText t))) (stPending st)

-- | A blank line: a non-breaking space in it is warned about, at the line
-- start, and nothing is corrected.
blank :: St -> St
blank st = case stPending st of
  Just (o, t) | hasNbsp (tokenText t) -> warn LexWarningNBSP o st
  _ -> st

-- | A run consumed as indentation: tabs first, then non-breaking spaces,
-- both at the line start, and the columns after the run shift left by
-- one per non-breaking space.
indentation :: St -> St
indentation st = case stPending st of
  Nothing -> st
  Just (o, t) ->
    let text = tokenText t
        nbsp = countByte 0xC2 text
        withTab = if elemByte 0x09 text then warn LexWarningTab o st else st
        withNbsp = if nbsp > 0 then warn LexWarningNBSP o withTab else withTab
     in withNbsp {stCorrection = nbsp}

warn :: LexWarningType -> Int -> St -> St
warn ty o st = st {stProvisional = LexWarning ty (position st o) : stProvisional st}

-- | A syntax token was reached: the warnings since the last one count.
commit :: St -> St
commit st = case stProvisional st of
  [] -> st
  ps -> st {stWarnings = ps ++ stWarnings st, stProvisional = []}

hasNbsp :: Text -> Bool
hasNbsp = elemByte 0xC2

-------------------------------------------------------------------------------
-- Indentation
-------------------------------------------------------------------------------

-- | Check (recursively) that all fields inside a block are indented the same.
--
-- We have to do this as a post-processing check.
-- As the parser uses indentOfAtLeast approach, we don't know what is the "correct"
-- indentation for following fields.
--
-- To catch during parsing we would need to parse first field/section of a section
-- and then parse the following ones (softly) requiring the exactly the same indentation.
checkIndentation :: [Field Position] -> [LexWarning] -> [LexWarning]
checkIndentation [] = id
checkIndentation (Field name _ : fs') = checkIndentation' (nameAnn name) fs'
checkIndentation (Section name _ fs : fs') = checkIndentation fs . checkIndentation' (nameAnn name) fs'

-- | We compare adjacent fields to reduce the amount of reported indentation warnings.
checkIndentation' :: Position -> [Field Position] -> [LexWarning] -> [LexWarning]
checkIndentation' _ [] = id
checkIndentation' pos (Field name _ : fs') = checkIndentation'' pos (nameAnn name) . checkIndentation' (nameAnn name) fs'
checkIndentation' pos (Section name _ fs : fs') = checkIndentation'' pos (nameAnn name) . checkIndentation fs . checkIndentation' (nameAnn name) fs'

-- | Check that positions' columns are the same.
checkIndentation'' :: Position -> Position -> [LexWarning] -> [LexWarning]
checkIndentation'' a b
  | positionCol a == positionCol b = id
  | otherwise = (LexWarning LexInconsistentIndentation b :)
