-- |
-- Module      :  Latti.Fields.SpanTree
-- License     :  BSD3
--
-- The parser's internal tree, and its two projections.
--
-- The grammar in "Latti.Fields.Grammar" builds this tree and nothing else.
-- It records every token the way the lexer found it, which is more than
-- 'Field' keeps: where the colon of each field is, where each brace is, and
-- whether a value or a body was written in layout style, in braces, or
-- inline. 'Latti.Fields.Parser.readFields' projects the tree to 'Field'
-- ('toField'); 'Latti.Fields.Exact.Parse.parseDocument' projects it to a
-- lossless 'Document' ('toDocument'). Having one tree and two projections is
-- what keeps the two entry points from drifting apart.
--
-- Every token's start is recorded as a 'Pos'. Its end is not: a name, a field
-- line and a section argument are exact slices of the input (a quoted
-- argument is its contents plus the two quotes), and a colon or a brace is
-- one byte, so the end follows from the start and the bytes. That keeps the
-- tree no larger than it has to be on 'readFields'' hot path.
module Latti.Fields.SpanTree
  ( Elem (..)
  , toField
  , toDocument
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import Data.Foldable (toList)
import Data.Traversable (mapAccumL)
import Latti.Fields.Exact.Ownership (assign, refill, withRoles)
import Latti.Fields.Exact.Syntax (Arg (..), ArgKind (..), Block (..), Document (..), FieldItem (..), Item (..), Lines (..), SectionItem (..), Token)
import qualified Latti.Fields.Exact.Syntax as X
import Latti.Fields.Field
import Latti.Fields.FlatParse (Pos (..))

-- | A field or a section, with the style its value or body is written in.
--
-- The styles are constructors of their own, rather than a field holding a
-- separate value type, so that the tree costs one node per element, as
-- 'Field' does.
data Elem
  = -- | A field in layout style: the name starts its own line, and the value
    -- may run over any number of lines. The name, the start of the colon,
    -- the lines.
    ELayoutField !(Name Pos) !Pos [FieldLine Pos]
  | -- | A field in brace style: the name, the colon, the open brace, the
    -- lines, the close brace.
    EBracedField !(Name Pos) !Pos !Pos [FieldLine Pos] !Pos
  | -- | A field in a non-layout context: its value is at most one line,
    -- running to the next brace. The name, the colon, the line.
    EInlineField !(Name Pos) !Pos !(Maybe (FieldLine Pos))
  | -- | A section in layout style: the name, the arguments, and the elements
    -- indented under the name.
    ELayoutSection !(Name Pos) [SectionArg Pos] [Elem]
  | -- | A section in brace style: the name, the arguments, the open brace,
    -- the elements, the close brace.
    EBracedSection !(Name Pos) [SectionArg Pos] !Pos [Elem] !Pos

-- | Forget everything 'Field' does not record, resolving positions on the
-- way.
toField :: (Pos -> a) -> Elem -> Field a
toField f e = case e of
  ELayoutField name _ ls -> field name ls
  EBracedField name _ _ ls _ -> field name ls
  EInlineField name _ l -> field name (maybe [] pure l)
  ELayoutSection name args es -> section name args es
  EBracedSection name args _ es _ -> section name args es
  where
    field name ls = Field (fmap f name) (map (fmap f) ls)
    section name args es = Section (fmap f name) (map (fmap f) args) (map (toField f) es)

-- | Where a token of the document comes from.
data Piece
  = -- | a slice of the input: its offset from the start, and its length
    Slice !Int !Int
  | -- | the byte-order mark, which is not part of the parsed input
    Bom
  | -- | a zero-width end of a layout value or body
    End

-- | The lossless document: every token sliced from the input, with the gaps
-- between them shared out by the ownership rules.
--
-- The arguments are those of 'Latti.Fields.Grammar.Parsed': whether there
-- was a byte-order mark, the input without it, and the tree.
toDocument :: Bool -> ByteString -> [Elem] -> Document Token
toDocument hasBom input elems = refill shape (assign entries B.empty)
  where
    len = B.length input
    off (Pos p) = len - p
    slice s n = B.take n (B.drop s input)

    shape =
      Document
        (if hasBom then Just Bom else Nothing)
        (Block (map item elems) (Slice len 0))

    entries = snd (mapAccumL entry 0 (toList (withRoles shape)))
    entry prevEnd (role, piece) = case piece of
      Slice s n -> (s + n, (role, slice prevEnd (s - prevEnd), slice s n))
      Bom -> (prevEnd, (role, B.empty, B.pack [0xEF, 0xBB, 0xBF]))
      End -> (prevEnd, (role, B.empty, B.empty))

    item e = case e of
      ELayoutField name colon ls ->
        field name colon (X.LayoutValue (Lines (map line ls) End))
      EBracedField name colon open ls close ->
        field name colon (X.BracedValue (oneByte open) (Lines (map line ls) (oneByte close)))
      EInlineField name colon l ->
        field name colon (X.InlineValue (fmap line l))
      ELayoutSection name args es ->
        section name args (X.LayoutBody (Block (map item es) End))
      EBracedSection name args open es close ->
        section name args (X.BracedBody (oneByte open) (Block (map item es) (oneByte close)))
    field name colon value = ItemField (FieldItem (nameAt name) (oneByte colon) value)
    section name args body = ItemSection (SectionItem (nameAt name) (map arg args) body)

    -- A name, a field line and an unquoted argument are exactly the bytes the
    -- lexer took; a quoted argument is its contents and the two quotes.
    nameAt (Name p x) = Slice (off p) (B.length x)
    line (FieldLine p x) = Slice (off p) (B.length x)
    arg (SecArgName p x) = Arg ArgName (Slice (off p) (B.length x))
    arg (SecArgStr p x) = Arg ArgString (Slice (off p) (B.length x + 2))
    arg (SecArgOther p x) = Arg ArgOther (Slice (off p) (B.length x))
    oneByte p = Slice (off p) 1
