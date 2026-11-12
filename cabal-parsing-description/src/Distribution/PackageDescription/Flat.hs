{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE PackageImports #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Parsing a @.cabal@ file into a 'GenericPackageDescription'.
--
-- This is a drop-in replacement for @Distribution.PackageDescription.Parsec@
-- that reads its fields with this repository's parser, @latti-parsing@, instead of
-- @Cabal-syntax@'s, and reimplements everything between the field list and the
-- finished package description. The field grammars themselves come from
-- @Cabal-syntax@; a few fields have value parsers of this package's own
-- ("Distribution.PackageDescription.Flat.Values").
--
-- The pipeline, which the original interleaves and this module does not:
--
-- 1. 'patchQuirks' rewrites a handful of known-broken published files.
-- 2. The input is checked for invalid UTF-8, and repaired if need be.
-- 3. 'scanSpecVersion' reads @cabal-version@ off the first line, if it is
--    there, because the value decides how the rest is parsed.
-- 4. The field parser produces @[Field Position]@, which is retyped for
--    @Cabal-syntax@ (see "Distribution.PackageDescription.Flat.Convert").
-- 5. Pre-1.2 files are desugared into sections.
-- 6. The leading fields become the 'PackageDescription' via its grammar.
-- 7. The sections become @['Stanza']@, and those are assembled.
-- 8. The internal-dependency rewrite for old spec versions, then two
--    whole-package checks: every flag used is defined, and @custom-setup@ is
--    present where it is required.
module Distribution.PackageDescription.Flat
  ( -- * Package descriptions
    parseGenericPackageDescription
  , parseGenericPackageDescriptionMaybe

    -- ** Parsing
  , ParseResult
  , runParseResult
  , PSource (..)
  , withSource

    -- * New-style spec-version
  , scanSpecVersion

    -- ** Supplementary build information
  , parseHookedBuildInfo
  ) where

import Control.DeepSeq (deepseq)
import Control.Monad (unless, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import qualified Data.Text.Encoding.Error as T
import Data.List (intercalate)
import qualified Data.Map.Strict as Map
import Data.Maybe (isNothing, listToMaybe)
import qualified Data.Set as Set
import Data.Word (Word8)

import qualified "latti-parsing" Latti.Fields.Parser as Flat

import Distribution.CabalSpecVersion
import Distribution.Compat.Newtype (unpack')
import Distribution.FieldGrammar (parseFieldGrammar, takeFields)
import Distribution.FieldGrammar.Newtypes (SpecVersion (..))
import Distribution.FieldGrammar.Parsec (NamelessField (..))
import Distribution.Fields (Field (..), Name (..), PWarnType (..))
import Distribution.Fields.ParseResult
import Distribution.PackageDescription
import Distribution.PackageDescription.Configuration (freeVars, transformAllBuildInfos)
import Distribution.PackageDescription.FieldGrammar
import Distribution.PackageDescription.Quirks (patchQuirks)
import Distribution.Parsec (Position (..), parsec, simpleParsecBS)
import Distribution.Pretty (prettyShow)
import Distribution.Utils.Generic (breakMaybe, fromUTF8BS, toUTF8BS, unfoldrM, validateUTF8)
import Distribution.Version (Version, mkVersion, versionNumbers)

import qualified Distribution.Compat.NonEmptySet as NES
import Distribution.FieldGrammar (runFieldParser)

import Distribution.PackageDescription.Flat.Convert (toCabalFields, toCabalPosition, toCabalWarnings)
import Distribution.PackageDescription.Flat.OldSyntax (Syntax (..), desugar, sectionSyntaxVersion)
import Distribution.PackageDescription.Flat.Sections (Stanza (..), parseFieldsOf, parseStanzas)

-------------------------------------------------------------------------------
-- Entry points
-------------------------------------------------------------------------------

-- | Parse a @.cabal@ file.
parseGenericPackageDescription :: B.ByteString -> ParseResult src GenericPackageDescription
parseGenericPackageDescription input = do
  setCabalSpecVersion scannedVersion
  scanned <- checkScannedVersion scannedVersion

  case Flat.readFields' (decoded repaired) of
    Left err -> parseFatalFailure (toCabalPosition (Flat.errorPosition err)) (show err)
    Right (fields, lexWarnings) -> do
      when patched $ parseWarning zeroPos PWTQuirkyCabalFile "Legacy cabal file"
      parseWarnings (toCabalWarnings lexWarnings)
      -- UTF-8 was checked in the prepass above; from here parsing is lenient.
      for_ invalidUtf8 $ \offset ->
        parseWarning zeroPos PWTUTF $ "UTF8 encoding problem at byte offset " ++ show offset
      build scanned (toCabalFields fields)
  where
    (patched, patchedInput) = patchQuirks input
    scannedVersion = scanSpecVersion patchedInput
    invalidUtf8 = validateUTF8 patchedInput
    repaired = case invalidUtf8 of
      Nothing -> patchedInput
      Just _ -> toUTF8BS (fromUTF8BS patchedInput)

    for_ Nothing _ = pure ()
    for_ (Just a) f = f a

-- | Bytes as the text @latti-parsing@ reads. This package takes what
-- @Cabal-syntax@ takes, so nothing is refused here: a byte that starts no
-- well-formed sequence becomes U+FFFD. A @.cabal@ file reaches this
-- already repaired, as cabal repairs it, and is decoded as it is.
decoded :: B.ByteString -> T.Text
decoded = T.decodeUtf8With T.lenientDecode

-- | 'Maybe' variant of 'parseGenericPackageDescription'.
parseGenericPackageDescriptionMaybe :: B.ByteString -> Maybe GenericPackageDescription
parseGenericPackageDescriptionMaybe =
  either (const Nothing) Just . snd . runParseResult . parseGenericPackageDescription

-- | A @cabal-version@ read off the first line is rejected right away if this
-- release cannot handle it: everything downstream branches on the value, so
-- there is nothing useful to say about a file from the future.
checkScannedVersion :: Maybe Version -> ParseResult src (Maybe CabalSpecVersion)
checkScannedVersion Nothing = pure Nothing
checkScannedVersion (Just v) = case cabalSpecFromVersionDigits (versionNumbers v) of
  Just csv -> pure (Just csv)
  Nothing ->
    parseFatalFailure zeroPos $
      "Unsupported cabal format version in cabal-version field: "
        ++ prettyShow v
        ++ ".\n"
        ++ cabalFormatVersionsDesc

-- See haskell/cabal#4899
cabalFormatVersionsDesc :: String
cabalFormatVersionsDesc =
  "Current cabal-version values are listed at https://cabal.readthedocs.io/en/stable/file-format-changelog.html."

-------------------------------------------------------------------------------
-- Fields to package description
-------------------------------------------------------------------------------

-- | The parse proper, once the bytes are fields.
build :: Maybe CabalSpecVersion -> [Field Position] -> ParseResult src GenericPackageDescription
build scanned fields0 = do
  let (syntax, fields1) = desugar fields0
      (headerFields, sectionFields) = takeFields fields1

  specVer <- resolveSpecVersion scanned headerFields
  setCabalSpecVersion (Just (mkVersion (cabalSpecToVersionDigits specVer)))

  pd <- parseFieldGrammar specVer headerFields packageDescriptionFieldGrammar
  checkSpecVersionAgreement specVer pd
  warnAboutSyntax syntax pd

  stanzas <- parseStanzas specVer sectionFields
  gpd <- assemble pd stanzas

  let gpd' = resolveInternalDependencies specVer gpd
  checkFlagsAreDefined gpd'
  checkCustomSetupIsDeclared gpd'

  -- As in Cabal-syntax, whose nothunks test fails without it: the result
  -- would keep thunks, which are thought to raise the solver's peak memory.
  gpd' `deepseq` pure gpd'

-- | @cabal-version@ from the first-line scan if it was there, from the field
-- otherwise, and 1.0 if it is absent altogether.
resolveSpecVersion
  :: Maybe CabalSpecVersion
  -> Map.Map B.ByteString [NamelessField Position]
  -> ParseResult src CabalSpecVersion
resolveSpecVersion (Just v) _ = pure v
resolveSpecVersion Nothing headerFields =
  case lastOf (Map.lookup "cabal-version" headerFields) of
    Nothing -> pure CabalSpecV1_0
    Just (MkNamelessField pos fls) -> do
      -- The grammar parses this value again later and warns then, so keep this
      -- pass quiet. Parse it at 1.24: new enough for @||@ and @&&@, old enough
      -- to still allow @-any@.
      v <-
        withoutWarnings $
          unpack' SpecVersion <$> runFieldParser pos parsec CabalSpecV1_24 fls
      when (v >= CabalSpecV2_2) $
        parseFailure pos $
          "cabal-version should be at the beginning of the file starting with spec version 2.2.\n"
            ++ cabalFormatVersionsDesc
      pure v
  where
    lastOf = (>>= listToMaybe . reverse)

-- | The scanner and the grammar must agree; if they do not, one of them has a
-- bug and the file's meaning is anybody's guess.
checkSpecVersionAgreement :: CabalSpecVersion -> PackageDescription -> ParseResult src ()
checkSpecVersionAgreement specVer pd =
  unless (specVer == specVersion pd) $
    parseFailure zeroPos $
      "Scanned and parsed cabal-versions don't match "
        ++ prettyShow (SpecVersion specVer)
        ++ " /= "
        ++ prettyShow (SpecVersion (specVersion pd))

-- | Section syntax and @cabal-version@ should agree about which era this is.
warnAboutSyntax :: Syntax -> PackageDescription -> ParseResult src ()
warnAboutSyntax NewSyntax pd
  | specVersion pd < sectionSyntaxVersion =
      parseWarning zeroPos PWTNewSyntax $
        "A package using section syntax must specify at least\n'cabal-version: >= 1.2'."
warnAboutSyntax OldSyntax pd
  | specVersion pd >= sectionSyntaxVersion =
      parseWarning zeroPos PWTOldSyntax $
        "A package using 'cabal-version: "
          ++ prettyShow (SpecVersion (specVersion pd))
          ++ "' must use section syntax. See the Cabal user guide for details."
warnAboutSyntax _ _ = pure ()

-------------------------------------------------------------------------------
-- Assembling the stanzas
-------------------------------------------------------------------------------

-- | Put the parsed stanzas into a 'GenericPackageDescription'.
--
-- A left fold over the list, in file order, with the components appended in the
-- order they appeared. The only thing to check here is that there is at most
-- one main library; the rest is checked where it was parsed or by the
-- whole-package checks below.
assemble :: PackageDescription -> [Stanza] -> ParseResult src GenericPackageDescription
assemble pd stanzas = do
  mapM_ reportDuplicateMainLib (drop 1 [p | StanzaMainLib p _ <- stanzas])
  pure (reverseComponents (foldl add start stanzas))
  where
    start = emptyGenericPackageDescription {packageDescription = pd}

    add gpd stanza = case stanza of
      -- A duplicate main library is an error, already reported; keeping the
      -- last of them matches what Cabal-syntax leaves behind.
      StanzaMainLib _ tree -> gpd {condLibrary = Just tree}
      StanzaSubLib n tree -> gpd {condSubLibraries = (n, tree) : condSubLibraries gpd}
      StanzaForeignLib n tree -> gpd {condForeignLibs = (n, tree) : condForeignLibs gpd}
      StanzaExecutable n tree -> gpd {condExecutables = (n, tree) : condExecutables gpd}
      StanzaTestSuite n tree -> gpd {condTestSuites = (n, tree) : condTestSuites gpd}
      StanzaBenchmark n tree -> gpd {condBenchmarks = (n, tree) : condBenchmarks gpd}
      StanzaFlag flag -> gpd {genPackageFlags = flag : genPackageFlags gpd}
      StanzaSourceRepo repo ->
        gpd
          { packageDescription =
              (packageDescription gpd)
                {sourceRepos = sourceRepos (packageDescription gpd) ++ [repo]}
          }
      StanzaSetupBuildInfo sbi ->
        gpd {packageDescription = (packageDescription gpd) {setupBuildInfo = Just sbi}}

    -- The fold prepends; put everything back in file order.
    reverseComponents gpd =
      gpd
        { condSubLibraries = reverse (condSubLibraries gpd)
        , condForeignLibs = reverse (condForeignLibs gpd)
        , condExecutables = reverse (condExecutables gpd)
        , condTestSuites = reverse (condTestSuites gpd)
        , condBenchmarks = reverse (condBenchmarks gpd)
        , genPackageFlags = reverse (genPackageFlags gpd)
        }

    reportDuplicateMainLib pos =
      parseFailure
        pos
        "Multiple main libraries; have you forgotten to specify a name for an internal library?"

-------------------------------------------------------------------------------
-- Whole-package checks
-------------------------------------------------------------------------------

-- | Every flag mentioned in a condition must be declared.
checkFlagsAreDefined :: GenericPackageDescription -> ParseResult src ()
checkFlagsAreDefined gpd =
  unless (used `Set.isSubsetOf` defined) $
    parseFailure zeroPos $
      "These flags are used without having been defined: "
        ++ intercalate ", " [unFlagName f | f <- Set.toList (used `Set.difference` defined)]
  where
    defined = Set.fromList (map flagName (genPackageFlags gpd))
    used = Set.fromList (concatMap freeVars' (allCondTrees gpd))

    freeVars' (AnyCondTree t) = t

-- | The flags named in the conditions of every conditional tree in the
-- package.
--
-- @Cabal-syntax@ reaches these with a traversal lens; enumerating the fields is
-- both shorter and easier to check against the record.
allCondTrees :: GenericPackageDescription -> [AnyCondTree]
allCondTrees gpd =
  concat
    [ [AnyCondTree (freeVars t) | Just t <- [condLibrary gpd]]
    , [AnyCondTree (freeVars t) | (_, t) <- condSubLibraries gpd]
    , [AnyCondTree (freeVars t) | (_, t) <- condForeignLibs gpd]
    , [AnyCondTree (freeVars t) | (_, t) <- condExecutables gpd]
    , [AnyCondTree (freeVars t) | (_, t) <- condTestSuites gpd]
    , [AnyCondTree (freeVars t) | (_, t) <- condBenchmarks gpd]
    ]

newtype AnyCondTree = AnyCondTree [FlagName]

-- | @build-type: Hooks@ needs a @custom-setup@ stanza, and so does @Custom@
-- from @cabal-version: 1.24@.
checkCustomSetupIsDeclared :: GenericPackageDescription -> ParseResult src ()
checkCustomSetupIsDeclared gpd = do
  when (buildType pd == Custom && missing && specVersion pd >= CabalSpecV1_24) $
    parseFailure zeroPos "Since cabal-version: 1.24 specifying custom-setup section is mandatory"
  when (buildType pd == Hooks && missing) $
    parseFailure zeroPos "Packages with build-type: Hooks require a custom-setup stanza"
  where
    pd = packageDescription gpd
    missing = isNothing (setupBuildInfo pd)

-------------------------------------------------------------------------------
-- Internal dependencies
-------------------------------------------------------------------------------

-- | Before @cabal-version: 3.4@ a dependency on a name that happens to be one
-- of this package's own sublibraries meant the sublibrary, because there was no
-- syntax to say which you meant. Rewrite those to the explicit form, so that
-- everything downstream sees one convention.
--
-- The main-library reading is replaced, not kept. A dependency on such a
-- name that also names other libraries (@foo:{foo, bar}@) keeps those as an
-- external dependency.
resolveInternalDependencies :: CabalSpecVersion -> GenericPackageDescription -> GenericPackageDescription
resolveInternalDependencies specVer gpd
  | specVer >= CabalSpecV3_4 = gpd
  | otherwise = transformAllBuildInfos rewriteBuildInfo rewriteSetup gpd
  where
    rewriteBuildInfo bi =
      bi
        { targetBuildDepends = concatMap rewriteDependency (targetBuildDepends bi)
        , mixins = map rewriteMixin (mixins bi)
        }

    rewriteSetup sbi = sbi {setupDepends = concatMap rewriteDependency (setupDepends sbi)}

    rewriteDependency (Dependency pn vr libs)
      | component `Set.member` sublibraries
      , LMainLibName `NES.member` libs =
          case NES.delete LMainLibName libs of
            Nothing -> [internal]
            Just rest -> [internal, Dependency pn vr rest]
      where
        component = packageNameToUnqualComponentName pn
        internal = Dependency thisPackage vr (NES.singleton (LSubLibName component))
    rewriteDependency dep = [dep]

    rewriteMixin (Mixin pn LMainLibName incl)
      | component `Set.member` sublibraries =
          mkMixin thisPackage (LSubLibName component) incl
      where
        component = packageNameToUnqualComponentName pn
    rewriteMixin m = m

    thisPackage = pkgName (package (packageDescription gpd))
    sublibraries = Set.fromList (map fst (condSubLibraries gpd))

-------------------------------------------------------------------------------
-- Scan of spec version
-------------------------------------------------------------------------------

-- | Read a new-style @cabal-version@ off the first line, if it is there.
--
-- Since spec version 2.2 the declaration must be the first thing in the file,
-- precisely so that it can be found without parsing the rest — which is
-- necessary, because the rest is parsed differently depending on what it says.
--
-- @
-- newstyle-spec-version-decl = "cabal-version" *WS ":" *WS newstyle-spec-version *WS
-- spec-version               = NUM "." NUM [ "." NUM ]
-- NUM    = DIGIT0 / DIGITP 1*DIGIT0
-- DIGIT0 = %x30-39
-- DIGITP = %x31-39
-- WS = %20
-- @
scanSpecVersion :: B.ByteString -> Maybe Version
scanSpecVersion bs = do
  firstLine <- listToMaybe (B8.lines bs)
  -- Normalise: drop every space, lower-case the rest.
  let normalised = B.map toLowerW8 (B.filter (/= 0x20) firstLine)
  (key, value) <- breakByte 0x3A normalised -- ':'
  if key /= "cabal-version" then Nothing else Just ()
  version <- simpleParsecBS value
  case versionNumbers version of
    [_, _] -> Just version
    [_, _, _] -> Just version
    _ -> Nothing
  where
    breakByte w s = case B.elemIndex w s of
      Nothing -> Nothing
      Just i
        -- exactly one colon, as @BS8.split ':'@ matching a two-element list
        | B.elem w (B.drop (i + 1) s) -> Nothing
        | otherwise -> Just (B.take i s, B.drop (i + 1) s)

    toLowerW8 :: Word8 -> Word8
    toLowerW8 w
      | 0x40 < w && w < 0x5B = w + 0x20
      | otherwise = w

-------------------------------------------------------------------------------
-- Supplementary build information
-------------------------------------------------------------------------------

-- | Parse a @.buildinfo@ file: a build info for the library, then one per
-- @executable:@ field.
parseHookedBuildInfo :: B.ByteString -> ParseResult src HookedBuildInfo
parseHookedBuildInfo input = case Flat.readFields' (decoded input) of
  Left err -> parseFatalFailure (toCabalPosition (Flat.errorPosition err)) (show err)
  Right (fields, lexWarnings) -> do
    parseWarnings (toCabalWarnings lexWarnings)
    let (headerFields, exeFields) = breakMaybe isExecutableField (toCabalFields fields)
    lib <- parseLibrary headerFields
    exes <- unfoldrM (traverse parseExecutable) exeFields
    pure (lib, exes)
  where
    parseLibrary fields
      | null fields = pure Nothing
      | otherwise = Just <$> parseFieldsOf cabalSpecLatest fields buildInfoFieldGrammar

    parseExecutable (nameLines, rest) = do
      name <- runFieldParser zeroPos parsec cabalSpecLatest nameLines
      let (own, rest') = breakMaybe isExecutableField rest
      bi <- parseFieldsOf cabalSpecLatest own buildInfoFieldGrammar
      pure ((name, bi), rest')

    isExecutableField (Field (Name _ name) fls)
      | name == "executable" = Just fls
    isExecutableField _ = Nothing

zeroPos :: Position
zeroPos = Position 0 0
