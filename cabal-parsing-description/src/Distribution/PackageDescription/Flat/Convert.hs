{-# LANGUAGE PackageImports #-}

-- | The boundary between this repository's field parser and @Cabal-syntax@.
--
-- @cabal-parsing@ and @Cabal-fields@ define structurally identical AST types in
-- identically named modules, and @Cabal-syntax@'s field grammars are written
-- against @Cabal-fields@'. So somebody has to translate, once, at the seam.
-- This module is that seam, and it is the only place in this package that
-- mentions both sets of types.
module Distribution.PackageDescription.Flat.Convert
  ( toCabalFields
  , toCabalWarnings
  , toCabalPosition
  ) where

import qualified "cabal-parsing" Distribution.Fields.Field as Flat
import qualified "cabal-parsing" Distribution.Fields.LexerMonad as Flat
import qualified "cabal-parsing" Distribution.Fields.Position as Flat
import qualified "cabal-parsing" Distribution.Fields.Warning as Flat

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

-- | Retype the lexer's warnings, going through @cabal-parsing@'s own
-- 'Flat.toPWarnings' so that the coalescing and the message wording stay in one
-- place.
toCabalWarnings :: [Flat.LexWarning] -> [PWarning]
toCabalWarnings = map warning . Flat.toPWarnings
  where
    warning (Flat.PWarning ty p msg) = PWarning (warnType ty) (toCabalPosition p) msg

    -- 'Flat.toPWarnings' only ever produces these four.
    warnType Flat.PWTLexBOM = PWTLexBOM
    warnType Flat.PWTLexNBSP = PWTLexNBSP
    warnType Flat.PWTLexTab = PWTLexTab
    warnType Flat.PWTInconsistentIndentation = PWTInconsistentIndentation
    warnType _ = PWTOther
