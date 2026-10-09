{-# LANGUAGE DeriveTraversable #-}
{-# LANGUAGE OverloadedStrings #-}

-- |
-- Module      :  Latti.Fields.Exact.Syntax
-- License     :  BSD3
--
-- A lossless syntax tree for the fields format: every byte of a file belongs
-- to exactly one 'Token', so rendering a parsed file gives back the input byte
-- for byte. See @EXACT.md@ for the design.
--
-- The tree types take the token type as a parameter. Every constructor lists
-- its fields in source order, and the derived 'Foldable' visits tokens in
-- source order; 'render' depends on that invariant.
--
-- The names deliberately differ from "Latti.Fields.Field"'s 'Field', 'Name'
-- and 'FieldLine', so both modules can be imported together.
module Latti.Fields.Exact.Syntax
  ( -- * Tokens
    Token (..)
  , zeroWidth

    -- * The tree
  , Document (..)
  , Block (..)
  , Item (..)
  , FieldItem (..)
  , Value (..)
  , Lines (..)
  , SectionItem (..)
  , Body (..)
  , Arg (..)
  , ArgKind (..)

    -- * Rendering
  , render
  , renderToken

    -- * Projections
    -- | What 'Latti.Fields.Parser.readFields' would have produced, minus
    -- positions.
  , documentFields
  , itemField
  , itemName
  , argSectionArg
  , lineBytes
  , valueTokens
  , bodyBlock
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import Data.ByteString.Builder (Builder, byteString, toLazyByteString)
import qualified Data.ByteString.Lazy as BL
import Latti.Fields.Field (Field (..), FieldLine (..), FieldName, SectionArg (..), getName, mkName)

-------------------------------------------------------------------------------
-- Tokens
-------------------------------------------------------------------------------

-- | A token, with the trivia it owns.
--
-- Trivia is whitespace, newlines, comments and the BOM: the bytes between
-- tokens. Which token owns which trivia is fixed by the ownership rules of
-- @EXACT.md@ §4. For anything 'Latti.Fields.Exact.Parse.parseDocument' or
-- 'Latti.Fields.Exact.Edit.normalise' returns:
--
-- * 'tokenText' contains no newline, and is empty exactly for the zero-width
--   tokens (block ends, value ends and end of file);
-- * 'tokenTrailing' is horizontal whitespace, then optionally a comment, then
--   optionally one newline;
-- * 'tokenLeading' is zero or more whole trivia lines, then horizontal
--   whitespace. The end-of-file token's may instead end in a partial line,
--   and the other zero-width tokens' have no partial line at all.
data Token = Token
  { tokenLeading :: !ByteString
  -- ^ whole trivia lines above, then the indentation
  , tokenText :: !ByteString
  -- ^ the token's exact source bytes
  , tokenTrailing :: !ByteString
  -- ^ the rest of its line, through the newline
  }
  deriving (Eq, Show)

-- | A zero-width token owning the given leading trivia.
zeroWidth :: ByteString -> Token
zeroWidth l = Token l B.empty B.empty

-------------------------------------------------------------------------------
-- The tree
-------------------------------------------------------------------------------

-- | A whole file.
data Document ann = Document
  { documentBom :: !(Maybe ann)
  , documentBlock :: !(Block ann)
  -- ^ ends in the end-of-file token
  }
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A list of items and the token that closes it: the zero-width end of a
-- layout body, the @}@ of a braced one, or end of file at the top level.
data Block ann = Block
  { blockItems :: [Item ann]
  , blockEnd :: ann
  }
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A field or a section.
data Item ann
  = ItemField !(FieldItem ann)
  | ItemSection !(SectionItem ann)
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A field: its name, its colon, and its value.
data FieldItem ann = FieldItem
  { fieldItemName :: ann
  , fieldItemColon :: ann
  , fieldItemValue :: Value ann
  }
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A field value, in one of the three styles the grammar allows.
data Value ann
  = -- | The field starts its own line; any number of lines.
    LayoutValue (Lines ann)
  | -- | @{@, then lines ending in @}@.
    BracedValue ann (Lines ann)
  | -- | A non-layout context: at most one line, running to the next brace.
    InlineValue (Maybe ann)
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | Field lines and the token that closes them: zero-width for a layout
-- value, @}@ for a braced one.
data Lines ann = Lines
  { linesTokens :: [ann]
  , linesEnd :: ann
  }
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A section: its name, its arguments, and its body.
data SectionItem ann = SectionItem
  { sectionItemName :: ann
  , sectionItemArgs :: [Arg ann]
  , sectionItemBody :: Body ann
  }
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A section body.
data Body ann
  = -- | The block ends in a zero-width token.
    LayoutBody (Block ann)
  | -- | @{@, then a block ending in @}@.
    BracedBody ann (Block ann)
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A section argument. An 'ArgString' keeps its quotes in the token text.
data Arg ann = Arg !ArgKind ann
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | How the lexer classified a section argument; the three constructors of
-- 'SectionArg'.
data ArgKind
  = -- | an identifier or something that looks like a number
    ArgName
  | -- | a quoted string
    ArgString
  | -- | anything else: operators and parentheses
    ArgOther
  deriving (Eq, Ord, Show, Enum, Bounded)

-------------------------------------------------------------------------------
-- Rendering
-------------------------------------------------------------------------------

-- | The file a document stands for. For a document from
-- 'Latti.Fields.Exact.Parse.parseDocument', exactly the bytes it was parsed
-- from.
render :: Document Token -> ByteString
render = BL.toStrict . toLazyByteString . foldMap renderToken

-- | A token's bytes: its leading trivia, its text, its trailing trivia.
renderToken :: Token -> Builder
renderToken (Token l t r) = byteString l <> byteString t <> byteString r

-------------------------------------------------------------------------------
-- Projections
-------------------------------------------------------------------------------

-- | The fields 'Latti.Fields.Parser.readFields' would have returned, without
-- positions.
documentFields :: Document Token -> [Field ()]
documentFields = map itemField . blockItems . documentBlock

-- | One item as a 'Field'.
itemField :: Item Token -> Field ()
itemField (ItemField (FieldItem name _ value)) =
  Field (mkName () (tokenText name)) [FieldLine () (lineBytes l) | l <- valueTokens value]
itemField (ItemSection (SectionItem name args body)) =
  Section
    (mkName () (tokenText name))
    (map argSectionArg args)
    (map itemField (blockItems (bodyBlock body)))

-- | An item's name, lower-cased exactly as 'mkName' does.
itemName :: Item Token -> FieldName
itemName (ItemField f) = getName (mkName () (tokenText (fieldItemName f)))
itemName (ItemSection s) = getName (mkName () (tokenText (sectionItemName s)))

-- | An argument as a 'SectionArg'. A quoted string loses its quotes; escapes
-- stay as written, as they do in 'Latti.Fields.Parser.readFields'.
argSectionArg :: Arg Token -> SectionArg ()
argSectionArg (Arg kind tok) = case kind of
  ArgName -> SecArgName () t
  ArgString -> SecArgStr () (B.drop 1 (B.take (B.length t - 1) t))
  ArgOther -> SecArgOther () t
  where
    t = tokenText tok

-- | The bytes of a field line: its token's text.
lineBytes :: Token -> ByteString
lineBytes = tokenText

-- | The tokens of a value's lines, without the braces or the end token.
valueTokens :: Value ann -> [ann]
valueTokens (LayoutValue ls) = linesTokens ls
valueTokens (BracedValue _ ls) = linesTokens ls
valueTokens (InlineValue l) = maybe [] pure l

-- | The block of a section body, whichever its style.
bodyBlock :: Body ann -> Block ann
bodyBlock (LayoutBody b) = b
bodyBlock (BracedBody _ b) = b
