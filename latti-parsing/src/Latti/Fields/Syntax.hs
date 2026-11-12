{-# LANGUAGE DeriveTraversable #-}

-- |
-- Module      :  Latti.Fields.Syntax
-- License     :  BSD3
--
-- The lossless syntax tree for the fields format, and what the parser
-- builds: every byte of a file belongs to exactly one 'Token', trivia
-- (whitespace, newlines, comments, the byte-order mark) included, so
-- rendering a parsed file gives back the input byte for byte. See
-- @EXACT.md@ for the design.
--
-- The tree is typed: the node types below pin the shape, and the token type
-- is a parameter. Every constructor lists its fields in source order, and the
-- derived 'Foldable' visits tokens in source order; 'render' depends on that
-- invariant. Trivia tokens are children of the node that spans them, in
-- sequence with the syntax tokens: a node begins at its first syntax token
-- and ends at its last, except that an item also holds the whitespace in
-- front of its name and runs on to the end of its last line, and a layout
-- block holds the comment lines indented past its name (@EXACT.md@, the
-- placement rules).
--
-- The names deliberately differ from "Latti.Fields.Field"'s 'Field', 'Name'
-- and 'FieldLine', so both modules can be imported together.
module Latti.Fields.Syntax
  ( -- * Tokens
    Token (..)
  , Kind (..)
  , isTrivia
  , argKind

    -- * The tree
  , Document (..)
  , Child (..)
  , traverseChild
  , Item (..)
  , FieldItem (..)
  , Value (..)
  , Braced (..)
  , traverseBraced
  , SectionItem (..)
  , Body (..)

    -- * Rendering
  , render
  , renderTokens

    -- * Projections
    -- | What 'Latti.Fields.Parser.readFields' would have produced, minus
    -- positions.
  , documentFields
  , itemField
  , itemName
  , itemIndent
  , argSectionArg
  , valueLineTokens
  , bodyChildren
  , nodes
  , children
  ) where

import Data.Text (Text)
import qualified Data.Text as T
import Latti.Fields.Bytes (dropBytes, lengthBytes, takeBytes)
import Data.Foldable (toList)
import Data.Traversable (fmapDefault, foldMapDefault)
import Latti.Fields.Field (Field (..), FieldLine (..), FieldName, SectionArg (..), getName, mkName)

-------------------------------------------------------------------------------
-- Tokens
-------------------------------------------------------------------------------

-- | A token: its kind, and its exact source text. For a parsed document the
-- text is a slice of the input; parsing copies nothing.
--
-- Invariants, for anything 'Latti.Fields.Parser.parseDocument' or
-- 'Latti.Fields.Edit.normalise' returns:
--
-- * no token is empty, and only a 'Newline' contains a newline;
-- * a 'Space' is a maximal run: two are never adjacent;
-- * a 'Comment' starts with @--@ and runs to the end of its line.
data Token = Token
  { tokenKind :: !Kind
  , tokenText :: !Text
  }
  deriving (Eq, Ord, Show)

-- | What a token is.
data Kind
  = -- | a field or section name, as spelled
    Name
  | -- | a section argument: an identifier, or something that looks like a
    -- number
    ArgName
  | -- | a section argument: a quoted string, quotes included
    ArgString
  | -- | a section argument: anything else, operators and parentheses
    ArgOther
  | Colon
  | OpenBrace
  | CloseBrace
  | -- | a field line, as the lexer takes it: no newline
    Line
  | -- | a run of spaces, tabs and non-breaking spaces
    Space
  | -- | one line ending: @\\n@, @\\r\\n@ or @\\r@
    Newline
  | -- | from @--@ to the end of the line, newline excluded
    Comment
  | -- | the three bytes of the byte-order mark
    Bom
  deriving (Eq, Ord, Show, Enum, Bounded)

-- | Whether a kind is trivia: whitespace, a newline, a comment or the
-- byte-order mark.
isTrivia :: Kind -> Bool
isTrivia k = case k of
  Space -> True
  Newline -> True
  Comment -> True
  Bom -> True
  _ -> False

-- | Whether a kind is a section argument.
argKind :: Kind -> Bool
argKind k = case k of
  ArgName -> True
  ArgString -> True
  ArgOther -> True
  _ -> False

-------------------------------------------------------------------------------
-- The tree
-------------------------------------------------------------------------------

-- | A whole file: everything in it. The byte-order mark, if any, is the
-- first child.
newtype Document tok = Document {documentChildren :: [Child tok (Item tok)]}
  deriving (Eq, Show)

instance Functor Document where
  fmap = fmapDefault

instance Foldable Document where
  foldMap = foldMapDefault

instance Traversable Document where
  traverse f (Document cs) = Document <$> traverse (traverseChild f (traverse f)) cs

-- | One child of a sequence: a trivia token, or a node.
--
-- There are no 'Functor' or 'Foldable' instances: a child holds tokens on
-- both sides, and the tree's instances visit them all through
-- 'traverseChild'.
data Child tok a
  = Trivia tok
  | Node a
  deriving (Eq, Show)

-- | Visit a trivia token with one function and a node with the other.
traverseChild :: Functor f => (tok -> f tok') -> (a -> f b) -> Child tok a -> f (Child tok' b)
traverseChild f _ (Trivia t) = Trivia <$> f t
traverseChild _ g (Node a) = Node <$> g a

-- | A field or a section.
data Item tok
  = ItemField !(FieldItem tok)
  | ItemSection !(SectionItem tok)
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A field: its indentation, its name, its colon, and its value.
data FieldItem tok = FieldItem
  { fieldItemIndent :: [tok]
  -- ^ the 'Space' directly in front of the name, if any
  , fieldItemName :: tok
  -- ^ 'Name'
  , fieldItemBeforeColon :: [tok]
  -- ^ 'Space' tokens; usually none
  , fieldItemColon :: tok
  -- ^ 'Colon'
  , fieldItemValue :: Value tok
  -- ^ everything after the colon
  }
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A field value, in one of the three styles the grammar allows.
data Value tok
  = -- | The field starts its own line: 'Line' and trivia tokens, any number
    -- of lines.
    LayoutValue [tok]
  | -- | The trivia between the colon and @{@; then @{@, 'Line' and trivia
    -- tokens, @}@.
    BracedValue [tok] (Braced tok [tok])
  | -- | A non-layout context: at most one 'Line', with the trivia in front
    -- of it, which may hold newlines and comments, since that line may start
    -- on a later line; empty if there is no line.
    InlineValue [tok]
  deriving (Eq, Show)

instance Functor Value where
  fmap = fmapDefault

instance Foldable Value where
  foldMap = foldMapDefault

instance Traversable Value where
  traverse f v = case v of
    LayoutValue ts -> LayoutValue <$> traverse f ts
    BracedValue ts b -> BracedValue <$> traverse f ts <*> traverseBraced f (traverse f) b
    InlineValue ts -> InlineValue <$> traverse f ts

-- | Something between braces, and the rest of the closing brace's line.
data Braced tok a = Braced
  { bracedOpen :: tok
  -- ^ 'OpenBrace'
  , bracedInside :: a
  , bracedClose :: tok
  -- ^ 'CloseBrace'
  , bracedAfter :: [tok]
  -- ^ the trivia after the closing brace on its line, short of the newline
  }
  deriving (Eq, Show)

-- | Visit the braces and what follows them with one function and what is
-- between them with the other, in source order.
traverseBraced :: Applicative f => (tok -> f tok') -> (a -> f b) -> Braced tok a -> f (Braced tok' b)
traverseBraced f g (Braced open inside close after) = Braced <$> f open <*> g inside <*> f close <*> traverse f after

-- | A section: its indentation, its name, its header, and its body.
data SectionItem tok = SectionItem
  { sectionItemIndent :: [tok]
  -- ^ the 'Space' directly in front of the name, if any
  , sectionItemName :: tok
  -- ^ 'Name'
  , sectionItemHeader :: [tok]
  -- ^ the argument tokens and the trivia among and after them, up to the
  -- body: up to @{@ for a braced body, and up to the newline that ends the
  -- header line for a layout body
  , sectionItemBody :: Body tok
  }
  deriving (Eq, Show, Functor, Foldable, Traversable)

-- | A section body.
data Body tok
  = -- | The items under the name. If there are any, the list starts with the
    -- newline that ends the header line.
    LayoutBody [Child tok (Item tok)]
  | -- | @{@, items, @}@.
    BracedBody (Braced tok [Child tok (Item tok)])
  deriving (Eq, Show)

instance Functor Body where
  fmap = fmapDefault

instance Foldable Body where
  foldMap = foldMapDefault

instance Traversable Body where
  traverse f b = case b of
    LayoutBody cs -> LayoutBody <$> traverse (traverseChild f (traverse f)) cs
    BracedBody br -> BracedBody <$> traverseBraced f (traverse (traverseChild f (traverse f))) br

-------------------------------------------------------------------------------
-- Rendering
-------------------------------------------------------------------------------

-- | The file a document stands for. For a document from
-- 'Latti.Fields.Parser.parseDocument', exactly the text it was parsed from.
render :: Document Token -> Text
render = renderTokens

-- | The text of any part of the tree: its tokens' texts, in order.
renderTokens :: Foldable t => t Token -> Text
renderTokens = T.concat . map tokenText . toList

-------------------------------------------------------------------------------
-- Projections
-------------------------------------------------------------------------------

-- | The fields 'Latti.Fields.Parser.readFields' would have returned, without
-- positions.
documentFields :: Document Token -> [Field ()]
documentFields = map itemField . nodes . documentChildren

-- | One item as a 'Field'.
itemField :: Item Token -> Field ()
itemField (ItemField f) =
  Field (mkName () (tokenText (fieldItemName f))) [FieldLine () (tokenText l) | l <- valueLineTokens (fieldItemValue f)]
itemField (ItemSection s) =
  Section
    (mkName () (tokenText (sectionItemName s)))
    [argSectionArg t | t <- sectionItemHeader s, argKind (tokenKind t)]
    (map itemField (nodes (bodyChildren (sectionItemBody s))))

-- | An item's name, lower-cased exactly as 'mkName' does.
itemName :: Item Token -> FieldName
itemName (ItemField f) = getName (mkName () (tokenText (fieldItemName f)))
itemName (ItemSection s) = getName (mkName () (tokenText (sectionItemName s)))

-- | An argument token as a 'SectionArg'. A quoted string loses its quotes;
-- escapes stay as written, as they do in 'Latti.Fields.Parser.readFields'.
-- Any other token is treated as 'SecArgOther'.
argSectionArg :: Token -> SectionArg ()
argSectionArg (Token kind t) = case kind of
  ArgName -> SecArgName () t
  ArgString -> SecArgStr () (dropBytes 1 (takeBytes (lengthBytes t - 1) t))
  _ -> SecArgOther () t

-- | The 'Line' tokens of a value, in order.
valueLineTokens :: Value Token -> [Token]
valueLineTokens v = [t | t <- toList v, tokenKind t == Line]

-- | An item's indentation: the space in front of its name, or nothing.
itemIndent :: Item Token -> Text
itemIndent (ItemField f) = T.concat (map tokenText (fieldItemIndent f))
itemIndent (ItemSection s) = T.concat (map tokenText (sectionItemIndent s))

-- | The children of a section body, whichever its style.
bodyChildren :: Body tok -> [Child tok (Item tok)]
bodyChildren (LayoutBody cs) = cs
bodyChildren (BracedBody (Braced _ cs _ _)) = cs

-- | The nodes among some children, in order.
nodes :: [Child tok a] -> [a]
nodes cs = [a | Node a <- cs]

-- | Children from a list of tokens: the ones of the given kind are nodes,
-- the rest trivia.
children :: Kind -> [Token] -> [Child Token Token]
children k = map (\t -> if tokenKind t == k then Node t else Trivia t)
