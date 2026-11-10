{-# LANGUAGE ExistentialQuantification #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Turning the top-level sections of a cabal file into parsed stanzas.
--
-- @Cabal-syntax@ does this by folding the sections into a half-built
-- 'GenericPackageDescription' inside a @StateT SectionS (ParseResult src)@,
-- reaching for a lens at every step (@stateGpd . L.condTestSuites %= snoc@).
-- Two things are being threaded there, and only one of them actually needs to
-- be: the common stanzas in scope really do accumulate left to right, but the
-- growing package description is just the answer being assembled early.
--
-- So here the fold produces a plain @['Stanza']@ in file order and carries
-- only the common-stanza environment. Assembling those into a
-- 'GenericPackageDescription' is a separate, total function in
-- "Distribution.PackageDescription.Flat" — no state, no lenses, and the
-- \"is there already a main library?\" question is answered by looking at a
-- list rather than by reading back out of the value being built.
module Distribution.PackageDescription.Flat.Sections
  ( Stanza (..)
  , parseStanzas
  , parseFieldsOf
  ) where

import Control.Monad (unless)
import qualified Data.ByteString as B
import Data.List (intercalate)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (catMaybes)
import Data.Traversable (for)

import Distribution.CabalSpecVersion
import Distribution.Compiler (PerCompilerFlavor (..))
import Distribution.Compat.Lens (over)
import Distribution.Compat.Newtype (unpack)
import Distribution.FieldGrammar
  ( Fields
  , ParsecFieldGrammar'
  , Section (..)
  , parseFieldGrammar
  , partitionFields
  , runFieldParser
  , runFieldParser'
  )
import Distribution.FieldGrammar.Newtypes (CommaFSep, List, Token)
import Distribution.FieldGrammar.Parsec (NamelessField (..))
import Distribution.Fields (Field (..), FieldLine (..), FieldName, Name (..), PWarnType (..), SectionArg (..))
import Distribution.Fields.ParseResult
import Distribution.PackageDescription
import Distribution.PackageDescription.FieldGrammar
import Distribution.Parsec (Position (..), parsec)
import Distribution.Pretty (Pretty, prettyShow)
import Distribution.Parsec.FieldLineStream (fieldLineStreamFromBS)
import qualified Distribution.Types.BuildInfo.Lens as L
import Distribution.Utils.Generic (fromUTF8BS)

import Distribution.PackageDescription.Flat.Condition (parseCondition)
import qualified Distribution.PackageDescription.Flat.Values as Values

-------------------------------------------------------------------------------
-- Stanzas
-------------------------------------------------------------------------------

-- | One recognised top-level section, parsed.
--
-- @common@ sections do not appear here: they contribute to the environment the
-- later sections are parsed in rather than to the package.
data Stanza
  = -- | the position lets a second main library point at itself
    StanzaMainLib !Position (CondTree ConfVar Library)
  | StanzaSubLib UnqualComponentName (CondTree ConfVar Library)
  | StanzaForeignLib UnqualComponentName (CondTree ConfVar ForeignLib)
  | StanzaExecutable UnqualComponentName (CondTree ConfVar Executable)
  | StanzaTestSuite UnqualComponentName (CondTree ConfVar TestSuite)
  | StanzaBenchmark UnqualComponentName (CondTree ConfVar Benchmark)
  | StanzaFlag PackageFlag
  | StanzaSetupBuildInfo SetupBuildInfo
  | StanzaSourceRepo SourceRepo

-- | The common stanzas in scope, keyed by name.
type Commons = Map.Map String (CondTree ConfVar BuildInfo)

-- | Parse every top-level section, left to right.
--
-- Left to right matters: a @common@ stanza is only in scope for the sections
-- that follow it, and may itself import the ones before it.
parseStanzas :: CabalSpecVersion -> [Field Position] -> ParseResult src [Stanza]
parseStanzas specVer = go Map.empty
  where
    go _ [] = pure []
    go commons (Field (Name pos name) _ : rest) = do
      parseWarning pos PWTTrailingFields $
        "Ignoring trailing fields after sections: " ++ show name
      go commons rest
    go commons (Section name args fields : rest) = do
      (commons', stanzas) <- parseSection specVer commons name args fields
      (stanzas ++) <$> go commons' rest

-- | Parse one section. Returns the environment to carry forward and whatever
-- stanza the section produced — none, for @common@ and for sections we do not
-- recognise.
parseSection
  :: CabalSpecVersion
  -> Commons
  -> Name Position
  -> [SectionArg Position]
  -> [Field Position]
  -> ParseResult src (Commons, [Stanza])
parseSection specVer commons (Name pos name) args fields
  | name == "common" = do
      if specHasCommonStanzas specVer == NoCommonStanzas
        then do
          parseWarning pos PWTUnknownSection $
            "Ignoring section: common. You should set cabal-version: 2.2 or larger to use common stanzas."
          nothing
        else do
          key <- stanzaName pos args
          -- A common stanza may itself import earlier ones.
          tree <- component buildInfoFieldGrammar ownBuildInfoFields id
          case Map.lookup key commons of
            Just _ -> do
              parseFailure pos $ "Duplicate common stanza: " ++ key
              nothing
            Nothing -> pure (Map.insert key tree commons, [])
  | name == "library"
  , null args = do
      tree <- component (libraryFieldGrammar LMainLibName) ownLibraryFields (libraryFromBuildInfo LMainLibName)
      one (StanzaMainLib pos tree)
  | name == "library" = do
      sublib <- componentName pos args
      let lname = LSubLibName sublib
      tree <- component (libraryFieldGrammar lname) ownLibraryFields (libraryFromBuildInfo lname)
      one (StanzaSubLib sublib tree)
  | name == "foreign-library" = do
      flib <- componentName pos args
      tree <- component (foreignLibFieldGrammar flib) ownBuildInfoFields (foreignLibFromBuildInfo flib)
      requireOnAllBranches
        pos
        ("Foreign library " ++ show (prettyShow flib))
        -- "test types" is what Cabal-syntax says here too. It is a copy-paste
        -- slip in the original, kept so the two produce the same message.
        (missingTypeField "test" knownForeignLibTypes)
        (\fl -> foreignLibType fl /= foreignLibType mempty)
        tree
      one (StanzaForeignLib flib tree)
  | name == "executable" = do
      exe <- componentName pos args
      tree <- component (executableFieldGrammar exe) ownBuildInfoFields (executableFromBuildInfo exe)
      one (StanzaExecutable exe tree)
  | name == "test-suite" = do
      test <- componentName pos args
      stanza <- component testSuiteFieldGrammar ownBuildInfoFields testSuiteFromBuildInfo
      tree <- traverse (validateTestSuite specVer pos) stanza
      requireOnAllBranches
        pos
        ("Test suite " ++ show (prettyShow test))
        (interfaceComplaint specVer "test" knownTestTypes)
        (\ts -> testInterface ts /= testInterface mempty)
        tree
      one (StanzaTestSuite test tree)
  | name == "benchmark" = do
      bench <- componentName pos args
      stanza <- component benchmarkFieldGrammar ownBuildInfoFields benchmarkFromBuildInfo
      tree <- traverse (validateBenchmark specVer pos) stanza
      requireOnAllBranches
        pos
        ("Benchmark " ++ show (prettyShow bench))
        (interfaceComplaint specVer "benchmark" knownBenchmarkTypes)
        (\b -> benchmarkInterface b /= benchmarkInterface mempty)
        tree
      one (StanzaBenchmark bench tree)
  | name == "flag" = do
      raw <- stanzaNameBS pos args
      declared <-
        runFieldParser' [pos] parsec specVer (fieldLineStreamFromBS raw)
          `recoverWith` mkFlagName ""
      flag <- parseFieldsOf specVer fields (flagFieldGrammar declared)
      one (StanzaFlag flag)
  | name == "custom-setup"
  , null args = do
      sbi <- parseFieldsOf specVer fields (setupBInfoFieldGrammar False)
      one (StanzaSetupBuildInfo sbi)
  | name == "source-repository" = do
      kind <- case args of
        [SecArgName argPos declared] ->
          runFieldParser' [argPos] parsec specVer (fieldLineStreamFromBS declared)
            `recoverWith` RepoHead
        [] -> do
          parseFailure pos "'source-repository' requires exactly one argument"
          pure RepoHead
        _ -> do
          parseFailure pos $ "Invalid source-repository kind " ++ show args
          pure RepoHead
      repo <- parseFieldsOf specVer fields (sourceRepoFieldGrammar kind)
      one (StanzaSourceRepo repo)
  | otherwise = do
      parseWarning pos PWTUnknownSection $ "Ignoring section: " ++ show name
      nothing
  where
    nothing = pure (commons, [])
    one stanza = pure (commons, [stanza])

    component
      :: L.HasBuildInfo a
      => ParsecFieldGrammar' a
      -> [OwnField a]
      -> (BuildInfo -> a)
      -> ParseResult src (CondTree ConfVar a)
    component grammar own fromBI = do
      (fields', wrap) <- takeImports specVer commons fromBI fields
      wrap <$> condTree specVer commons grammar own fromBI fields'

    componentName p as = mkUnqualComponentName <$> stanzaName p as

-------------------------------------------------------------------------------
-- "This field must be set on every branch"
-------------------------------------------------------------------------------

-- | Three of the component kinds insist that some field ends up set no matter
-- which way the conditionals go, and all three say so in nearly the same words.
requireOnAllBranches
  :: Monoid a
  => Position
  -> String
  -- ^ what is missing it, e.g. @Test suite \"spec\"@
  -> String
  -- ^ the complaint, one of the two below
  -> (a -> Bool)
  -- ^ has the field been set?
  -> CondTree ConfVar a
  -> ParseResult src ()
requireOnAllBranches pos subject complaint has tree =
  unless (onAllBranches has tree) $ parseFailure pos (subject ++ complaint)

-- | Since @cabal-version: 3.8@ a test suite or benchmark may give @main-is@ and
-- let @type@ be inferred, so from then on the complaint names the other field.
interfaceComplaint :: Pretty t => CabalSpecVersion -> String -> [t] -> String
interfaceComplaint specVer noun kinds
  | specVer >= CabalSpecV3_8 = missingMainIsField
  | otherwise = missingTypeField noun kinds

missingMainIsField :: String
missingMainIsField =
  " is missing required field \"main-is\" or the field "
    ++ "is not present in all conditional branches."

missingTypeField :: Pretty t => String -> [t] -> String
missingTypeField noun kinds =
  " is missing required field \"type\" or the field "
    ++ "is not present in all conditional branches. The "
    ++ "available "
    ++ noun
    ++ " types are: "
    ++ intercalate ", " (map prettyShow kinds)

-- | Does the property hold however the conditionals resolve?
--
-- A node satisfies it if the accumulated value up to that point does; otherwise
-- some branch below must, and a branch only counts when both of its arms do.
onAllBranches :: forall v a. Monoid a => (a -> Bool) -> CondTree v a -> Bool
onAllBranches p = go mempty
  where
    go :: a -> CondTree v a -> Bool
    go acc node =
      let acc' = acc `mappend` condTreeData node
       in p acc' || any (branch acc') (condTreeComponents node)

    branch :: a -> CondBranch v a -> Bool
    branch _ (CondBranch _ _ Nothing) = False
    branch acc (CondBranch _ t (Just e)) = go acc t && go acc e

-------------------------------------------------------------------------------
-- Conditional trees
-------------------------------------------------------------------------------

-- | Parse a stanza body into a conditional tree.
condTree
  :: forall src a
   . L.HasBuildInfo a
  => CabalSpecVersion
  -> Commons
  -> ParsecFieldGrammar' a
  -> [OwnField a]
  -> (BuildInfo -> a)
  -> [Field Position]
  -> ParseResult src (CondTree ConfVar a)
condTree specVer commons grammar own fromBI = node
  where
    hasElif = specHasElif specVer

    node :: [Field Position] -> ParseResult src (CondTree ConfVar a)
    node fields0 = do
      -- Before 3.0 an import is only allowed at the very top of a stanza, which
      -- the caller has already dealt with; anything left here is a stray.
      (fields, wrap) <-
        if specVer >= CabalSpecV3_0
          then takeImports specVer commons fromBI fields0
          else do
            fields1 <- traverse (warnStrayImport specVer) fields0
            pure (catMaybes fields1, id)
      let (plain, sections) = partitionFields fields
          (rest, fill) = takeOwnFields specVer own plain
      here <- fill <$> parseFieldGrammar specVer rest grammar
      branches <- concat <$> traverse conditionals sections
      pure (wrap (CondNode here branches))

    -- A run of sections between fields: @if@ / @elif@ / @else@ chains, and
    -- anything else is a mistake.
    conditionals :: [Section Position] -> ParseResult src [CondBranch ConfVar a]
    conditionals [] = pure []
    conditionals (MkSection (Name pos secName) test fields : rest)
      | secName == "if" = do
          cond <- parseCondition specVer (conditionStart (incPos 2 pos) test) test
          ifTrue <- node fields
          (ifFalse, rest') <- alternatives rest
          pure (CondBranch cond ifTrue ifFalse : rest')
    conditionals (MkSection (Name pos secName) _ _ : rest) = do
      parseWarning pos PWTInvalidSubsection $ "invalid subsection " ++ show secName
      conditionals rest

    alternatives
      :: [Section Position]
      -> ParseResult src (Maybe (CondTree ConfVar a), [CondBranch ConfVar a])
    alternatives [] = pure (Nothing, [])
    alternatives (MkSection (Name pos secName) args fields : rest)
      | secName == "else" = do
          unless (null args) $
            parseFailure pos $
              "`else` section has section arguments " ++ show args
          ifFalse <- node fields
          rest' <- conditionals rest
          pure (Just ifFalse, rest')
      | secName == "elif"
      , hasElif == HasElif = do
          cond <- parseCondition specVer (conditionStart (incPos 4 pos) args) args
          ifTrue <- node fields
          (ifFalse, rest') <- alternatives rest
          -- An @elif@ is an @else@ containing a fresh @if@, so the enclosing
          -- node needs the grammar's empty value.
          empty' <- parseFieldGrammar specVer mempty grammar
          pure (Just (CondNode empty' [CondBranch cond ifTrue ifFalse]), rest')
      | secName == "elif" = do
          parseWarning pos PWTInvalidSubsection $
            "invalid subsection \"elif\". You should set cabal-version: 2.2 or larger to use elif-conditionals."
          (,) Nothing <$> conditionals rest
    alternatives sections = (,) Nothing <$> conditionals sections

-- | Where a condition starts: at its first argument, or — if it has none — just
-- after the keyword, so the error still lands on the right line.
conditionStart :: Position -> [SectionArg Position] -> Position
conditionStart afterKeyword [] = afterKeyword
conditionStart _ (arg : _) = sectionArgPosition arg

sectionArgPosition :: SectionArg ann -> ann
sectionArgPosition (SecArgName p _) = p
sectionArgPosition (SecArgStr p _) = p
sectionArgPosition (SecArgOther p _) = p

incPos :: Int -> Position -> Position
incPos n (Position row col) = Position row (col + n)

-------------------------------------------------------------------------------
-- Fields this package parses itself
-------------------------------------------------------------------------------

-- | A field whose value this package parses with a parser of its own
-- ("Distribution.PackageDescription.Flat.Values") instead of leaving it to
-- the grammar: its name, the parser, and how to add a parsed value to what
-- the grammar produced.
data OwnField a
  = forall v. OwnField FieldName (CabalSpecVersion -> B.ByteString -> Maybe v) (v -> a -> a)

-- | The fields of every component.
ownBuildInfoFields :: L.HasBuildInfo a => [OwnField a]
ownBuildInfoFields =
  [ OwnField "build-depends" Values.dependencies (\ds -> over L.targetBuildDepends (++ ds))
  , OwnField "other-modules" (const Values.moduleNames) (\ms -> over L.otherModules (++ ms))
  , OwnField "default-extensions" (since CabalSpecV1_10 Values.extensions) (\es -> over L.defaultExtensions (++ es))
  , OwnField "other-extensions" (since CabalSpecV1_10 Values.extensions) (\es -> over L.otherExtensions (++ es))
  , OwnField "ghc-options" (const Values.options) (\os -> over L.options (ghc os))
  , OwnField "ghc-prof-options" (const Values.options) (\os -> over L.profOptions (ghc os))
  , OwnField "ghc-shared-options" (const Values.options) (\os -> over L.sharedOptions (ghc os))
  , OwnField "cpp-options" (const Values.options) (\os -> over L.cppOptions (++ os))
  , OwnField "cc-options" (const Values.options) (\os -> over L.ccOptions (++ os))
  , OwnField "ld-options" (const Values.options) (\os -> over L.ldOptions (++ os))
  ]
  where
    -- Below the version a field appeared in, the grammar warns about it;
    -- that is the grammar's to do.
    since v parse specVer
      | specVer >= v = parse
      | otherwise = const Nothing

    ghc os (PerCompilerFlavor g ghcjs) = PerCompilerFlavor (g ++ os) ghcjs

ownLibraryFields :: [OwnField Library]
ownLibraryFields =
  OwnField "exposed-modules" (const Values.moduleNames) (\ms lib -> lib{exposedModules = exposedModules lib ++ ms})
    : ownBuildInfoFields

-- | Take out of a stanza body the fields this package parses itself, and
-- return the rest with a function that fills their values into what the
-- grammar makes of it.
--
-- The parsers answer only where the value raises no warning and no error, so
-- a field they decline stays in the body and the grammar deals with it, in
-- its usual place among the others. That keeps the warnings in the order
-- @Cabal-syntax@ gives them. A field written several times is taken only if
-- every occurrence parses, since the grammar concatenates them.
takeOwnFields :: CabalSpecVersion -> [OwnField a] -> Fields Position -> (Fields Position, a -> a)
takeOwnFields specVer own fields0 = List.foldl' take1 (fields0, id) own
  where
    take1 (fields, fill) (OwnField name parse add) =
      case Map.lookup name fields >>= traverse (parse specVer . value) of
        Nothing -> (fields, fill)
        Just vs -> (Map.delete name fields, \x -> List.foldl' (flip add) (fill x) vs)

    -- The lines of a value, joined as Cabal-syntax's parsers see them.
    value (MkNamelessField _ [FieldLine _ line]) = line
    value (MkNamelessField _ ls) = B.intercalate "\n" [line | FieldLine _ line <- ls]

-------------------------------------------------------------------------------
-- Common stanzas
-------------------------------------------------------------------------------

-- | Strip the @import@ fields from the front of a stanza body and return what
-- they pull in, as a function that merges the imported build info into the tree
-- the rest of the body produces.
--
-- Imports only count at the top: once a real field has been seen, an @import@
-- is a stray and is warned about.
takeImports
  :: L.HasBuildInfo a
  => CabalSpecVersion
  -> Commons
  -> (BuildInfo -> a)
  -> [Field Position]
  -> ParseResult src ([Field Position], CondTree ConfVar a -> CondTree ConfVar a)
takeImports specVer commons fromBI = go []
  where
    go imported (Field (Name pos name) fls : fields)
      | name == "import" =
          if specHasCommonStanzas specVer == NoCommonStanzas
            then do
              parseWarning pos PWTUnknownField $
                "Unknown field: import. You should set cabal-version: 2.2 or larger to use common stanzas"
              go imported fields
            else do
              names <- getStringList <$> runFieldParser pos parsec specVer fls
              found <- for names $ \key -> case Map.lookup key commons of
                Nothing -> do
                  parseFailure pos $ "Undefined common stanza imported: " ++ key
                  pure Nothing
                Just tree -> pure (Just tree)
              go (imported ++ catMaybes found) fields
    go imported fields = do
      fields' <- catMaybes <$> traverse (warnStrayImport specVer) fields
      pure (fields', \tree -> foldr (mergeCommon fromBI) tree imported)

    getStringList :: List CommaFSep Token String -> [String]
    getStringList = unpack

-- | An @import@ that is not at the top of its stanza. Warn, and drop it.
warnStrayImport :: CabalSpecVersion -> Field Position -> ParseResult src (Maybe (Field Position))
warnStrayImport specVer (Field (Name pos name) _)
  | name == "import" = do
      parseWarning pos PWTUnknownField $
        if specHasCommonStanzas specVer == NoCommonStanzas
          then "Unknown field: import. You should set cabal-version: 2.2 or larger to use common stanzas"
          else "Unknown field: import. Common stanza imports should be at the top of the enclosing section"
      pure Nothing
warnStrayImport _ field = pure (Just field)

-- | Merge an imported common stanza into a tree.
--
-- The imported build info goes /in front of/ the stanza's own, so the stanza
-- wins where the two disagree, and the imported conditionals are prepended to
-- the stanza's.
mergeCommon
  :: L.HasBuildInfo a
  => (BuildInfo -> a)
  -> CondTree ConfVar BuildInfo
  -> CondTree ConfVar a
  -> CondTree ConfVar a
mergeCommon fromBI (CondNode bi biBranches) (CondNode x branches) =
  CondNode (over L.buildInfo (bi <>) x) (map (fmap fromBI) biBranches ++ branches)

-------------------------------------------------------------------------------
-- Plain (non-conditional) stanza bodies
-------------------------------------------------------------------------------

-- | Parse a stanza body that may not contain conditionals: flags,
-- @custom-setup@ and @source-repository@.
parseFieldsOf
  :: CabalSpecVersion
  -> [Field Position]
  -> ParsecFieldGrammar' a
  -> ParseResult src a
parseFieldsOf specVer fields grammar = do
  let (plain, sections) = partitionFields fields
  mapM_ (mapM_ rejectSubsection) sections
  parseFieldGrammar specVer plain grammar
  where
    rejectSubsection (MkSection (Name pos name) _ _) =
      parseFailure pos $ "invalid subsection " ++ show name

-------------------------------------------------------------------------------
-- Naming a stanza
-------------------------------------------------------------------------------

-- | The single argument that names a stanza. Missing or malformed names are
-- reported and recovered from as the empty name, so that the rest of the file
-- still gets checked.
stanzaNameBS :: Position -> [SectionArg Position] -> ParseResult src B.ByteString
stanzaNameBS pos args = case args of
  [SecArgName _ n] -> pure n
  [SecArgStr _ n] -> pure n
  [] -> do
    parseFailure pos "name required"
    pure ""
  _ -> do
    parseFailure pos $ "Invalid name " ++ show args
    pure ""

stanzaName :: Position -> [SectionArg Position] -> ParseResult src String
stanzaName pos args = fromUTF8BS <$> stanzaNameBS pos args

-------------------------------------------------------------------------------
-- Building a component from nothing but a BuildInfo
-------------------------------------------------------------------------------

-- These turn an imported common stanza's conditional branches, which carry
-- only a 'BuildInfo', into branches of the importing component's type.

libraryFromBuildInfo :: LibraryName -> BuildInfo -> Library
libraryFromBuildInfo n bi =
  emptyLibrary
    { libName = n
    , libVisibility = case n of
        LMainLibName -> LibraryVisibilityPublic
        LSubLibName _ -> LibraryVisibilityPrivate
    , libBuildInfo = bi
    }

foreignLibFromBuildInfo :: UnqualComponentName -> BuildInfo -> ForeignLib
foreignLibFromBuildInfo n bi = emptyForeignLib {foreignLibName = n, foreignLibBuildInfo = bi}

executableFromBuildInfo :: UnqualComponentName -> BuildInfo -> Executable
executableFromBuildInfo n bi = emptyExecutable {exeName = n, buildInfo = bi}

testSuiteFromBuildInfo :: BuildInfo -> TestSuiteStanza
testSuiteFromBuildInfo bi = TestSuiteStanza Nothing Nothing Nothing bi []

benchmarkFromBuildInfo :: BuildInfo -> BenchmarkStanza
benchmarkFromBuildInfo = BenchmarkStanza Nothing Nothing Nothing
