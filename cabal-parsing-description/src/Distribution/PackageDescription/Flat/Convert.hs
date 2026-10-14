{-# LANGUAGE PackageImports #-}

-- | The boundary between this repository's field parser and @Cabal-syntax@.
--
-- @latti-parsing@ and @Cabal-syntax@ define structurally identical AST types
-- (in "Latti.Fields.Field" and "Distribution.Fields.Field"), and
-- @Cabal-syntax@'s field grammars are written against its own. So somebody has
-- to translate, once, at the seam.
-- This module is that seam, and it is the only place in this package that
-- mentions both sets of types.
module Distribution.PackageDescription.Flat.Convert
  ( toCabalFields
  , toCabalWarnings
  , toCabalPosition
  ) where

import Data.List (intercalate)
import qualified Data.List.NonEmpty as NE
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe)

import qualified "latti-parsing" Latti.Fields.Field as Flat
import qualified "latti-parsing" Latti.Fields.Parser as Flat
import qualified "latti-parsing" Latti.Fields.Position as Flat

import Distribution.Fields
  ( Field (..)
  , FieldLine (..)
  , Name (..)
  , PWarnType (..)
  , PWarning (..)
  , SectionArg (..)
  )
import Distribution.Parsec (Position (..))

-- | Retype a parsed field tree. A structural map; the payload 'ByteString's are
-- shared, not copied.
toCabalFields :: [Flat.Field Flat.Position] -> [Field Position]
toCabalFields = map field
  where
    field (Flat.Field n ls) = Field (name n) (map line ls)
    field (Flat.Section n args fs) = Section (name n) (map arg args) (map field fs)

    name (Flat.Name p bs) = Name (toCabalPosition p) bs
    line (Flat.FieldLine p bs) = FieldLine (toCabalPosition p) bs

    arg (Flat.SecArgName p bs) = SecArgName (toCabalPosition p) bs
    arg (Flat.SecArgStr p bs) = SecArgStr (toCabalPosition p) bs
    arg (Flat.SecArgOther p bs) = SecArgOther (toCabalPosition p) bs

toCabalPosition :: Flat.Position -> Position
toCabalPosition (Flat.Position row col) = Position row col

-- | Turn the lexer's warnings into @Cabal-syntax@ 'PWarning's, as
-- @Cabal-syntax@'s @toPWarnings@ does. Warnings of the same type are coalesced
-- into a single 'PWarning' listing all positions, in the order of
-- 'Flat.LexWarningType'; 'Flat.LexBraces' is dropped entirely, because it is
-- informational only.
--
-- This lives here, not in @latti-parsing@, because 'PWarning' and its
-- classification belong to the package-description layer: the field layer
-- only reports what it saw.
toCabalWarnings :: [Flat.LexWarning] -> [PWarning]
toCabalWarnings =
  mapMaybe (uncurry toWarning)
    . Map.toList
    . Map.fromListWith (flip (<>)) -- fromListWith gives existing element first.
    . map (\(Flat.LexWarning t p) -> (t, pure p))
  where
    toWarning Flat.LexWarningBOM poss =
      Just $ warning PWTLexBOM poss "Byte-order mark found at the beginning of the file"
    toWarning Flat.LexWarningNBSP poss =
      Just $ warning PWTLexNBSP poss $ "Non breaking spaces at " ++ intercalate ", " (NE.toList $ fmap Flat.showPos poss)
    toWarning Flat.LexWarningTab poss =
      Just $ warning PWTLexTab poss $ "Tabs used as indentation at " ++ intercalate ", " (NE.toList $ fmap Flat.showPos poss)
    toWarning Flat.LexInconsistentIndentation poss =
      Just $ warning PWTInconsistentIndentation poss $ "Inconsistent indentation. Indentation jumps at lines " ++ intercalate ", " (NE.toList $ fmap (show . Flat.positionRow) poss)
    toWarning Flat.LexBraces _ =
      Nothing

    warning ty poss = PWarning ty (toCabalPosition (NE.head poss))
