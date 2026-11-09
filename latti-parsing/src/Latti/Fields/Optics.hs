{-# LANGUAGE RankNTypes #-}

-- |
-- Module      :  Latti.Fields.Optics
-- License     :  BSD3
--
-- Lenses and traversals into a 'Document', van Laarhoven style: they need
-- only @base@, and they work unchanged with @lens@, or with @optics@ through
-- @traversalVL@. No type synonyms are exported, so nothing clashes with
-- either. Like @Cabal-syntax@'s @*.Lens@ modules, this module is meant to be
-- imported qualified:
--
-- > import qualified Latti.Fields.Optics as L
--
-- Three things to know (see @EXACT.md@ §7):
--
-- * /Every match, in source order./ Names repeat freely, so a lookup by name
--   is a filter, never a key:
--   @L.sectionsNamed \"library\" [] . L.fieldsNamed \"build-depends\"@ visits
--   every field named @build-depends@ directly inside every section named
--   @library@ with no arguments.
--
-- * /Direct children only./ A field inside a nested section (one named @if@,
--   say) is reached through that section. A traversal over every item at
--   every depth would overlap with itself, which is not lawful; 'universe'
--   covers read-only walks instead.
--
-- * /Filtering traversals are lawful only if the update keeps the match./ An
--   update through 'fieldsNamed', 'sectionsNamed' or 'sectionsWhere' must not
--   change what it matched on. Renaming goes through 'itemNameToken'.
module Latti.Fields.Optics
  ( -- * Containers
    Container (..)
  , blockOf
  , items
  , fields
  , sections
  , trivia

    -- * Matching by name
  , fieldsNamed
  , sectionsNamed
  , sectionsWhere

    -- * Tokens
  , itemNameToken
  , fieldNameToken
  , sectionNameToken
  , valueLines
  , valueLineAt
  , sectionArgs
  , text
  , kind

    -- * Read-only walks
  , universe

    -- * Helpers
    -- | What Lattice needs without depending on @lens@. Effectful updates
    -- need none: a traversal applied to an 'Either'-returning function is the
    -- effectful update.
  , over
  , set
  , toListOf
  ) where

import Data.ByteString (ByteString)
import Data.Functor.Const (Const (..))
import Data.Functor.Identity (Identity (..))
import Data.Monoid (Endo (..))
import Latti.Fields.Field (FieldName, SectionArg (..), getName, mkName)
import Latti.Fields.Syntax

-------------------------------------------------------------------------------
-- Containers
-------------------------------------------------------------------------------

-- | Something that holds a sequence of items: the document, or a section.
--
-- In a section the sequence follows the header (and the opening brace, in a
-- braced body); in a document it is the whole document, byte-order mark
-- included.
class Traversable c => Container c where
  block :: forall f ann. Functor f => ([Child ann (Item ann)] -> f [Child ann (Item ann)]) -> c ann -> f (c ann)

  -- | Whether the sequence starts a line: it does in a document, and does
  -- not in a section, where it follows the header or the opening brace.
  blockStartsLine :: c ann -> Bool

  -- | Whether the sequence is closed by a brace.
  blockBraced :: c ann -> Bool

instance Container Document where
  block f (Document cs) = Document <$> f cs
  blockStartsLine _ = True
  blockBraced _ = False

-- | Either body kind.
instance Container SectionItem where
  block f (SectionItem ind name header body) = SectionItem ind name header <$> case body of
    LayoutBody cs -> LayoutBody <$> f cs
    BracedBody (Braced open cs close after) -> (\cs' -> BracedBody (Braced open cs' close after)) <$> f cs
  blockStartsLine _ = False
  blockBraced s = case sectionItemBody s of
    BracedBody {} -> True
    LayoutBody {} -> False

-- | The sequence of a container.
blockOf :: Container c => c ann -> [Child ann (Item ann)]
blockOf c = getConst (block Const c)

-- | The items directly in a container.
items :: forall c f ann. (Container c, Applicative f) => (Item ann -> f (Item ann)) -> c ann -> f (c ann)
items f = block (traverse (traverseChild pure f))

-- | The trivia tokens directly in a container: the whitespace, newlines and
-- comments among its items.
trivia :: forall c f ann. (Container c, Applicative f) => (ann -> f ann) -> c ann -> f (c ann)
trivia f = block (traverse (traverseChild f pure))

-- | The fields directly in a container.
fields :: forall c f ann. (Container c, Applicative f) => (FieldItem ann -> f (FieldItem ann)) -> c ann -> f (c ann)
fields f = items $ \i -> case i of
  ItemField x -> ItemField <$> f x
  _ -> pure i

-- | The sections directly in a container.
sections :: forall c f ann. (Container c, Applicative f) => (SectionItem ann -> f (SectionItem ann)) -> c ann -> f (c ann)
sections f = items $ \i -> case i of
  ItemSection x -> ItemSection <$> f x
  _ -> pure i

-------------------------------------------------------------------------------
-- Matching by name
-------------------------------------------------------------------------------

-- | The fields directly in a container with the given name, compared
-- case-insensitively as 'mkName' does.
fieldsNamed :: forall c f. (Container c, Applicative f) => FieldName -> (FieldItem Token -> f (FieldItem Token)) -> c Token -> f (c Token)
fieldsNamed name f = fields $ \x ->
  if sameName name (fieldItemName x) then f x else pure x

-- | The sections directly in a container with the given name, compared as by
-- 'fieldsNamed', and the given arguments, compared as the bytes
-- 'Latti.Fields.Parser.readFields' would return (quotes stripped).
sectionsNamed :: forall c f. (Container c, Applicative f) => FieldName -> [ByteString] -> (SectionItem Token -> f (SectionItem Token)) -> c Token -> f (c Token)
sectionsNamed name args = sectionsWhere $ \s ->
  sameName name (sectionItemName s) && [argBytes t | t <- sectionItemHeader s, argKind (tokenKind t)] == args
  where
    argBytes a = case argSectionArg a of
      SecArgName _ b -> b
      SecArgStr _ b -> b
      SecArgOther _ b -> b

-- | The sections directly in a container that satisfy a predicate.
sectionsWhere :: forall c f. (Container c, Applicative f) => (SectionItem Token -> Bool) -> (SectionItem Token -> f (SectionItem Token)) -> c Token -> f (c Token)
sectionsWhere p f = sections $ \s -> if p s then f s else pure s

sameName :: FieldName -> Token -> Bool
sameName name tok = getName (mkName () name) == getName (mkName () (tokenText tok))

-------------------------------------------------------------------------------
-- Tokens
-------------------------------------------------------------------------------

-- | The name token of an item.
itemNameToken :: forall f ann. Functor f => (ann -> f ann) -> Item ann -> f (Item ann)
itemNameToken f (ItemField x) = ItemField <$> fieldNameToken f x
itemNameToken f (ItemSection x) = ItemSection <$> sectionNameToken f x

-- | The name token of a field.
fieldNameToken :: forall f ann. Functor f => (ann -> f ann) -> FieldItem ann -> f (FieldItem ann)
fieldNameToken f (FieldItem ind name bc colon value) = (\n -> FieldItem ind n bc colon value) <$> f name

-- | The name token of a section.
sectionNameToken :: forall f ann. Functor f => (ann -> f ann) -> SectionItem ann -> f (SectionItem ann)
sectionNameToken f (SectionItem ind name header body) = (\n -> SectionItem ind n header body) <$> f name

-- | The tokens of a field's value lines, in place. The number of lines does
-- not change; for that, see "Latti.Fields.Edit".
valueLines :: forall f. Applicative f => (Token -> f Token) -> FieldItem Token -> f (FieldItem Token)
valueLines f (FieldItem ind name bc colon value) = FieldItem ind name bc colon <$> case value of
  LayoutValue ts -> LayoutValue <$> traverse line ts
  BracedValue t (Braced open ts close after) -> (\ts' -> BracedValue t (Braced open ts' close after)) <$> traverse line ts
  InlineValue ts -> InlineValue <$> traverse line ts
  where
    line t = if tokenKind t == Line then f t else pure t

-- | The value line at an index, if there is one.
valueLineAt :: forall f. Applicative f => Int -> (Token -> f Token) -> FieldItem Token -> f (FieldItem Token)
valueLineAt i f x = runIndexing (valueLines step x) 0
  where
    step a = Indexing $ \j -> (j + 1, if j == i then f a else pure a)

-- | The argument tokens of a section, in place.
sectionArgs :: forall f. Applicative f => (Token -> f Token) -> SectionItem Token -> f (SectionItem Token)
sectionArgs f (SectionItem ind name header body) = (\h -> SectionItem ind name h body) <$> traverse arg header
  where
    arg t = if argKind (tokenKind t) then f t else pure t

-- | A token's text.
text :: forall f. Functor f => (ByteString -> f ByteString) -> Token -> f Token
text f (Token k t) = Token k <$> f t

-- | A token's kind.
kind :: forall f. Functor f => (Kind -> f Kind) -> Token -> f Token
kind f (Token k t) = (`Token` t) <$> f k

-------------------------------------------------------------------------------
-- Read-only walks
-------------------------------------------------------------------------------

-- | Every item in a container at every depth, in source order: each item
-- before the items inside it.
universe :: Container c => c Token -> [Item Token]
universe = concatMap go . toListOf items
  where
    go i@(ItemSection s) = i : universe s
    go i = [i]

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

-- | Update everything a lens or traversal focuses on.
over :: ((a -> Identity b) -> s -> Identity t) -> (a -> b) -> s -> t
over l f = runIdentity . l (Identity . f)

-- | Set everything a lens or traversal focuses on.
set :: ((a -> Identity b) -> s -> Identity t) -> b -> s -> t
set l b = over l (const b)

-- | Everything a lens or traversal focuses on, in order.
toListOf :: ((a -> Const (Endo [a]) a) -> s -> Const (Endo [a]) s) -> s -> [a]
toListOf l s = appEndo (getConst (l (\a -> Const (Endo (a :))) s)) []

-------------------------------------------------------------------------------
-- Indexing
-------------------------------------------------------------------------------

-- | An applicative that numbers the foci of a traversal as it goes, so that
-- 'valueLineAt' can pick one out while staying a traversal.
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
