{-# LANGUAGE OverloadedStrings #-}

-- | Pre-1.2 cabal files, which had no sections at all.
--
-- Before @cabal-version: 1.2@ a package description was one flat list of
-- fields: the library's fields sat among the package's own, and each
-- @executable: name@ field started an executable whose fields ran until the
-- next one. This module rewrites that shape into the sectioned one so that the
-- rest of the parser only ever sees modern syntax.
module Distribution.PackageDescription.Flat.OldSyntax
  ( Syntax (..)
  , desugar
  , sectionSyntaxVersion
  ) where

import qualified Data.ByteString as B
import Data.List (partition)

import Distribution.CabalSpecVersion (CabalSpecVersion (..))
import Distribution.FieldGrammar (fieldGrammarKnownFieldList)
import Distribution.Fields (Field (..), FieldLine (..), FieldName, Name (..), SectionArg (..))
import Distribution.PackageDescription.FieldGrammar (libraryFieldGrammar)
import Distribution.Types.LibraryName (LibraryName (..))

-- | Which of the two shapes a file turned out to have.
data Syntax = OldSyntax | NewSyntax
  deriving (Eq, Show)

-- | The first spec version that requires section syntax. Below it, section
-- syntax draws a warning; at or above it, the absence of sections does.
sectionSyntaxVersion :: CabalSpecVersion
sectionSyntaxVersion = CabalSpecV1_2

-- | Rewrite a section-less field list into sections.
--
-- A file counts as old-syntax only if it has no sections whatsoever; anything
-- else is left alone.
desugar :: [Field ann] -> (Syntax, [Field ann])
desugar fs = case traverse asPlainField fs of
  Nothing -> (NewSyntax, fs)
  Just flat -> (OldSyntax, rewrite flat)
  where
    asPlainField (Field name ls) = Just (name, ls)
    asPlainField Section{} = Nothing

-- | The rewrite proper. Three groups come out of the flat list:
--
-- * the package's own fields, which stay at the top level;
-- * the library's fields, which become a @library@ section;
-- * everything from the first @executable@ field onwards, which becomes one
--   @executable@ section per such field.
--
-- @build-depends@ is the awkward one: it was a global field then and is a
-- component field now, so it is copied into every section produced.
rewrite :: [(Name ann, [FieldLine ann])] -> [Field ann]
rewrite fields =
  map toField packageFields ++ librarySection ++ executableSections
  where
    (beforeExes, exeFields) = break (isNamed "executable") fields
    (packageFields, libraryFields') = partition (not . isLibraryField) beforeExes
    (buildDepends, libraryFields) = partition (isNamed "build-depends") libraryFields'

    librarySection = case libraryFields of
      [] -> []
      (Name pos _, _) : _ ->
        [Section (Name pos "library") [] (map toField (buildDepends ++ libraryFields))]

    executableSections = unfoldExes exeFields

    unfoldExes [] = []
    unfoldExes ((Name pos _, ls) : rest) =
      Section
        (Name pos "executable")
        [SecArgName pos (trim (fieldLinesToBS ls))]
        (map toField (buildDepends ++ own))
        : unfoldExes rest'
      where
        (own, rest') = break (isNamed "executable") rest

    toField (name, ls) = Field name ls

    isNamed n (Name _ n', _) = n == n'
    isLibraryField (Name _ n, _) = n `elem` libraryFieldNames

-- | The field names a @library@ section understands, taken straight from its
-- grammar so the two cannot drift apart.
libraryFieldNames :: [FieldName]
libraryFieldNames = fieldGrammarKnownFieldList (libraryFieldGrammar LMainLibName)

fieldLinesToBS :: [FieldLine ann] -> B.ByteString
fieldLinesToBS = B.intercalate "\n" . map (\(FieldLine _ bs) -> bs)

trim :: B.ByteString -> B.ByteString
trim = B.dropWhileEnd isSpace . B.dropWhile isSpace
  where
    isSpace = (== 32)
