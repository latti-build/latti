{-# LANGUAGE OverloadedStrings #-}

-- | A @.cabal@ file read into the package model (DESIGN.md §2).
--
-- The steps, each a function of the one before:
--
-- 1. the bytes become fields (@latti-parsing@);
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
-- Nothing is reported beside the first error: the model has no positions
-- and no warnings.
module Latti.Package.Parse
  ( parsePackage
  , parseBuildInfo
  , desugar
  ) where

import Control.Applicative ((<|>))
import Control.Monad (foldM, guard, unless, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Short as SBS
import Data.List (partition)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust, listToMaybe, mapMaybe)
import qualified Data.Set as Set

import Latti.Fields.Field (Field (..), FieldLine (..), Name (..), SectionArg (..))
import qualified Latti.Fields.Parser as Fields
import Latti.Fields.Position (Position)
import Latti.Package
import Latti.Package.Condition (parseCondition)
import Latti.Package.Path (PathError, packagePath, searchDir, sourceFile)
import Latti.Package.Value

-- | The package a @.cabal@ file describes, or what is wrong with the file.
parsePackage :: B.ByteString -> Either String Package
parsePackage input = do
  fields0 <- either (Left . show) (Right . fst) (Fields.readFields' input)
  let fields = desugar fields0
      (header, sections) = span isField fields
  spec <- specVersion input header
  name <- required "name" packageNameValue header
  version <- required "version" versionValue header
  let executables = Set.fromList [SBS.toShort n | Section (Name _ "executable") [arg] _ <- sections, n <- sectionArgBytes arg]
      PackageName self = name
  stanzas <- parseStanzas Scope{scopeSpec = spec, scopeSelf = self, scopeExecutables = executables} sections
  let mainLibraries = [() | StanzaComponent (Library MainLibrary) _ <- stanzas]
  when (length mainLibraries > 1) $ Left "more than one main library"
  let components = [Component kind (blocks tree) | StanzaComponent kind tree <- stanzas]
      -- The last custom-setup stanza is the one cabal keeps.
      setup = listToMaybe (reverse [deps | StanzaSetup deps <- stanzas])
      (ownDependency, ownComponent)
        | spec >= SpecVersion [3, 4] = (\dep -> [dep], id)
        | otherwise = ownSublibraries name components
  dataFiles <- concat <$> traverse (sources "data-files") [fieldValue ls | Field (Name _ "data-files") ls <- header]
  dataDir <- case lastValue "data-dir" header of
    Just value | not (B.null (trimmed value)) -> single "data-dir" value >>= \p -> either (outside "data-dir" p) Right (packagePath p)
    _ -> Right (PackagePath [])
  buildType <- case lastValue "build-type" header of
    Just value -> maybe (Left ("malformed build-type: " ++ B8.unpack value)) Right (buildTypeValue value)
    Nothing
      | spec >= SpecVersion [2, 2] && null [() | StanzaSetup _ <- stanzas] -> Right Simple
      | otherwise -> Right Custom
  Right
    Package
      { packageName = name
      , packageVersion = version
      , packageSpecVersion = spec
      , packageBuildType = buildType
      , packageSetupDepends = fmap (concatMap ownDependency) setup
      , packageFlags = [flag | StanzaFlag flag <- stanzas]
      , packageComponents = map ownComponent components
      , packageDataFiles = dataFiles
      , packageDataDir = dataDir
      }
  where
    isField Field{} = True
    isField Section{} = False
    sectionArgBytes arg = case arg of
      SecArgName _ n -> [n]
      SecArgStr _ n -> [n]
      SecArgOther _ _ -> []

-- | The last value of a field among these, read whole. cabal takes the
-- last of a field given more than once.
required :: String -> (B.ByteString -> Maybe a) -> [Field ann] -> Either String a
required name parse fields = case lastValue (B8.pack name) fields of
  Nothing -> Left ("no " ++ name ++ " field")
  Just value -> maybe (Left ("malformed " ++ name ++ ": " ++ B8.unpack value)) Right (parse value)

lastValue :: B.ByteString -> [Field ann] -> Maybe B.ByteString
lastValue name fields = listToMaybe (reverse [fieldValue ls | Field (Name _ n) ls <- fields, n == name])

-- | A field's lines, joined as cabal's parsers see them.
fieldValue :: [FieldLine ann] -> B.ByteString
fieldValue [FieldLine _ line] = line
fieldValue ls = B.intercalate "\n" [line | FieldLine _ line <- ls]

-------------------------------------------------------------------------------
-- A Configure package's .buildinfo
-------------------------------------------------------------------------------

-- | The @.buildinfo@ a Configure package's configure script writes
-- (DESIGN.md §3), for that package. It is laid out as a file older than
-- sections: the main library's build fields, then each @executable:@
-- field starting an executable's, which run until the next. Every field
-- of the latest @cabal-version@ is read, and nothing that is not a build
-- field; a section is skipped, as cabal skips it.
parseBuildInfo :: Package -> B.ByteString -> Either String BuildInfo
parseBuildInfo pkg input = do
  fields <- either (Left . show) (Right . fst) (Fields.readFields' input)
  let (header, rest) = break isExecutable [(n, fieldValue ls) | Field (Name _ n) ls <- fields]
  library <- if null header then Right Nothing else Just <$> buildFields scope Nothing header
  BuildInfo library <$> executables rest
  where
    isExecutable (n, _) = n == "executable"
    executables fields = case fields of
      [] -> Right []
      (_, value) : rest -> do
        PackageName name <- maybe (Left ("malformed executable: " ++ B8.unpack value)) Right (packageNameValue value)
        let (own, rest') = break isExecutable rest
        fs <- buildFields scope Nothing own
        ((ComponentName name, fs) :) <$> executables rest'
    PackageName self = packageName pkg
    scope =
      Scope
        { scopeSpec = latestSpec
        , scopeSelf = self
        , scopeExecutables = Set.fromList [n | Component (Executable (ComponentName n)) _ <- packageComponents pkg]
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
    trimSpaces = B.dropWhileEnd (== 32) . B.dropWhile (== 32)

-- | The fields cabal's @library@ stanza knows: what makes a field of a
-- file without sections the library's.
libraryFields :: Set.Set B.ByteString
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
specVersion :: B.ByteString -> [Field ann] -> Either String SpecVersion
specVersion input header = case scanned of
  Just v -> rounded v
  Nothing -> case lastValue "cabal-version" header of
    Nothing -> Right (SpecVersion [1, 0])
    Just value -> case versionValue value of
      Just v -> rounded v
      Nothing -> case versionRangeValue value of
        Just range -> rounded (lowerBound range)
        Nothing -> Left ("malformed cabal-version: " ++ B8.unpack value)
  where
    -- @cabal-version : x.y@ or @x.y.z@ on the first line, in any case,
    -- with spaces anywhere.
    scanned = do
      firstLine <- listToMaybe (B8.lines input)
      let squeezed = B8.map lower (B.filter (/= 32) firstLine)
      value <- B.stripPrefix "cabal-version:" squeezed
      Version digits <- versionValue value
      if length digits `elem` [2, 3] && not (B.elem 58 value) then Just (Version digits) else Nothing
    lower c
      | c >= 'A' && c <= 'Z' = toEnum (fromEnum c + 32)
      | otherwise = c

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
  = StanzaComponent ComponentKind Tree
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
data Tree = Tree BuildFields [Branch]

data Branch = Branch Condition Tree (Maybe Tree)

-- | The common stanzas in scope, by name.
type Commons = Map.Map B.ByteString Tree

-- | Every section, left to right: a common stanza is in scope for the
-- sections after it, and may import the ones before it. A field after the
-- first section is ignored, as cabal ignores it.
parseStanzas :: Scope -> [Field Position] -> Either String [Stanza]
parseStanzas scope = go Map.empty
  where
    commonStanzas = scopeSpec scope >= SpecVersion [2, 2]

    go _ [] = Right []
    go commons (Field{} : rest) = go commons rest
    go commons (Section (Name _ name) args body : rest)
      | name == "common" =
          if not commonStanzas
            then go commons rest
            else do
              key <- stanzaName args
              tree <- stanzaTree scope commons Nothing body
              when (Map.member key commons) $ Left ("duplicate common stanza: " ++ B8.unpack key)
              go (Map.insert key tree commons) rest
      | name == "library" && null args = component (Library MainLibrary)
      | name == "library" = named (Library . SubLibrary)
      | name == "executable" = named Executable
      | name == "test-suite" = named TestSuite
      | name == "benchmark" = named Benchmark
      | name == "flag" = do
          key <- stanzaName args
          flag <- flagDeclaration key body
          (StanzaFlag flag :) <$> go commons rest
      | name == "custom-setup" && null args = do
          deps <- concat <$> traverse (\v -> maybe (Left ("malformed setup-depends: " ++ B8.unpack v)) Right (dependencies v)) [fieldValue ls | Field (Name _ "setup-depends") ls <- body]
          (StanzaSetup deps :) <$> go commons rest
      -- foreign-library is not in the model (DESIGN.md §15), nor is
      -- source-repository; any other is no section of cabal's.
      | otherwise = go commons rest
      where
        named kind = do
          key <- stanzaName args
          component (kind (ComponentName (SBS.toShort key)))
        component kind = do
          tree <- stanzaTree scope commons (Just kind) body
          (StanzaComponent kind tree :) <$> go commons rest

-- | The one argument that names a stanza.
stanzaName :: [SectionArg ann] -> Either String B.ByteString
stanzaName args = case args of
  [SecArgName _ n] -> Right n
  [SecArgStr _ n] -> Right n
  [] -> Left "a stanza needs a name"
  _ -> Left "a stanza takes one name"

flagDeclaration :: B.ByteString -> [Field ann] -> Either String FlagDeclaration
flagDeclaration key body = do
  def <- field "default" True
  manual <- field "manual" False
  Right FlagDeclaration{flagName = FlagName (SBS.toShort (B8.map lower key)), flagDefault = def, flagManual = manual}
  where
    field name fallback = case lastValue name body of
      Nothing -> Right fallback
      Just value -> maybe (Left ("malformed " ++ B8.unpack name ++ ": " ++ B8.unpack value)) Right (boolean value)
    lower c
      | c >= 'A' && c <= 'Z' = toEnum (fromEnum c + 32)
      | otherwise = c

-- | A component's or a common stanza's body as a tree, with the common
-- stanzas it imports merged in. An @import@ counts at the top of the
-- stanza, and from @cabal-version: 3.0@ at the top of each conditional's
-- body; anywhere else cabal drops it, and so does this. A common stanza,
-- of no kind, has no component fields.
stanzaTree :: Scope -> Commons -> Maybe ComponentKind -> [Field Position] -> Either String Tree
stanzaTree scope commons kind body0 = do
  (body, imported) <- takeImports body0
  merge imported <$> node body
  where
    spec = scopeSpec scope
    commonStanzas = spec >= SpecVersion [2, 2]
    nestedImports = spec >= SpecVersion [3, 0]
    elifs = spec >= SpecVersion [2, 2]

    takeImports fields = go [] fields
      where
        go imported (Field (Name _ "import") ls : rest)
          | not commonStanzas = go imported rest
          | otherwise = do
              names <- maybe (Left "malformed import") Right (tokens (fieldValue ls))
              found <- traverse (\n -> maybe (Left ("undefined common stanza: " ++ B8.unpack n)) Right (Map.lookup n commons)) names
              go (imported ++ found) rest
        go imported rest = Right (filter (not . isImport) rest, imported)
    isImport (Field (Name _ "import") _) = True
    isImport _ = False

    -- The imported stanza goes in front of the stanza's own fields, and
    -- its conditionals in front of the stanza's.
    merge imported tree = foldr (\(Tree fs bs) (Tree fs' bs') -> Tree (fs <> fs') (bs ++ bs')) tree imported

    node fields0 = do
      (fields, imported) <-
        if nestedImports then takeImports fields0 else Right (filter (not . isImport) fields0, [])
      here <- buildFields scope kind [(n, fieldValue ls) | Field (Name _ n) ls <- fields]
      branches <- concat <$> traverse conditionals (sectionRuns fields)
      Right (merge imported (Tree here branches))

    -- A run of sections between fields: @if@, @elif@ and @else@ chains.
    -- Any other section, and an @else@ or @elif@ with no @if@ before it
    -- in the run, is dropped, as cabal drops it.
    conditionals run = case run of
      [] -> Right []
      (name, args, fields) : rest
        | name == "if" -> do
            cond <- parseCondition args
            ifTrue <- node fields
            (ifFalse, rest') <- alternatives rest
            Right (Branch cond ifTrue ifFalse : rest')
        | otherwise -> conditionals rest

    alternatives run = case run of
      (name, args, fields) : rest
        | name == "else" -> do
            unless (null args) $ Left "an else takes no condition"
            ifFalse <- node fields
            rest' <- conditionals rest
            Right (Just ifFalse, rest')
        | name == "elif" && elifs -> do
            cond <- parseCondition args
            ifTrue <- node fields
            (ifFalse, rest') <- alternatives rest
            -- An elif is an else holding an if.
            Right (Just (Tree mempty [Branch cond ifTrue ifFalse]), rest')
        | name == "elif" -> (,) Nothing <$> conditionals rest
      _ -> (,) Nothing <$> conditionals run

-- | The sections of a body, in runs: sections with no field between them.
sectionRuns :: [Field ann] -> [[(B.ByteString, [SectionArg ann], [Field ann])]]
sectionRuns = filter (not . null) . go []
  where
    go run fields = case fields of
      [] -> [reverse run]
      Field{} : rest -> reverse run : go [] rest
      Section (Name _ name) args body : rest -> go ((name, args, body) : run) rest

-- | The build fields among a body's fields, and those of its component's
-- kind. A field given more than once adds up, in order, but the singular
-- ones, of which cabal reads the last only, an empty one naming none. A
-- field the model does not have is skipped, and so is a field the file's
-- @cabal-version@ does not have yet, as cabal skips it.
--
-- A test suite's or a benchmark's interface is the @type@ given, or else
-- from @cabal-version: 3.8@ @exitcode-stdio-1.0@ where a @main-is@ is,
-- or else a test suite's @detailed-0.9@ where a @test-module@ is. Its
-- @main-is@ is read for @exitcode-stdio-1.0@, which needs one, and is
-- dropped for any other, as cabal drops it.
--
-- Three legacy fields join their successors in a block, wherever each
-- was written: the tools of @build-tools@ after those of
-- @build-tool-depends@, the directories of @hs-source-dir@ after those of
-- @hs-source-dirs@, and the extensions of @extensions@ before those of
-- @default-extensions@.
buildFields :: Scope -> Maybe ComponentKind -> [(B.ByteString, B.ByteString)] -> Either String BuildFields
buildFields Scope{scopeSpec = spec, scopeSelf = self, scopeExecutables = executables} kind fields0 = do
  (fs, legacy, tools) <- foldM add (mempty, mempty, []) fields
  ofKind
    fs
      { buildToolDepends = buildToolDepends fs ++ mapMaybe tool tools
      , hsSourceDirs = hsSourceDirs fs ++ hsSourceDirs legacy
      , defaultExtensions = defaultExtensions legacy ++ defaultExtensions fs
      }
  where
    fields = lastOfSingular (filter available fields0)
    available (name, _) = case Map.lookup name availableSince of
      Just v -> spec >= SpecVersion v
      Nothing -> True

    library = case kind of
      Just (Library _) -> True
      _ -> False

    -- The singular field's value, if it is given and not empty.
    given name = case [v | (n, v) <- fields, n == name, not (B.null (trimmed v))] of
      [] -> Nothing
      vs -> Just (last vs)

    ofKind fs = case kind of
      Just (Library (SubLibrary _)) -> case given "visibility" of
        Nothing -> Right fs
        Just v -> (\x -> fs{visibility = x}) <$> parsed "visibility" v visibilityValue
      Just (Executable _) -> (\m -> fs{mainIs = m}) <$> traverse mainFile (given "main-is")
      Just (TestSuite _) -> run [("exitcode-stdio", [1, 0], ExitcodeStdio), ("detailed", [0, 9], Detailed)] (isJust (given "test-module"))
      Just (Benchmark _) -> run [("exitcode-stdio", [1, 0], ExitcodeStdio)] False
      _ -> Right fs
      where
        run known testModule = do
          written <- traverse (\v -> interfaceOf known <$> parsed "type" v interfaceValue) (given "type")
          let main = given "main-is"
              inferred =
                written
                  <|> (ExitcodeStdio <$ (guard (spec >= SpecVersion [3, 8]) >> main))
                  <|> (Detailed <$ guard testModule)
          case inferred of
            Just ExitcodeStdio -> case main of
              Nothing -> Left "main-is is required for the exitcode-stdio-1.0 type"
              Just m -> (\f -> fs{interface = inferred, mainIs = Just f}) <$> mainFile m
            _ -> Right fs{interface = inferred}
        interfaceOf known (n, Version v) = case [i | (n', v', i) <- known, n' == n, v' == v] of
          i : _ -> i
          [] -> OtherInterface n (Version v)
        mainFile v = single "main-is" v >>= \p -> either (outside "main-is" p) Right (sourceFile p)

    -- A legacy tool is one of the package's own executables, or one of
    -- the tools known to be the executable of a package of its name.
    tool (t, range)
      | t `Set.member` executables = Just (ExeDependency (PackageName self) (ComponentName t) range)
      | t `elem` knownTools = Just (ExeDependency (PackageName t) (ComponentName t) range)
      | otherwise = Nothing
    knownTools = ["hscolour", "haddock", "happy", "alex", "hsc2hs", "c2hs", "cpphs", "hspec-discover"]

    lastOfSingular fs = case fs of
      [] -> []
      f@(n, _) : rest
        | n `elem` singular && any ((== n) . fst) rest -> lastOfSingular rest
        | otherwise -> f : lastOfSingular rest

    singular = ["buildable", "default-language", "main-is", "type", "test-module", "visibility"]

    add (fs, legacy, tools) (name, value)
      | name == "build-tools" = do
          ts <- parsed name value legacyTools
          Right (fs, legacy, tools ++ ts)
      | name == "hs-source-dir" = do
          ds <- sources name value
          Right (fs, legacy{hsSourceDirs = hsSourceDirs legacy ++ ds}, tools)
      | name == "extensions" = do
          es <- parsed name value nameList
          Right (fs, legacy{defaultExtensions = defaultExtensions legacy ++ map Extension es}, tools)
      | otherwise = (\fs' -> (fs', legacy, tools)) <$> field fs name value

    field fs name value = case name of
      "buildable" -> (\b -> fs{buildable = b}) <$> parse boolean
      -- Dependencies
      "build-depends" -> (\xs -> fs{buildDepends = buildDepends fs ++ xs}) <$> parse dependencies
      "build-tool-depends" -> (\xs -> fs{buildToolDepends = buildToolDepends fs ++ xs}) <$> parse exeDependencies
      "pkgconfig-depends" -> (\xs -> fs{pkgconfigDepends = pkgconfigDepends fs ++ xs}) <$> parse (pkgconfigDependencies (spec >= SpecVersion [3, 0]))
      "mixins" -> (\xs -> fs{mixins = mixins fs ++ xs}) <$> parse mixinList
      -- Modules and sources
      "exposed-modules" | library -> (\xs -> fs{exposedModules = exposedModules fs ++ xs}) <$> parse moduleNames
      "reexported-modules" | library -> (\xs -> fs{reexportedModules = reexportedModules fs ++ xs}) <$> parse moduleReexports
      "signatures" | library -> (\xs -> fs{signatures = signatures fs ++ xs}) <$> parse moduleNames
      "other-modules" -> (\xs -> fs{otherModules = otherModules fs ++ xs}) <$> parse moduleNames
      "autogen-modules" -> (\xs -> fs{autogenModules = autogenModules fs ++ xs}) <$> parse moduleNames
      "virtual-modules" -> (\xs -> fs{virtualModules = virtualModules fs ++ xs}) <$> parse moduleNames
      "hs-source-dirs" -> (\xs -> fs{hsSourceDirs = hsSourceDirs fs ++ xs}) <$> sources name value
      "c-sources" -> (\xs -> fs{cSources = cSources fs ++ xs}) <$> sources name value
      "cxx-sources" -> (\xs -> fs{cxxSources = cxxSources fs ++ xs}) <$> sources name value
      "asm-sources" -> (\xs -> fs{asmSources = asmSources fs ++ xs}) <$> sources name value
      "cmm-sources" -> (\xs -> fs{cmmSources = cmmSources fs ++ xs}) <$> sources name value
      "include-dirs" -> (\xs -> fs{includeDirs = includeDirs fs ++ xs}) <$> directories name value
      "includes" -> (\xs -> fs{includes = includes fs ++ xs}) <$> names
      "install-includes" -> (\xs -> fs{installIncludes = installIncludes fs ++ xs}) <$> names
      "autogen-includes" -> (\xs -> fs{autogenIncludes = autogenIncludes fs ++ xs}) <$> names
      -- Languages and extensions
      "default-language"
        | B.null (trimmed value) -> Right fs{defaultLanguage = Nothing}
        | otherwise -> (\x -> fs{defaultLanguage = Just x}) <$> parse languageValue
      "default-extensions" -> (\xs -> fs{defaultExtensions = defaultExtensions fs ++ map Extension xs}) <$> parse nameList
      -- Options
      "ghc-options" -> (\xs -> fs{ghcOptions = ghcOptions fs ++ xs}) <$> options
      "ghc-prof-options" -> (\xs -> fs{ghcProfOptions = ghcProfOptions fs ++ xs}) <$> options
      "ghc-shared-options" -> (\xs -> fs{ghcSharedOptions = ghcSharedOptions fs ++ xs}) <$> options
      "ghc-prof-shared-options" -> (\xs -> fs{ghcProfSharedOptions = ghcProfSharedOptions fs ++ xs}) <$> options
      "cpp-options" -> (\xs -> fs{cppOptions = cppOptions fs ++ xs}) <$> options
      "cc-options" -> (\xs -> fs{ccOptions = ccOptions fs ++ xs}) <$> options
      "cxx-options" -> (\xs -> fs{cxxOptions = cxxOptions fs ++ xs}) <$> options
      "asm-options" -> (\xs -> fs{asmOptions = asmOptions fs ++ xs}) <$> options
      "cmm-options" -> (\xs -> fs{cmmOptions = cmmOptions fs ++ xs}) <$> options
      "ld-options" -> (\xs -> fs{ldOptions = ldOptions fs ++ xs}) <$> options
      "hsc2hs-options" -> (\xs -> fs{hsc2hsOptions = hsc2hsOptions fs ++ xs}) <$> options
      -- Libraries
      "extra-libraries" -> (\xs -> fs{extraLibraries = extraLibraries fs ++ xs}) <$> names
      "extra-libraries-static" -> (\xs -> fs{extraLibrariesStatic = extraLibrariesStatic fs ++ xs}) <$> names
      "extra-ghci-libraries" -> (\xs -> fs{extraGhciLibraries = extraGhciLibraries fs ++ xs}) <$> names
      "extra-bundled-libraries" -> (\xs -> fs{extraBundledLibraries = extraBundledLibraries fs ++ xs}) <$> names
      "extra-library-flavours" -> (\xs -> fs{extraLibraryFlavours = extraLibraryFlavours fs ++ xs}) <$> names
      "extra-dynamic-library-flavours" -> (\xs -> fs{extraDynamicLibraryFlavours = extraDynamicLibraryFlavours fs ++ xs}) <$> names
      "extra-lib-dirs" -> (\xs -> fs{extraLibDirs = extraLibDirs fs ++ xs}) <$> directories name value
      "extra-lib-dirs-static" -> (\xs -> fs{extraLibDirsStatic = extraLibDirsStatic fs ++ xs}) <$> directories name value
      "frameworks" -> (\xs -> fs{frameworks = frameworks fs ++ xs}) <$> names
      "extra-framework-dirs" -> (\xs -> fs{extraFrameworkDirs = extraFrameworkDirs fs ++ xs}) <$> directories name value
      _ -> Right fs
      where
        parse :: (B.ByteString -> Maybe a) -> Either String a
        parse = parsed name value
        options = parse optionList
        names = map SBS.toShort <$> parse tokenList

-- | The fields that hold from a @cabal-version@ on, with it. cabal
-- ignores each in an older file, with a warning.
availableSince :: Map.Map B.ByteString [Int]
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

parsed :: B.ByteString -> B.ByteString -> (B.ByteString -> Maybe a) -> Either String a
parsed name value p = maybe (Left ("malformed " ++ B8.unpack name ++ ": " ++ B8.unpack value)) Right (p value)

-- | Paths to sources of the package, each below it (DESIGN.md §2).
sources :: B.ByteString -> B.ByteString -> Either String [PackagePath]
sources name value = parsed name value tokenList >>= traverse (\p -> either (outside name p) Right (packagePath p))

-- | Search directories, each the package's or the system's.
directories :: B.ByteString -> B.ByteString -> Either String [SearchDir]
directories name value = parsed name value tokenList >>= traverse (\p -> either (outside name p) Right (searchDir p))

-- | A value that is one path, a Haskell string or a run of anything but
-- white space and commas.
single :: B.ByteString -> B.ByteString -> Either String B.ByteString
single name value = case tokenList value of
  Just [p] -> Right p
  _ -> Left ("malformed " ++ B8.unpack name ++ ": " ++ B8.unpack value)

outside :: B.ByteString -> B.ByteString -> PathError -> Either String a
outside name p _ = Left (B8.unpack name ++ ": " ++ B8.unpack p ++ " is outside the package")

-------------------------------------------------------------------------------
-- Guarded blocks
-------------------------------------------------------------------------------

-- | A tree as guarded blocks, in cabal's order: a body's own fields, then
-- its conditionals in order, each what holds when it does and then what
-- holds when it does not. A block without fields is left out.
blocks :: Tree -> [Guarded BuildFields]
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
-- Returns the rewrite of a dependency, for @setup-depends@, and of a
-- component.
ownSublibraries :: PackageName -> [Component] -> (Dependency -> [Dependency], Component -> Component)
ownSublibraries package components = (rewrite, component)
  where
    component c =
      c{componentBlocks = [Guarded g fs{buildDepends = concatMap rewrite (buildDepends fs), mixins = map mixin (mixins fs)} | Guarded g fs <- componentBlocks c]}

    mixin (Mixin (PackageName pn) MainLibrary provides requires)
      | pn `Set.member` sublibraries = Mixin package (SubLibrary (ComponentName pn)) provides requires
    mixin m = m

    sublibraries = Set.fromList (mapMaybe sublibrary components)
    sublibrary c = case componentKind c of
      Library (SubLibrary (ComponentName n)) -> Just n
      _ -> Nothing

    rewrite dep@(Dependency (PackageName pn) range libs)
      | pn `Set.member` sublibraries && MainLibrary `Set.member` libs =
          let internal = Dependency package range (Set.singleton (SubLibrary (ComponentName pn)))
              others = Set.delete MainLibrary libs
           in if Set.null others then [internal] else [internal, Dependency (PackageName pn) range others]
      | otherwise = [dep]
