{-# LANGUAGE OverloadedStrings #-}

-- | A @.cabal@ file read into the package model (DESIGN.md §2).
--
-- The steps, each a function of the one before:
--
-- 1. the text becomes fields (@latti-parsing@);
-- 2. a file older than sections, one flat list of fields, is given them
--    ('desugar');
-- 3. the @cabal-version@ is found ('specVersion'): what follows depends on
--    it where cabal's own reading does (common stanzas, @elif@, where an
--    @import@ may be);
-- 4. each stanza becomes a tree of its fields and its conditionals, with
--    the common stanzas it imports merged in ('stanzaTree');
-- 5. a component's tree is flattened into guarded blocks ('blocks');
-- 6. dependencies on the package's own sublibraries by package name are
--    rewritten ('ownSublibraries').
--
-- Every error is reported that can be found without the result of a step
-- that failed ('Validation'). The model has no positions and no warnings.
module Latti.Package.Parse
  ( readPackage
  , readBuildInfo
  , parsePackage
  , parseBuildInfo
  , latestSpec
  , desugar
  , Validation (..)
  ) where

import Control.Applicative ((<|>))
import Control.Monad (guard)
import Data.Foldable (traverse_)
import Data.List.NonEmpty (NonEmpty)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Short as SBS
import Data.List (partition)
import qualified Data.Map.Strict as Map
import Data.Either (partitionEithers)
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import qualified Data.Text.Encoding.Error as T

import Latti.Fields.Bytes (lowerAscii, shortBytes)
import Latti.Fields.Decode (decode)
import Latti.Fields.Field (Field (..), FieldLine (..), Name (..), SectionArg (..))
import qualified Latti.Fields.Parser as Fields
import Latti.Fields.Position (Position)
import Latti.Package
import Latti.Package.Condition (parseCondition)
import Latti.Package.FreeText (freeText, trimSpace)
import Latti.Package.Path (PathError, packagePath, searchDir, sourceFile)
import Latti.Package.Validation
import Latti.Package.Value

-- | What reading gives: the value, or every error found.
type Parsed = Validation (NonEmpty String)

refuse :: String -> Parsed a
refuse = failure

fromEither :: Either String a -> Parsed a
fromEither = either refuse Success

-- | The package the bytes of a @.cabal@ file describe. A file is text, in
-- UTF-8 (DESIGN.md §14): bytes that are not are the one error, which says
-- where they start, and nothing of the file is read.
readPackage :: ByteString -> Parsed Package
readPackage = either (refuse . show) parsePackage . decode

-- | The @.buildinfo@ the bytes of a file are, for a package, read as
-- 'readPackage' reads a @.cabal@ file's.
readBuildInfo :: Package -> ByteString -> Parsed BuildInfo
readBuildInfo pkg = either (refuse . show) (parseBuildInfo pkg) . decode

-- | The package a @.cabal@ file describes, or everything wrong with the
-- file. What can be read apart is read apart and its errors gathered;
-- only the fields and the @cabal-version@, on which reading the rest
-- depends, stop it.
parsePackage :: Text -> Parsed Package
parsePackage input = case Fields.readFields' input of
  Left err -> refuse (show err)
  Right (fields0, _) ->
    let fields = desugar fields0
        (header, sections) = span isField fields
     in fromEither (specVersion input header) `bindValidation` \spec ->
          let name = required "name" packageNameValue header
              -- The package's own name, for its legacy build tools; where
              -- the name is wrong the result is a failure whatever this is.
              self = case name of
                Success (PackageName n) -> n
                Failure _ -> SBS.empty
              executables = Set.fromList [shortBytes n | Section (Name _ "executable") [arg] _ <- sections, n <- sectionArgBytes arg]
              scope = Scope{scopeSpec = spec, scopeSelf = self, scopeExecutables = executables}
           in assemble spec
                <$> name
                <*> required "version" versionValue header
                <*> traverse (\value -> parsed "build-type" value buildTypeValue) (lastValue "build-type" header)
                <*> (concat <$> traverse (sources "data-files") [fieldValue ls | Field (Name _ "data-files") ls <- header])
                <*> dataDir header
                <*> (byKind <$> parseStanzas scope sections)
                <* uniqueNames sections
                <*> Success (describe spec header)
  where
    isField Field{} = True
    isField Section{} = False
    sectionArgBytes arg = case arg of
      SecArgName _ n -> [n]
      SecArgStr _ n -> [n]
      SecArgOther _ _ -> []

    dataDir header = case lastValue "data-dir" header of
      Just value | not (T.null (trimmed value)) -> single "data-dir" value `bindValidation` \p -> either (outside "data-dir" p) Success (packagePath p)
      _ -> Success (PackagePath [])

    byKind stanzas =
      ( stanzas
      , listToMaybe [blocks tree | StanzaLibrary MainLibrary tree <- stanzas]
      , byName [(n, tree) | StanzaLibrary (SubLibrary n) tree <- stanzas]
      , byName [(n, tree) | StanzaExecutable n tree <- stanzas]
      , byName [(n, tree) | StanzaTestSuite n tree <- stanzas]
      , byName [(n, tree) | StanzaBenchmark n tree <- stanzas]
      )
    byName :: (Eq a, Monoid a) => [(ComponentName, Tree a)] -> [(ComponentName, [Guarded (Component a)])]
    byName trees = [(n, blocks tree) | (n, tree) <- trees]

    assemble spec name version buildType dataFiles dataDir' (stanzas, library, sublibraries, executables', testSuites, benchmarks) described =
      ownComponents . described $
        Package
          { packageName = name
          , packageVersion = version
          , packageSpecVersion = spec
          , packageBuildType = case buildType of
              Just t -> t
              Nothing
                | spec >= SpecVersion [2, 2] && null [() | StanzaSetup _ <- stanzas] -> Simple
                | otherwise -> Custom
          , packageSetupDepends = fmap (concatMap ownDependency) setup
          , packageFlags = [flag | StanzaFlag flag <- stanzas]
          , packageLibrary = library
          , packageSublibraries = sublibraries
          , packageExecutables = executables'
          , packageTestSuites = testSuites
          , packageBenchmarks = benchmarks
          , packageDataFiles = dataFiles
          , packageDataDir = dataDir'
          , packageRevision = 0
          , packageLicense = Nothing
          , packageSynopsis = SBS.empty
          , packageDescription = SBS.empty
          , packageAuthor = SBS.empty
          , packageMaintainer = SBS.empty
          , packageCopyright = SBS.empty
          , packageStability = SBS.empty
          , packageHomepage = SBS.empty
          , packageUrl = SBS.empty
          , packageCategory = SBS.empty
          }
      where
        -- The last custom-setup stanza is the one cabal keeps.
        setup = listToMaybe (reverse [deps | StanzaSetup deps <- stanzas])
        (ownDependency, ownComponents)
          | spec >= SpecVersion [3, 4] = (\dep -> [dep], id)
          | otherwise = ownSublibraries name (Set.fromList (map fst sublibraries))

-- | The package's revision, licence and descriptive fields, which no
-- error can be in: cabal reads any value of a descriptive field, and the
-- model keeps a @license@ as written.
describe :: SpecVersion -> [Field Position] -> Package -> Package
describe spec header pkg =
  pkg
    { packageRevision = maybe 0 revision (listToMaybe [fieldValue ls | Field (Name _ "x-revision") ls <- header])
    , packageLicense = case lastValue "license" header of
        Just value | not (T.null value) -> Just (license (shortBytes (trimSpace value)))
        _ -> Nothing
    , packageSynopsis = text "synopsis"
    , packageDescription = text "description"
    , packageAuthor = text "author"
    , packageMaintainer = text "maintainer"
    , packageCopyright = text "copyright"
    , packageStability = text "stability"
    , packageHomepage = text "homepage"
    , packageUrl = text "package-url"
    , packageCategory = text "category"
    }
  where
    license
      | spec >= SpecVersion [2, 2] = SPDXLicense
      | otherwise = LegacyLicense
    -- The last of the field, as cabal takes it.
    text name = case reverse [(pos, ls) | Field (Name pos n) ls <- header, n == name] of
      (pos, ls) : _ -> freeText spec pos ls
      [] -> SBS.empty
    -- cabal reads the revision with 'read', and takes 0 for a value it
    -- cannot read: a decimal number, with a minus sign or not.
    revision value = case T.uncons (trimmed value) of
      Just ('-', digits) -> maybe 0 negate (decimal digits)
      _ -> fromMaybe 0 (decimal (trimmed value))
    decimal digits
      | not (T.null digits) && T.all (\c -> c >= '0' && c <= '9') digits = fst <$> B8.readInt (T.encodeUtf8 digits)
      | otherwise = Nothing

-- | One main library, and one component of a kind with one name: two
-- are an error, as @cabal check@ makes them, reported once for each name.
-- Read from the sections' heads, so it holds whether their bodies read or
-- not.
uniqueNames :: [Field ann] -> Parsed ()
uniqueNames sections =
  traverse_ twice [(kind, n) | ((kind, n), count) <- Map.toList counts, count > (1 :: Int)]
  where
    counts = Map.fromListWith (+) [((kind, n), 1) | Section (Name _ kind) args _ <- sections, kind `elem` kinds, n <- nameOf args]
    kinds = ["library", "executable", "test-suite", "benchmark"]
    nameOf args = case args of
      [] -> [Nothing]
      [SecArgName _ n] -> [Just n]
      [SecArgStr _ n] -> [Just n]
      _ -> []
    twice (kind, n) = case n of
      Nothing -> refuse "more than one main library"
      Just key -> refuse ("more than one " ++ T.unpack kind ++ " named " ++ T.unpack key)

-- | The last value of a field among these, read whole. cabal takes the
-- last of a field given more than once.
required :: String -> (Text -> Maybe a) -> [Field ann] -> Parsed a
required name parse fields = case lastValue (T.pack name) fields of
  Nothing -> refuse ("no " ++ name ++ " field")
  Just value -> parsed (T.pack name) value parse

lastValue :: Text -> [Field ann] -> Maybe Text
lastValue name fields = listToMaybe (reverse [fieldValue ls | Field (Name _ n) ls <- fields, n == name])

-- | A field's lines, joined as cabal's parsers see them.
fieldValue :: [FieldLine ann] -> Text
fieldValue [FieldLine _ line] = line
fieldValue ls = T.intercalate "\n" [line | FieldLine _ line <- ls]

-------------------------------------------------------------------------------
-- A Configure package's .buildinfo
-------------------------------------------------------------------------------

-- | The @.buildinfo@ a Configure package's configure script writes
-- (DESIGN.md §3), for that package. It is laid out as a file older than
-- sections: the main library's build fields, then each @executable:@
-- field starting an executable's, which run until the next. Every field
-- of the latest @cabal-version@ is read, and nothing that is not a build
-- field; a section is skipped, as cabal skips it.
parseBuildInfo :: Package -> Text -> Parsed BuildInfo
parseBuildInfo pkg input = case Fields.readFields' input of
  Left err -> refuse (show err)
  Right (fields, _) ->
    let (header, rest) = break isExecutable [(n, fieldValue ls) | Field (Name _ n) ls <- fields]
     in BuildInfo
          <$> (if null header then Success Nothing else Just <$> buildFieldsOf scope header)
          <*> traverse executable (segments rest)
  where
    isExecutable (n, _) = n == "executable"
    -- Each executable's name and its fields, up to the next.
    segments fields = case fields of
      [] -> []
      (_, value) : rest -> let (own, rest') = break isExecutable rest in (value, own) : segments rest'
    executable (value, own) =
      (\(PackageName name) fs -> (ComponentName name, fs))
        <$> parsed "executable" value packageNameValue
        <*> buildFieldsOf scope own
    PackageName self = packageName pkg
    scope =
      Scope
        { scopeSpec = latestSpec
        , scopeSelf = self
        , scopeExecutables = Set.fromList [n | (ComponentName n, _) <- packageExecutables pkg]
        }

-------------------------------------------------------------------------------
-- Files without sections
-------------------------------------------------------------------------------

-- | Before @cabal-version: 1.2@ a description was one flat list of
-- fields: the library's among the package's own, and each @executable:@
-- field starting an executable whose fields ran until the next. A file
-- with no section at all is rewritten into sections: the package's fields
-- stay, the library's become a @library@ section, and each executable a
-- section. @build-depends@ was the package's then and is a component's
-- now, so every section gets it.
desugar :: [Field ann] -> [Field ann]
desugar fields = case traverse plain fields of
  Nothing -> fields
  Just flat ->
    let (beforeExecutables, executables) = break (named "executable") flat
        (package, library') = partition (not . isLibraryField) beforeExecutables
        (depends, library) = partition (named "build-depends") library'
        librarySection = case library of
          [] -> []
          (Name ann _, _) : _ -> [Section (Name ann "library") [] (map field (depends ++ library))]
        executableSections fs = case fs of
          [] -> []
          (Name ann _, ls) : rest ->
            let (own, rest') = break (named "executable") rest
             in Section (Name ann "executable") [SecArgName ann (trimSpaces (fieldValue ls))] (map field (depends ++ own))
                  : executableSections rest'
     in map field package ++ librarySection ++ executableSections executables
  where
    plain (Field name ls) = Just (name, ls)
    plain Section{} = Nothing
    field (name, ls) = Field name ls
    named n (Name _ n', _) = n == n'
    isLibraryField (Name _ n, _) = n `Set.member` libraryFields
    trimSpaces = T.dropWhileEnd (== ' ') . T.dropWhile (== ' ')

-- | The fields cabal's @library@ stanza knows: what makes a field of a
-- file without sections the library's.
libraryFields :: Set.Set Text
libraryFields =
  Set.fromList
    [ "asm-options", "asm-sources", "autogen-includes", "autogen-modules", "build-depends"
    , "build-tool-depends", "build-tools", "buildable", "c-sources", "cc-options", "cmm-options"
    , "cmm-sources", "cpp-options", "cxx-options", "cxx-sources", "default-extensions"
    , "default-language", "exposed", "exposed-modules", "extensions", "extra-bundled-libraries"
    , "extra-dynamic-library-flavours", "extra-framework-dirs", "extra-ghci-libraries"
    , "extra-lib-dirs", "extra-lib-dirs-static", "extra-libraries", "extra-libraries-static"
    , "extra-library-flavours", "frameworks", "ghc-options", "ghc-prof-options"
    , "ghc-prof-shared-options", "ghc-shared-options", "ghcjs-options", "ghcjs-prof-options"
    , "ghcjs-prof-shared-options", "ghcjs-shared-options", "hs-source-dir", "hs-source-dirs"
    , "hsc2hs-options", "hugs-options", "include-dirs", "includes", "install-includes"
    , "jhc-options", "js-sources", "jspp-options", "ld-options", "mhs-options", "mixins"
    , "nhc98-options", "other-extensions", "other-languages", "other-modules"
    , "pkgconfig-depends", "reexported-modules", "signatures", "virtual-modules"
    ]

-------------------------------------------------------------------------------
-- The specification's version
-------------------------------------------------------------------------------

-- | The @cabal-version@: read off the first line, where it must be from
-- 2.2, and from the field otherwise; 1.0 when there is none. An old file
-- may give a range, which stands for its lower bound.
specVersion :: Text -> [Field ann] -> Either String SpecVersion
specVersion input header = case scanned of
  Just v -> rounded v
  Nothing -> case lastValue "cabal-version" header of
    Nothing -> Right (SpecVersion [1, 0])
    Just value -> case versionValue value of
      Just v -> rounded v
      Nothing -> case versionRangeValue value of
        Just range -> rounded (lowerBound range)
        Nothing -> Left ("malformed cabal-version: " ++ T.unpack value)
  where
    -- @cabal-version : x.y@ or @x.y.z@ on the first line, in any case,
    -- with spaces anywhere.
    scanned = do
      firstLine <- listToMaybe (T.lines input)
      let squeezed = lowerAscii (T.filter (/= ' ') firstLine)
      value <- T.stripPrefix "cabal-version:" squeezed
      Version digits <- versionValue value
      if length digits `elem` [2, 3] && not (T.elem ':' value) then Just (Version digits) else Nothing
    rounded (Version v) = maybe (Left ("unknown cabal-version: " ++ show v)) (Right . SpecVersion) (specOf v)

    lowerBound range = case range of
      AnyVersion -> zero
      NoVersion -> zero
      ThisVersion v -> v
      LaterVersion v -> v
      OrLaterVersion v -> v
      EarlierVersion _ -> zero
      OrEarlierVersion _ -> zero
      MajorBoundVersion v -> v
      WithinVersion v -> v
      UnionVersionRanges a b -> min (lowerBound a) (lowerBound b)
      IntersectVersionRanges a b -> max (lowerBound a) (lowerBound b)
    zero = Version [0]

-- | The latest @cabal-version@ the parser knows.
latestSpec :: SpecVersion
latestSpec = SpecVersion [3, 18]

-- | The version of the specification a @cabal-version@ stands for: the
-- ones cabal names from 2.0, and below it the even minor version at or
-- above the one given.
specOf :: [Int] -> Maybe [Int]
specOf v
  | v `elem` [[3, 18], [3, 16], [3, 14], [3, 12], [3, 8], [3, 6], [3, 4], [3, 0], [2, 4], [2, 2], [2, 0]] = Just v
  | v >= [1, 25] = Nothing
  | v >= [1, 23] = Just [1, 24]
  | v >= [1, 21] = Just [1, 22]
  | v >= [1, 19] = Just [1, 20]
  | v >= [1, 17] = Just [1, 18]
  | v >= [1, 11] = Just [1, 12]
  | v >= [1, 9] = Just [1, 10]
  | v >= [1, 7] = Just [1, 8]
  | v >= [1, 5] = Just [1, 6]
  | v >= [1, 3] = Just [1, 4]
  | v >= [1, 1] = Just [1, 2]
  | otherwise = Just [1, 0]

-------------------------------------------------------------------------------
-- Stanzas
-------------------------------------------------------------------------------

data Stanza
  = StanzaLibrary LibraryName (Tree LibraryFields)
  | StanzaExecutable ComponentName (Tree ExecutableFields)
  | StanzaTestSuite ComponentName (Tree TestFields)
  | StanzaBenchmark ComponentName (Tree TestFields)
  | StanzaFlag FlagDeclaration
  | -- | A @custom-setup@ stanza's @setup-depends@.
    StanzaSetup [Dependency]

-- | What reading a stanza's fields needs of the rest of the file.
data Scope = Scope
  { scopeSpec :: SpecVersion
  , scopeSelf :: SBS.ShortByteString
  -- ^ The package's name.
  , scopeExecutables :: Set.Set SBS.ShortByteString
  -- ^ Its executables, whatever their conditions: a legacy build tool
  -- of such a name is that executable.
  }

-- | A stanza's body: its own fields, and its conditionals in order, each
-- with what holds when it does and when it does not.
data Tree a = Tree (Component a) [Branch a]

data Branch a = Branch Condition (Tree a) (Maybe (Tree a))

-- | The common stanzas in scope, by name. A common stanza has no fields
-- of a kind. One with errors is 'Nothing': its errors are reported where
-- it is, and importing it adds none.
type Commons = Map.Map SBS.ShortByteString (Maybe (Tree ()))

-- | A common stanza's tree as a component's, with no fields of its kind.
widen :: Monoid a => Tree () -> Tree a
widen (Tree (Component () fs) branches) = Tree (Component mempty fs) [Branch c (widen t) (widen <$> f) | Branch c t f <- branches]

-- | How a block's fields of a component's kind are read, from the fields
-- of the block that hold at the file's @cabal-version@, the singular ones
-- once each.
type KindFields a = [(Text, Text)] -> Parsed a

-- | Every section, left to right: a common stanza is in scope for the
-- sections after it, and may import the ones before it. A field after the
-- first section is ignored, as cabal ignores it.
parseStanzas :: Scope -> [Field Position] -> Parsed [Stanza]
parseStanzas scope = fmap concat . sequenceA . go Map.empty
  where
    spec = scopeSpec scope
    commonStanzas = spec >= SpecVersion [2, 2]

    go :: Commons -> [Field Position] -> [Parsed [Stanza]]
    go _ [] = []
    go commons (Field{} : rest) = go commons rest
    go commons (Section (Name _ name) args body : rest)
      | name == "common" =
          if not commonStanzas
            then go commons rest
            else case stanzaName args of
              Failure e -> Failure e : go commons rest
              Success name' ->
                let key = shortBytes name'
                    tree = stanzaTree scope commons (\_ -> Success ()) body
                    tree' = case tree of
                      Success t -> Just t
                      Failure _ -> Nothing
                 in ([] <$ tree)
                      : [refuse ("duplicate common stanza: " ++ T.unpack name') | Map.member key commons]
                      ++ go (Map.insert key tree' commons) rest
      | name == "library" && null args = component (StanzaLibrary MainLibrary) (libraryFields' MainLibrary) : go commons rest
      | name == "library" = named (\n -> component (StanzaLibrary (SubLibrary n)) (libraryFields' (SubLibrary n))) : go commons rest
      | name == "executable" = named (\n -> component (StanzaExecutable n) executableFields) : go commons rest
      | name == "test-suite" = named (\n -> component (StanzaTestSuite n) (testSuiteFields spec)) : go commons rest
      | name == "benchmark" = named (\n -> component (StanzaBenchmark n) (benchmarkFields spec)) : go commons rest
      | name == "flag" =
          ((\flag -> [StanzaFlag flag]) <$> (stanzaName args `bindValidation` \key -> flagDeclaration key body))
            : go commons rest
      | name == "custom-setup" && null args =
          ((\deps -> [StanzaSetup (concat deps)]) <$> traverse (\v -> parsed "setup-depends" v dependencies) [fieldValue ls | Field (Name _ "setup-depends") ls <- body])
            : go commons rest
      -- foreign-library is not in the model (DESIGN.md §15), nor is
      -- source-repository; any other is no section of cabal's.
      | otherwise = go commons rest
      where
        named stanza = stanzaName args `bindValidation` \key -> stanza (ComponentName (shortBytes key))
        component :: (Eq a, Monoid a) => (Tree a -> Stanza) -> KindFields a -> Parsed [Stanza]
        component stanza kind = (\tree -> [stanza tree]) <$> stanzaTree scope commons kind body

-- | The one argument that names a stanza.
stanzaName :: [SectionArg ann] -> Parsed Text
stanzaName args = case args of
  [SecArgName _ n] -> Success n
  [SecArgStr _ n] -> Success n
  [] -> refuse "a stanza needs a name"
  _ -> refuse "a stanza takes one name"

flagDeclaration :: Text -> [Field ann] -> Parsed FlagDeclaration
flagDeclaration key body =
  (\def manual -> FlagDeclaration{flagName = FlagName (shortBytes (lowerAscii key)), flagDefault = def, flagManual = manual})
    <$> field "default" True
    <*> field "manual" False
  where
    field name fallback = case lastValue name body of
      Nothing -> Success fallback
      Just value -> parsed name value boolean

-- | A component's or a common stanza's body as a tree, with the common
-- stanzas it imports merged in. An @import@ counts at the top of the
-- stanza, and from @cabal-version: 3.0@ at the top of each conditional's
-- body; anywhere else cabal drops it, and so does this.
stanzaTree :: Monoid a => Scope -> Commons -> KindFields a -> [Field Position] -> Parsed (Tree a)
stanzaTree scope commons kind body0 = merge <$> imported <*> node body
  where
    (body, imported) = takeImports body0
    spec = scopeSpec scope
    commonStanzas = spec >= SpecVersion [2, 2]
    nestedImports = spec >= SpecVersion [3, 0]
    elifs = spec >= SpecVersion [2, 2]

    -- The leading imports of a body, and the body without any import.
    takeImports fields =
      ( filter (not . isImport) rest
      , if commonStanzas then concat <$> traverse importOf leading else Success []
      )
      where
        (leading, rest) = span isImport fields
    importOf f = case f of
      Field _ ls -> case tokens (fieldValue ls) of
        Nothing -> refuse "malformed import"
        Just names -> concat <$> traverse found names
      Section{} -> Success []
    found n = case Map.lookup n commons of
      Nothing -> refuse ("undefined common stanza: " ++ shown n)
      Just tree -> Success (maybe [] (: []) tree)
    isImport (Field (Name _ "import") _) = True
    isImport _ = False

    -- The imported stanza goes in front of the stanza's own fields, and
    -- its conditionals in front of the stanza's.
    merge imports tree = foldr (\(Tree fs bs) (Tree fs' bs') -> Tree (fs <> fs') (bs ++ bs')) tree (map widen imports)

    node fields0 =
      let (fields, imports)
            | nestedImports = takeImports fields0
            | otherwise = (filter (not . isImport) fields0, Success [])
       in (\i here branches -> merge i (Tree here branches))
            <$> imports
            <*> block scope kind [(n, fieldValue ls) | Field (Name _ n) ls <- fields]
            <*> (concat <$> traverse conditionals (sectionRuns fields))

    -- A run of sections between fields: @if@, @elif@ and @else@ chains.
    -- Any other section, and an @else@ or @elif@ with no @if@ before it
    -- in the run, is dropped, as cabal drops it.
    conditionals run = case run of
      [] -> Success []
      (name, args, fields) : rest
        | name == "if" ->
            (\cond ifTrue (ifFalse, rest') -> Branch cond ifTrue ifFalse : rest')
              <$> fromEither (parseCondition args)
              <*> node fields
              <*> alternatives rest
        | otherwise -> conditionals rest

    alternatives run = case run of
      (name, args, fields) : rest
        | name == "else" ->
            (\() ifFalse rest' -> (Just ifFalse, rest'))
              <$> (if null args then Success () else refuse "an else takes no condition")
              <*> node fields
              <*> conditionals rest
        | name == "elif" && elifs ->
            -- An elif is an else holding an if.
            (\cond ifTrue (ifFalse, rest') -> (Just (Tree mempty [Branch cond ifTrue ifFalse]), rest'))
              <$> fromEither (parseCondition args)
              <*> node fields
              <*> alternatives rest
        | name == "elif" -> (,) Nothing <$> conditionals rest
      _ -> (,) Nothing <$> conditionals run

-- | The sections of a body, in runs: sections with no field between them.
sectionRuns :: [Field ann] -> [[(Text, [SectionArg ann], [Field ann])]]
sectionRuns = filter (not . null) . go []
  where
    go run fields = case fields of
      [] -> [reverse run]
      Field{} : rest -> reverse run : go [] rest
      Section (Name _ name) args body : rest -> go ((name, args, body) : run) rest

-- | A block: the fields of the component's kind and its build fields,
-- among a body's fields. A field given more than once adds up, in order,
-- but the singular ones, of which cabal reads the last only, an empty one
-- naming none. A field the model does not have is skipped, and so is a
-- field the file's @cabal-version@ does not have yet, as cabal skips it.
block :: Scope -> KindFields a -> [(Text, Text)] -> Parsed (Component a)
block scope kind fields0 = Component <$> kind fields <*> buildFields scope fields
  where
    fields = held (scopeSpec scope) fields0

-- | The build fields among a body's fields, which have no fields of a
-- kind: a @.buildinfo@'s.
buildFieldsOf :: Scope -> [(Text, Text)] -> Parsed BuildFields
buildFieldsOf scope = buildFields scope . held (scopeSpec scope)

-- | The fields that hold at a @cabal-version@, and the last only of each
-- singular one.
held :: SpecVersion -> [(Text, Text)] -> [(Text, Text)]
held spec = lastOfSingular . filter available
  where
    available (name, _) = case Map.lookup name availableSince of
      Just v -> spec >= SpecVersion v
      Nothing -> True
    lastOfSingular fs = case fs of
      [] -> []
      f@(n, _) : rest
        | n `elem` singular && any ((== n) . fst) rest -> lastOfSingular rest
        | otherwise -> f : lastOfSingular rest
    singular = ["buildable", "default-language", "main-is", "type", "test-module", "visibility", "exposed"]

-- | The singular field's value, if it is given and not empty.
given :: Text -> [(Text, Text)] -> Maybe Text
given name fields = case [v | (n, v) <- fields, n == name, not (T.null (trimmed v))] of
  [] -> Nothing
  vs -> Just (last vs)

-- | A library's fields: a sublibrary's visibility, whether it is
-- exposed, and its modules.
libraryFields' :: LibraryName -> KindFields LibraryFields
libraryFields' name fields =
  LibraryFields
    <$> ( case (name, given "visibility" fields) of
            (SubLibrary _, Just v) -> parsed "visibility" v visibilityValue
            _ -> Success Private
        )
    <*> maybe (Success True) (\v -> parsed "exposed" v boolean) (given "exposed" fields)
    <*> every "exposed-modules" moduleNames
    <*> every "reexported-modules" moduleReexports
    <*> every "signatures" moduleNames
  where
    every field p = concat <$> traverse (\v -> parsed field v p) [v | (n, v) <- fields, n == field]

-- | An executable's fields: its @main-is@.
executableFields :: KindFields ExecutableFields
executableFields fields = ExecutableFields <$> traverse mainFile (given "main-is" fields)

-- | A test suite's fields. Its interface is the @type@ given, or else
-- from @cabal-version: 3.8@ @exitcode-stdio-1.0@ where a @main-is@ is,
-- or else @detailed-0.9@ where a @test-module@ is. Its @main-is@ is read
-- for @exitcode-stdio-1.0@, which needs one, and is dropped for any
-- other, as cabal drops it.
testSuiteFields :: SpecVersion -> KindFields TestFields
testSuiteFields spec fields =
  interfaceFields spec [("exitcode-stdio", [1, 0], ExitcodeStdio), ("detailed", [0, 9], Detailed)] (isJust (given "test-module" fields)) fields

-- | A benchmark's fields, as a test suite's but for @detailed-0.9@,
-- which a benchmark does not have.
benchmarkFields :: SpecVersion -> KindFields TestFields
benchmarkFields spec = interfaceFields spec [("exitcode-stdio", [1, 0], ExitcodeStdio)] False

-- | A test suite's or a benchmark's fields, by the interfaces it knows and
-- whether a @test-module@ is given.
interfaceFields :: SpecVersion -> [(SBS.ShortByteString, [Int], Interface)] -> Bool -> KindFields TestFields
interfaceFields spec known testModule fields =
  traverse (\v -> interfaceOf <$> parsed "type" v interfaceValue) (given "type" fields) `bindValidation` \written ->
    let inferred =
          written
            <|> (ExitcodeStdio <$ (guard (spec >= SpecVersion [3, 8]) >> main))
            <|> (Detailed <$ guard testModule)
     in case inferred of
          Just ExitcodeStdio -> case main of
            Nothing -> refuse "main-is is required for the exitcode-stdio-1.0 type"
            Just m -> TestFields inferred . Just <$> mainFile m
          _ -> Success (TestFields inferred Nothing)
  where
    main = given "main-is" fields
    interfaceOf (n, Version v) = case [i | (n', v', i) <- known, n' == n, v' == v] of
      i : _ -> i
      [] -> OtherInterface n (Version v)

-- | A @main-is@: a file below a source directory.
mainFile :: Text -> Parsed SourceFile
mainFile v = single "main-is" v `bindValidation` \p -> either (outside "main-is" p) Success (sourceFile p)

-- | The build fields among a block's fields. Three legacy fields join
-- their successors in a block, wherever each was written: the tools of
-- @build-tools@ after those of @build-tool-depends@, the directories of
-- @hs-source-dir@ after those of @hs-source-dirs@, and the extensions of
-- @extensions@ before those of @default-extensions@.
buildFields :: Scope -> [(Text, Text)] -> Parsed BuildFields
buildFields Scope{scopeSpec = spec, scopeSelf = self, scopeExecutables = executables} fields =
  finish . foldl (\acc f -> f acc) (mempty, mempty, []) <$> traverse add fields
  where
    finish (fs, legacy, tools) =
      let (programs, known) = partitionEithers (map tool tools)
       in fs
        { buildToolDepends = buildToolDepends fs ++ known
        , buildToolPrograms = programs
        , hsSourceDirs = hsSourceDirs fs ++ hsSourceDirs legacy
        , defaultExtensions = defaultExtensions legacy ++ defaultExtensions fs
        }

    -- A legacy tool is one of the package's own executables, or one of
    -- the tools known to be the executable of a package of its name, or
    -- else a program on the search path.
    tool (t, range)
      | t `Set.member` executables = Right (ExeDependency (PackageName self) (ComponentName t) range)
      | t `elem` knownTools = Right (ExeDependency (PackageName t) (ComponentName t) range)
      | otherwise = Left (ProgramDependency t range)
    knownTools = ["hscolour", "haddock", "happy", "alex", "hsc2hs", "c2hs", "cpphs", "hspec-discover"]

    -- Each field as a change to what the fields before it gave: the build
    -- fields, those of the legacy fields, and the legacy tools.
    add (name, value)
      | name == "build-tools" = (\ts (fs, legacy, tools) -> (fs, legacy, tools ++ ts)) <$> parsed name value legacyTools
      | name == "hs-source-dir" = (\ds (fs, legacy, tools) -> (fs, legacy{hsSourceDirs = hsSourceDirs legacy ++ ds}, tools)) <$> sources name value
      | name == "extensions" = (\es (fs, legacy, tools) -> (fs, legacy{defaultExtensions = defaultExtensions legacy ++ map Extension es}, tools)) <$> parsed name value nameList
      | otherwise = (\f (fs, legacy, tools) -> (f fs, legacy, tools)) <$> field name value

    field name value = case name of
      "buildable" -> (\b fs -> fs{buildable = b}) <$> parse boolean
      -- Dependencies
      "build-depends" -> (\xs fs -> fs{buildDepends = buildDepends fs ++ xs}) <$> parse dependencies
      "build-tool-depends" -> (\xs fs -> fs{buildToolDepends = buildToolDepends fs ++ xs}) <$> parse exeDependencies
      "pkgconfig-depends" -> (\xs fs -> fs{pkgconfigDepends = pkgconfigDepends fs ++ xs}) <$> parse (pkgconfigDependencies (spec >= SpecVersion [3, 0]))
      "mixins" -> (\xs fs -> fs{mixins = mixins fs ++ xs}) <$> parse mixinList
      -- Modules and sources
      "other-modules" -> (\xs fs -> fs{otherModules = otherModules fs ++ xs}) <$> parse moduleNames
      "autogen-modules" -> (\xs fs -> fs{autogenModules = autogenModules fs ++ xs}) <$> parse moduleNames
      "virtual-modules" -> (\xs fs -> fs{virtualModules = virtualModules fs ++ xs}) <$> parse moduleNames
      "hs-source-dirs" -> (\xs fs -> fs{hsSourceDirs = hsSourceDirs fs ++ xs}) <$> sources name value
      "c-sources" -> (\xs fs -> fs{cSources = cSources fs ++ xs}) <$> sources name value
      "cxx-sources" -> (\xs fs -> fs{cxxSources = cxxSources fs ++ xs}) <$> sources name value
      "asm-sources" -> (\xs fs -> fs{asmSources = asmSources fs ++ xs}) <$> sources name value
      "cmm-sources" -> (\xs fs -> fs{cmmSources = cmmSources fs ++ xs}) <$> sources name value
      "include-dirs" -> (\xs fs -> fs{includeDirs = includeDirs fs ++ xs}) <$> directories name value
      "includes" -> (\xs fs -> fs{includes = includes fs ++ xs}) <$> names
      "install-includes" -> (\xs fs -> fs{installIncludes = installIncludes fs ++ xs}) <$> names
      "autogen-includes" -> (\xs fs -> fs{autogenIncludes = autogenIncludes fs ++ xs}) <$> names
      -- Languages and extensions
      "default-language"
        | T.null (trimmed value) -> Success (\fs -> fs{defaultLanguage = Nothing})
        | otherwise -> (\x fs -> fs{defaultLanguage = Just x}) <$> parse languageValue
      "default-extensions" -> (\xs fs -> fs{defaultExtensions = defaultExtensions fs ++ map Extension xs}) <$> parse nameList
      -- Options
      "ghc-options" -> (\xs fs -> fs{ghcOptions = ghcOptions fs ++ xs}) <$> options
      "ghc-prof-options" -> (\xs fs -> fs{ghcProfOptions = ghcProfOptions fs ++ xs}) <$> options
      "ghc-shared-options" -> (\xs fs -> fs{ghcSharedOptions = ghcSharedOptions fs ++ xs}) <$> options
      "ghc-prof-shared-options" -> (\xs fs -> fs{ghcProfSharedOptions = ghcProfSharedOptions fs ++ xs}) <$> options
      "cpp-options" -> (\xs fs -> fs{cppOptions = cppOptions fs ++ xs}) <$> options
      "cc-options" -> (\xs fs -> fs{ccOptions = ccOptions fs ++ xs}) <$> options
      "cxx-options" -> (\xs fs -> fs{cxxOptions = cxxOptions fs ++ xs}) <$> options
      "asm-options" -> (\xs fs -> fs{asmOptions = asmOptions fs ++ xs}) <$> options
      "cmm-options" -> (\xs fs -> fs{cmmOptions = cmmOptions fs ++ xs}) <$> options
      "ld-options" -> (\xs fs -> fs{ldOptions = ldOptions fs ++ xs}) <$> options
      "hsc2hs-options" -> (\xs fs -> fs{hsc2hsOptions = hsc2hsOptions fs ++ xs}) <$> options
      -- Libraries
      "extra-libraries" -> (\xs fs -> fs{extraLibraries = extraLibraries fs ++ xs}) <$> names
      "extra-libraries-static" -> (\xs fs -> fs{extraLibrariesStatic = extraLibrariesStatic fs ++ xs}) <$> names
      "extra-ghci-libraries" -> (\xs fs -> fs{extraGhciLibraries = extraGhciLibraries fs ++ xs}) <$> names
      "extra-bundled-libraries" -> (\xs fs -> fs{extraBundledLibraries = extraBundledLibraries fs ++ xs}) <$> names
      "extra-library-flavours" -> (\xs fs -> fs{extraLibraryFlavours = extraLibraryFlavours fs ++ xs}) <$> names
      "extra-dynamic-library-flavours" -> (\xs fs -> fs{extraDynamicLibraryFlavours = extraDynamicLibraryFlavours fs ++ xs}) <$> names
      "extra-lib-dirs" -> (\xs fs -> fs{extraLibDirs = extraLibDirs fs ++ xs}) <$> directories name value
      "extra-lib-dirs-static" -> (\xs fs -> fs{extraLibDirsStatic = extraLibDirsStatic fs ++ xs}) <$> directories name value
      "frameworks" -> (\xs fs -> fs{frameworks = frameworks fs ++ xs}) <$> names
      "extra-framework-dirs" -> (\xs fs -> fs{extraFrameworkDirs = extraFrameworkDirs fs ++ xs}) <$> directories name value
      _ -> Success id
      where
        parse :: (Text -> Maybe a) -> Parsed a
        parse = parsed name value
        options = parse optionList
        names = parse tokenList

-- | The fields that hold from a @cabal-version@ on, with it. cabal
-- ignores each in an older file, with a warning.
availableSince :: Map.Map Text [Int]
availableSince =
  Map.fromList
    [ ("default-language", [1, 10]), ("default-extensions", [1, 10])
    , ("mixins", [2, 0]), ("autogen-modules", [2, 0]), ("signatures", [2, 0])
    , ("cxx-options", [2, 2]), ("cxx-sources", [2, 2]), ("virtual-modules", [2, 2])
    , ("asm-options", [3, 0]), ("asm-sources", [3, 0]), ("cmm-options", [3, 0]), ("cmm-sources", [3, 0])
    , ("visibility", [3, 0])
    , ("autogen-includes", [3, 0]), ("extra-dynamic-library-flavours", [3, 0])
    , ("hsc2hs-options", [3, 6])
    , ("extra-libraries-static", [3, 8]), ("extra-lib-dirs-static", [3, 8])
    , ("ghc-prof-shared-options", [3, 14])
    ]

-- | A field's value read by a value parser, or that it is malformed.
parsed :: Text -> Text -> (Text -> Maybe a) -> Parsed a
parsed name value p = maybe (refuse ("malformed " ++ T.unpack name ++ ": " ++ T.unpack value)) Success (p value)

-- | Paths to sources of the package, each below it (DESIGN.md §2); every
-- one that is not is reported.
sources :: Text -> Text -> Parsed [PackagePath]
sources name value = parsed name value tokenList `bindValidation` traverse (\p -> either (outside name p) Success (packagePath p))

-- | Search directories, each the package's or the system's.
directories :: Text -> Text -> Parsed [SearchDir]
directories name value = parsed name value tokenList `bindValidation` traverse (\p -> either (outside name p) Success (searchDir p))

-- | A value that is one path, a Haskell string or a run of anything but
-- white space and commas.
single :: Text -> Text -> Parsed SBS.ShortByteString
single name value = case tokenList value of
  Just [p] -> Success p
  _ -> refuse ("malformed " ++ T.unpack name ++ ": " ++ T.unpack value)

outside :: Text -> SBS.ShortByteString -> PathError -> Parsed a
outside name p _ = refuse (T.unpack name ++ ": " ++ shown p ++ " is outside the package")

-- | Bytes the model keeps, as text for a message.
shown :: SBS.ShortByteString -> String
shown = T.unpack . T.decodeUtf8With T.lenientDecode . SBS.fromShort

-------------------------------------------------------------------------------
-- Guarded blocks
-------------------------------------------------------------------------------

-- | A tree as guarded blocks, in cabal's order: a body's own fields, then
-- its conditionals in order, each what holds when it does and then what
-- holds when it does not. A block without fields is left out.
blocks :: (Eq a, Monoid a) => Tree a -> [Guarded (Component a)]
blocks = go []
  where
    go path (Tree fields branches) =
      [Guarded (conjunction (reverse path)) fields | fields /= mempty]
        ++ concatMap (branch path) branches
    branch path (Branch cond ifTrue ifFalse) =
      go (cond : path) ifTrue ++ maybe [] (go (Not cond : path)) ifFalse

-------------------------------------------------------------------------------
-- The package's own sublibraries
-------------------------------------------------------------------------------

-- | Before @cabal-version: 3.4@ a dependency on a name that is one of the
-- package's own sublibraries meant the sublibrary: there was no way to
-- say which. Such a dependency becomes one on the package's sublibrary;
-- if it names other libraries of that name too, those stay a dependency
-- on the other package.
-- A mixin of such a name is rewritten likewise.
--
-- Returns the rewrite of a dependency, for @setup-depends@, and of the
-- package's components.
ownSublibraries :: PackageName -> Set.Set ComponentName -> (Dependency -> [Dependency], Package -> Package)
ownSublibraries package sublibraries = (rewrite, mapBuildFields component)
  where
    component fs = fs{buildDepends = concatMap rewrite (buildDepends fs), mixins = map mixin (mixins fs)}

    mixin (Mixin (PackageName pn) MainLibrary provides requires)
      | ComponentName pn `Set.member` sublibraries = Mixin package (SubLibrary (ComponentName pn)) provides requires
    mixin m = m

    rewrite dep@(Dependency (PackageName pn) range libs)
      | ComponentName pn `Set.member` sublibraries && MainLibrary `Set.member` libs =
          let internal = Dependency package range (Set.singleton (SubLibrary (ComponentName pn)))
              others = Set.delete MainLibrary libs
           in if Set.null others then [internal] else [internal, Dependency (PackageName pn) range others]
      | otherwise = [dep]
