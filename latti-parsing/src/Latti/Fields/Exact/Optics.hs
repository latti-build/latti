{-# LANGUAGE RankNTypes #-}

-- |
-- Module      :  Latti.Fields.Exact.Optics
-- License     :  BSD3
--
-- Lenses and traversals into a 'Document', van Laarhoven style: they need
-- only @base@, and they work unchanged with @lens@, or with @optics@ through
-- @traversalVL@. No type synonyms are exported, so nothing clashes with
-- either. Like @Cabal-syntax@'s @*.Lens@ modules, this module is meant to be
-- imported qualified:
--
-- > import qualified Latti.Fields.Exact.Optics as L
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
module Latti.Fields.Exact.Optics
  ( -- * Containers
    Container (..)
  , items
  , fields
  , sections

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
  , leading
  , trailing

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
import Latti.Fields.Exact.Syntax
import Latti.Fields.Field (FieldName, SectionArg (..), getName, mkName)

-------------------------------------------------------------------------------
-- Containers
-------------------------------------------------------------------------------

-- | Something that holds a block of items: the document, or a section.
--
-- The block comes last among a container's tokens, after the byte-order
-- mark or the section's header; edits rely on that.
class Traversable c => Container c where
  block :: forall f ann. Functor f => (Block ann -> f (Block ann)) -> c ann -> f (c ann)

instance Container Document where
  block f (Document bom b) = Document bom <$> f b

-- | Either body kind.
instance Container SectionItem where
  block f (SectionItem name args body) = SectionItem name args <$> case body of
    LayoutBody b -> LayoutBody <$> f b
    BracedBody open b -> BracedBody open <$> f b

-- | The items directly in a container.
items :: forall c f ann. (Container c, Applicative f) => (Item ann -> f (Item ann)) -> c ann -> f (c ann)
items f = block (\(Block is end) -> (`Block` end) <$> traverse f is)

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
  sameName name (sectionItemName s) && map argBytes (sectionItemArgs s) == args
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
fieldNameToken f (FieldItem name colon value) = (\n -> FieldItem n colon value) <$> f name

-- | The name token of a section.
sectionNameToken :: forall f ann. Functor f => (ann -> f ann) -> SectionItem ann -> f (SectionItem ann)
sectionNameToken f (SectionItem name args body) = (\n -> SectionItem n args body) <$> f name

-- | The tokens of a field's value lines, in place. The number of lines does
-- not change; for that, see "Latti.Fields.Exact.Edit".
valueLines :: forall f ann. Applicative f => (ann -> f ann) -> FieldItem ann -> f (FieldItem ann)
valueLines f (FieldItem name colon value) = FieldItem name colon <$> case value of
  LayoutValue ls -> LayoutValue <$> linesTokensL ls
  BracedValue open ls -> BracedValue open <$> linesTokensL ls
  InlineValue l -> InlineValue <$> traverse f l
  where
    linesTokensL (Lines ts end) = (`Lines` end) <$> traverse f ts

-- | The value line at an index, if there is one.
valueLineAt :: forall f ann. Applicative f => Int -> (ann -> f ann) -> FieldItem ann -> f (FieldItem ann)
valueLineAt i f x = runIndexing (valueLines step x) 0
  where
    step a = Indexing $ \j -> (j + 1, if j == i then f a else pure a)

-- | The arguments of a section.
sectionArgs :: forall f ann. Applicative f => (Arg ann -> f (Arg ann)) -> SectionItem ann -> f (SectionItem ann)
sectionArgs f (SectionItem name args body) = (\as -> SectionItem name as body) <$> traverse f args

-- | A token's text.
text :: forall f. Functor f => (ByteString -> f ByteString) -> Token -> f Token
text f (Token l t r) = (\t' -> Token l t' r) <$> f t

-- | A token's leading trivia.
leading :: forall f. Functor f => (ByteString -> f ByteString) -> Token -> f Token
leading f (Token l t r) = (\l' -> Token l' t r) <$> f l

-- | A token's trailing trivia.
trailing :: forall f. Functor f => (ByteString -> f ByteString) -> Token -> f Token
trailing f (Token l t r) = Token l t <$> f r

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
