{-# LANGUAGE OverloadedStrings #-}

-- | The package model's differential test (DESIGN.md §2, §7): every
-- @.cabal@ file of a corpus read by @latti-package@ and by
-- @Cabal-syntax@, and the model compared with the same projection of
-- @Cabal-syntax@'s 'GenericPackageDescription'.
--
-- A file @Cabal-syntax@ refuses and the model reads is no disagreement:
-- accepting more than cabal is never a problem. A file @Cabal-syntax@
-- reads that the model refuses, or reads differently, is one.
module Main (main) where

import Control.Exception (ErrorCall (..), evaluate, try)
import Control.Monad (forM_, unless, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import qualified Data.ByteString.Short as SBS
import Data.IORef
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, sortOn, stripPrefix)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.FilePath ((</>))

import Distribution.CabalSpecVersion (cabalSpecToVersionDigits)
import Distribution.Compiler (CompilerFlavor (GHC), PerCompilerFlavor (..))
import qualified Distribution.Compat.NonEmptySet as NES
import Distribution.Fields (ParseResult, runParseResult)
import Distribution.FieldGrammar.Parsec (ParsecFieldGrammar, fieldGrammarKnownFieldList)
import qualified Distribution.PackageDescription.FieldGrammar as G
import Distribution.Parsec (PWarnType (PWTUnknownField), PWarning (..), PWarningWithSource (..))
import qualified Distribution.Parsec.Position as CP
import qualified Distribution.ModuleName as CM
import qualified Distribution.PackageDescription as C
import qualified Distribution.PackageDescription.Flat as Flat
import Distribution.PackageDescription.Parsec (parseHookedBuildInfo)
import Distribution.PackageDescription.Quirks (patchQuirks)
import Distribution.Pretty (prettyShow)
import qualified Distribution.Types.BuildInfo.Lens as L
import Distribution.Compat.Lens (view)
import Distribution.Utils.Generic (toUTF8BS)
import Distribution.Utils.Path (SymbolicPathX, getSymbolicPath)
import qualified Distribution.Version as C
import qualified Distribution.System as C
import Distribution.Types.CondTree (simplifyCondTree)

import Latti.Package
import Latti.Fields.Field (Field (..), FieldLine (..), Name (..), SectionArg (..))
import qualified Latti.Fields.Parser as Fields
import Latti.Fields.Position (Position (..))
import Latti.Package.Configure
import Latti.Package.Parse (parseBuildInfo, parsePackage)
import Latti.Package.Path (packagePath, searchDir, sourceFile)
import Latti.Package.Warning (cabalFieldNames, unknownFields)

main :: IO ()
main = do
  args <- getArgs
  unless (cabalFieldNames == knownFieldNames) $ do
    putStrLn "the model's list of cabal's field names is not Cabal-syntax's:"
    putStrLn ("  only the model's: " ++ show (Set.toList (cabalFieldNames `Set.difference` knownFieldNames)))
    putStrLn ("  only Cabal-syntax's: " ++ show (Set.toList (knownFieldNames `Set.difference` cabalFieldNames)))
    exitFailure
  case args of
    "--buildinfo" : rest -> do
      entries <- case rest of
        ["--tar", f] -> map (fmap asBuildInfo) . filter ((".cabal" `isSuffixOf`) . fst) . tarEntries <$> BL.readFile f
        roots -> readAll ".buildinfo" roots
      run (pure . compareBuildInfo) entries
    ["--tar", f] -> run comparePackage . filter ((".cabal" `isSuffixOf`) . fst) . tarEntries =<< BL.readFile f
    [] -> putStrLn "usage: model-differential [--buildinfo] (--tar FILE | DIR-OR-FILE...)" >> exitFailure
    roots -> run comparePackage =<< readAll ".cabal" roots
  where
    readAll suffix roots = do
      files <- concat <$> mapM (collect suffix) roots
      mapM (\f -> (,) f <$> B.readFile f) files

-- | Each file compared, the disagreements shown, and a count of each
-- verdict.
run :: (B.ByteString -> IO (String, [String])) -> [(FilePath, B.ByteString)] -> IO ()
run compareFile entries = do
  tally <- newIORef (Map.empty :: Map.Map String Int)
  shown <- newIORef (Map.empty :: Map.Map String Int)
  forM_ entries $ \(name, bytes) -> do
    (verdict, detail) <- compareFile bytes
    modifyIORef' tally (Map.insertWith (+) verdict 1)
    when (verdict `elem` (pathRule : mainRule : disagreements)) $ do
      n <- Map.findWithDefault 0 verdict <$> readIORef shown
      when (n < 12) $ do
        modifyIORef' shown (Map.insertWith (+) verdict 1)
        putStrLn (verdict ++ ": " ++ name)
        mapM_ (putStrLn . ("  " ++)) detail
  counts <- readIORef tally
  putStrLn ""
  forM_ (Map.toList counts) $ \(v, n) -> putStrLn ("  " ++ v ++ ": " ++ show n)
  unless (all (`Map.notMember` counts) disagreements) exitFailure

comparePackage :: B.ByteString -> IO (String, [String])
comparePackage bytes =
    case compareOne bytes of
      (v, _, Just (gpd, pkg)) -> do
        (v', d) <- compareConfigured gpd pkg
        pure (if v' == "same" then v else v', d)
      (v, d, Nothing) -> pure (v, d)

disagreements :: [String]
disagreements = ["DIFFERENT", "REFUSED BY THE MODEL", "WARNED DIFFERENTLY", "CONFIGURED DIFFERENTLY", "NOT CONFIGURED BY THE MODEL"]

-- | A file with a path to a source outside the package, which the model
-- refuses by design (DESIGN.md §2): shown, and no disagreement.
pathRule :: String
pathRule = "refused by the model's path rule"

-- | A file whose @main-is@ is outside the package from every source
-- directory, which configuring refuses (DESIGN.md §2): shown, and no
-- disagreement.
mainRule :: String
mainRule = "configured: main-is outside the package"

-- | The verdict, and both readings where they are the same, to configure.
compareOne :: B.ByteString -> (String, [String], Maybe (C.GenericPackageDescription, Package))
compareOne bytes = case compareRead bytes of
  Left (v, d) -> (v, d, Nothing)
  Right (warned, gpd, pkg) -> (if warned then warnedSame else "same", [], Just (gpd, pkg))

-- | The same, and with a field no section of cabal's knows, which both
-- warn about.
warnedSame :: String
warnedSame = "same, and both warn about a field cabal does not know"

compareRead :: B.ByteString -> Either (String, [String]) (Bool, C.GenericPackageDescription, Package)
compareRead bytes =
  case (cabalResult, parsePackage bytes) of
    (Right gpd, Right pkg)
      | expected == actual, cabalUnknown == modelUnknown -> Right (not (null modelUnknown), gpd, pkg)
      | expected == actual -> Left ("WARNED DIFFERENTLY", ["cabal: " ++ show cabalUnknown, "model: " ++ show modelUnknown])
      -- Read as written, and as cabal reads it once patched.
      | (True, patched) <- patchQuirks bytes
      , Right pkg' <- parsePackage patched
      , expected == normalise pkg' ->
          Left ("patched by Cabal-syntax, read as written by the model", [])
      | otherwise -> Left ("DIFFERENT", difference expected actual)
      where
        expected = normalise (project gpd)
        actual = normalise pkg
        -- cabal warns about a field its section does not know; the model
        -- about one no section knows.
        cabalUnknown =
          [ (l, c, name)
          | PWarning PWTUnknownField (CP.Position l c) msg <- map pwarning cabalWarnings
          , Just quoted <- [stripPrefix "Unknown field: " msg]
          , [(name, "")] <- [reads quoted]
          , B8.pack name `Set.notMember` knownFieldNames
          , not ("x-" `isPrefixOf` name)
          ]
        modelUnknown = case Fields.readFields bytes of
          Left _ -> []
          Right fields -> [(l, c, B8.unpack n) | Name (Position l c) n <- unknownFields fields]
    (Right _, Left err)
      -- A published file that Cabal-syntax reads only after patching it,
      -- by its checksum (Distribution.PackageDescription.Quirks).
      | fst (patchQuirks bytes) -> Left ("patched by Cabal-syntax, refused by the model", [])
      | "is outside the package" `isInfixOf` err -> Left (pathRule, [err])
      | otherwise -> Left ("REFUSED BY THE MODEL", [take 300 err])
    (Left _, Right _) -> Left ("refused by Cabal-syntax, read by the model", [])
    (Left _, Left _) -> Left ("refused by both", [])
  where
    (cabalWarnings, cabalResult) = runParseResult (Flat.parseGenericPackageDescription bytes :: ParseResult () C.GenericPackageDescription)

-- | Every field name of Cabal-syntax's grammars, and @import@, which
-- cabal reads outside them.
knownFieldNames :: Set.Set B.ByteString
knownFieldNames =
  Set.fromList $
    "import"
      : concat
        [ known G.packageDescriptionFieldGrammar
        , known (G.libraryFieldGrammar C.LMainLibName)
        , known (G.libraryFieldGrammar (C.LSubLibName n))
        , known (G.foreignLibFieldGrammar n)
        , known (G.executableFieldGrammar n)
        , known G.testSuiteFieldGrammar
        , known G.benchmarkFieldGrammar
        , known (G.flagFieldGrammar (C.mkFlagName "x"))
        , known (G.sourceRepoFieldGrammar C.RepoHead)
        , known (G.setupBInfoFieldGrammar False)
        , known G.buildInfoFieldGrammar
        ]
  where
    n = C.mkUnqualComponentName "x"
    known :: ParsecFieldGrammar s a -> [B.ByteString]
    known = fieldGrammarKnownFieldList

-------------------------------------------------------------------------------
-- Configuring
-------------------------------------------------------------------------------

-- | Each component configured by the model and by cabal's walk of its
-- conditional tree ('simplifyCondTree', the step of cabal's
-- @finalizePD@ that picks the blocks), in each environment, with the
-- source directory cabal fills in where none is named.
--
-- cabal refuses to join two blocks that give an executable different
-- @main-is@ values; the model takes the later, and such a file is no
-- disagreement.
compareConfigured :: C.GenericPackageDescription -> Package -> IO (String, [String])
compareConfigured gpd pkg = go environments
  where
    go [] = pure ("same", [])
    go ((platform, compiler, negated) : rest) = do
      let flags = (if negated then Map.map not else id) (defaultFlags pkg)
          env =
            Environment
              { environmentOS = text (prettyShow os)
              , environmentArch = text (prettyShow arch)
              , environmentCompiler = "ghc"
              , environmentCompilerVersion = version compiler
              , environmentFlags = flags
              }
          C.Platform arch os = platform
          cabalEnv v = case v of
            C.OS o -> Right (o == os)
            C.Arch a -> Right (a == arch)
            C.Impl c r -> Right (c == GHC && compiler `C.withinRange` r)
            C.PackageFlag f -> maybe (Left v) Right (Map.lookup (FlagName (text (C.unFlagName f))) flags)
          expected = [(kind, samePaths (fill (normaliseFields spec (configured cabalEnv)))) | (kind, _, configured) <- cabalComponents gpd]
          actual = [(componentKind c, samePaths . normaliseFields spec . configuredFields <$> configure env c) | c <- packageComponents pkg]
          label = prettyShow platform ++ " " ++ prettyShow compiler ++ (if negated then " flags negated" else " default flags")
      cabal <- try (evaluate (length (show expected)))
      case cabal of
        Left (ErrorCall e) -> pure ("configured: refused by cabal's join", [label, take 200 e])
        Right _ -> case [(k, e) | (k, Left e) <- actual] of
          (k, MainOutsidePackage f) : _ -> pure (mainRule, [show k ++ ": " ++ show f])
          (k, e) : _ -> pure ("NOT CONFIGURED BY THE MODEL", [label, show k ++ ": " ++ show e])
          []
            | Map.fromList expected == Map.fromList [(k, fs) | (k, Right fs) <- actual] -> go rest
            | otherwise ->
                pure
                  ( "CONFIGURED DIFFERENTLY"
                  , label
                      : take 6
                        [ line
                        | (k, Right m) <- actual
                        , Just c <- [lookup k expected]
                        , c /= m
                        , line <- show k : fieldDifferences c m
                        ]
                  )
    spec = packageSpecVersion pkg
    -- cabal tells paths apart as written, the model in its form, where
    -- @src@ and @src/@ are one (README): compared with repeats dropped.
    samePaths fs =
      fs
        { hsSourceDirs = nubOrd (hsSourceDirs fs)
        , cSources = nubOrd (cSources fs)
        , cxxSources = nubOrd (cxxSources fs)
        , asmSources = nubOrd (asmSources fs)
        , cmmSources = nubOrd (cmmSources fs)
        , includeDirs = nubOrd (includeDirs fs)
        , extraLibDirs = nubOrd (extraLibDirs fs)
        , extraLibDirsStatic = nubOrd (extraLibDirsStatic fs)
        , extraFrameworkDirs = nubOrd (extraFrameworkDirs fs)
        }
    nubOrd :: Ord a => [a] -> [a]
    nubOrd = step Set.empty
      where
        step _ [] = []
        step seen (x : xs)
          | x `Set.member` seen = step seen xs
          | otherwise = x : step (Set.insert x seen) xs
    fill fs
      | null (hsSourceDirs fs) = fs{hsSourceDirs = [PackagePath []]}
      | otherwise = fs

-- | The fields in which two sets of build fields differ.
fieldDifferences :: BuildFields -> BuildFields -> [String]
fieldDifferences a b =
  concat
    [ ["  " ++ name ++ ": cabal " ++ take 400 (f a), "  " ++ replicate (length name) ' ' ++ "  model " ++ take 400 (f b)]
    | (name, f) <- fields
    , f a /= f b
    ]
  where
    fields =
      [ ("buildable", show . buildable), ("main-is", show . mainIs), ("type", show . interface)
      , ("visibility", show . visibility), ("reexported-modules", show . reexportedModules)
      , ("signatures", show . signatures), ("build-depends", show . buildDepends)
      , ("build-tool-depends", show . buildToolDepends), ("pkgconfig-depends", show . pkgconfigDepends)
      , ("mixins", show . mixins), ("exposed-modules", show . exposedModules)
      , ("other-modules", show . otherModules), ("autogen-modules", show . autogenModules)
      , ("virtual-modules", show . virtualModules), ("hs-source-dirs", show . hsSourceDirs)
      , ("c-sources", show . cSources), ("cxx-sources", show . cxxSources), ("asm-sources", show . asmSources)
      , ("cmm-sources", show . cmmSources), ("include-dirs", show . includeDirs), ("includes", show . includes)
      , ("install-includes", show . installIncludes), ("autogen-includes", show . autogenIncludes)
      , ("default-language", show . defaultLanguage), ("default-extensions", show . defaultExtensions)
      , ("ghc-options", show . ghcOptions), ("ghc-prof-options", show . ghcProfOptions)
      , ("ghc-shared-options", show . ghcSharedOptions), ("ghc-prof-shared-options", show . ghcProfSharedOptions)
      , ("cpp-options", show . cppOptions), ("cc-options", show . ccOptions), ("cxx-options", show . cxxOptions)
      , ("asm-options", show . asmOptions), ("cmm-options", show . cmmOptions), ("ld-options", show . ldOptions)
      , ("hsc2hs-options", show . hsc2hsOptions), ("extra-libraries", show . extraLibraries)
      , ("extra-libraries-static", show . extraLibrariesStatic), ("extra-ghci-libraries", show . extraGhciLibraries)
      , ("extra-bundled-libraries", show . extraBundledLibraries), ("extra-library-flavours", show . extraLibraryFlavours)
      , ("extra-dynamic-library-flavours", show . extraDynamicLibraryFlavours), ("extra-lib-dirs", show . extraLibDirs)
      , ("extra-lib-dirs-static", show . extraLibDirsStatic), ("frameworks", show . frameworks)
      , ("extra-framework-dirs", show . extraFrameworkDirs)
      ]

-- | The platforms and compilers configured for, and whether every flag
-- is the opposite of its default.
environments :: [(C.Platform, C.Version, Bool)]
environments =
  [ (C.Platform C.X86_64 C.Linux, C.mkVersion [9, 12, 2], False)
  , (C.Platform C.X86_64 C.Windows, C.mkVersion [9, 6, 7], True)
  , (C.Platform C.AArch64 C.OSX, C.mkVersion [8, 10, 7], False)
  , (C.Platform C.I386 C.FreeBSD, C.mkVersion [7, 10, 3], True)
  ]

-- | Where two packages differ, shortly.
difference :: Package -> Package -> [String]
difference a b
  | packageName a /= packageName b = ["name: " ++ show (packageName a) ++ " /= " ++ show (packageName b)]
  | packageVersion a /= packageVersion b = ["version: " ++ show (packageVersion a) ++ " /= " ++ show (packageVersion b)]
  | packageSpecVersion a /= packageSpecVersion b = ["cabal-version: " ++ show (packageSpecVersion a) ++ " /= " ++ show (packageSpecVersion b)]
  | packageBuildType a /= packageBuildType b = ["build-type: " ++ show (packageBuildType a) ++ " /= " ++ show (packageBuildType b)]
  | packageSetupDepends a /= packageSetupDepends b = ["setup-depends: " ++ show (packageSetupDepends a), "           /= " ++ show (packageSetupDepends b)]
  | packageFlags a /= packageFlags b = ["flags: " ++ show (packageFlags a), "    /= " ++ show (packageFlags b)]
  | packageDataFiles a /= packageDataFiles b = ["data-files: " ++ show (packageDataFiles a), "         /= " ++ show (packageDataFiles b)]
  | packageDataDir a /= packageDataDir b = ["data-dir: " ++ show (packageDataDir a) ++ " /= " ++ show (packageDataDir b)]
  | map componentKind (packageComponents a) /= map componentKind (packageComponents b) =
      ["components: " ++ show (map componentKind (packageComponents a)), "         /= " ++ show (map componentKind (packageComponents b))]
  | otherwise =
      take 5
        [ line
        | (ca, cb) <- zip (packageComponents a) (packageComponents b)
        , ca /= cb
        , line <- show (componentKind ca) : blockDifference (componentBlocks ca) (componentBlocks cb)
        ]
  where
    blockDifference xs ys
      | length xs /= length ys = ["blocks: " ++ show (length xs) ++ " /= " ++ show (length ys), "  cabal: " ++ take 600 (show xs), "  model: " ++ take 600 (show ys)]
      | otherwise = take 2 (concat [["  cabal: " ++ take 700 (show x), "  model: " ++ take 700 (show y)] | (x, y) <- zip xs ys, x /= y])

-------------------------------------------------------------------------------
-- The same form for both
-------------------------------------------------------------------------------

-- | The model with what cabal does not keep taken out: the order of
-- components of different kinds, and a version range's spelling.
--
-- Before @cabal-version: 3.0@ cabal reads a @pkg-config@ range as one of
-- its own and keeps its intervals, not its operators; the model keeps
-- the operators, and is given cabal's intervals here, by cabal.
normalise :: Package -> Package
normalise pkg =
  pkg
    { packageComponents = map component (sortOn (rank . componentKind) (packageComponents pkg))
    , packageSetupDepends = fmap (map dependencyForm) (packageSetupDepends pkg)
    }
  where
    rank :: ComponentKind -> Int
    rank kind = case kind of
      Library MainLibrary -> 0
      Library (SubLibrary _) -> 1
      Executable _ -> 2
      TestSuite _ -> 3
      Benchmark _ -> 4
    component c = c{componentBlocks = [Guarded (guard g) (normaliseFields (packageSpecVersion pkg) fs) | Guarded g fs <- componentBlocks c]}
    guard c = case c of
      Not x -> Not (guard x)
      And x y -> And (guard x) (guard y)
      Or x y -> Or (guard x) (guard y)
      Impl comp r -> Impl comp (rangeForm r)
      _ -> c

dependencyForm :: Dependency -> Dependency
dependencyForm (Dependency n r ls) = Dependency n (rangeForm r) ls

-- | Build fields with what cabal does not keep taken out, for a file of
-- this @cabal-version@.
normaliseFields :: SpecVersion -> BuildFields -> BuildFields
normaliseFields spec fs =
      fs
        { buildDepends = map dependencyForm (buildDepends fs)
        , buildToolDepends = [ExeDependency n e (rangeForm r) | ExeDependency n e r <- buildToolDepends fs]
        , pkgconfigDepends = [PkgconfigDependency n (if legacyPkgconfig then intervals r else r) | PkgconfigDependency n r <- pkgconfigDepends fs]
        }
  where
    legacyPkgconfig = spec < SpecVersion [3, 0]
    intervals r = pkgconfigRange (C.versionRangeToPkgconfigVersionRange (cabalRange r))
    -- A range the model made from one of cabal's, back as cabal's.
    cabalRange r = case r of
      PcAnyVersion -> C.anyVersion
      PcThisVersion v -> C.thisVersion (cabalVersion v)
      PcLaterVersion v -> C.laterVersion (cabalVersion v)
      PcEarlierVersion v -> C.earlierVersion (cabalVersion v)
      PcOrLaterVersion v -> C.orLaterVersion (cabalVersion v)
      PcOrEarlierVersion v -> C.orEarlierVersion (cabalVersion v)
      PcUnionVersionRanges x y -> C.unionVersionRanges (cabalRange x) (cabalRange y)
      PcIntersectVersionRanges x y -> C.intersectVersionRanges (cabalRange x) (cabalRange y)
    cabalVersion v = C.mkVersion (map (read . B8.unpack) (B8.split '.' (SBS.fromShort v)))

-- | A range in the form cabal keeps: without @-any@, @-none@ and @.*@.
rangeForm :: VersionRange -> VersionRange
rangeForm r = case r of
  AnyVersion -> OrLaterVersion (Version [0])
  NoVersion -> EarlierVersion (Version [0])
  WithinVersion v@(Version ds) -> IntersectVersionRanges (OrLaterVersion v) (EarlierVersion (Version (init ds ++ [last ds + 1])))
  UnionVersionRanges x y -> UnionVersionRanges (rangeForm x) (rangeForm y)
  IntersectVersionRanges x y -> IntersectVersionRanges (rangeForm x) (rangeForm y)
  _ -> r

-------------------------------------------------------------------------------
-- Cabal-syntax's description as the model
-------------------------------------------------------------------------------

project :: C.GenericPackageDescription -> Package
project gpd =
  Package
    { packageName = PackageName (text (C.unPackageName (C.pkgName (C.package pd))))
    , packageVersion = version (C.pkgVersion (C.package pd))
    , packageSpecVersion = SpecVersion (cabalSpecToVersionDigits (C.specVersion pd))
    , packageBuildType = case C.buildType pd of
        C.Simple -> Simple
        C.Configure -> Configure
        C.Custom -> Custom
        C.Hooks -> Hooks
        C.Make -> Make
    , packageSetupDepends = map dependency . C.setupDepends <$> C.setupBuildInfo pd
    , packageFlags = [FlagDeclaration (FlagName (text (C.unFlagName (C.flagName f)))) (C.flagDefault f) (C.flagManual f) | f <- C.genPackageFlags gpd]
    , packageComponents = [Component kind blocks | (kind, blocks, _) <- cabalComponents gpd]
    , packageDataFiles = map source (C.dataFiles pd)
    , packageDataDir = source (C.dataDir pd)
    }
  where
    pd = C.packageDescription gpd

-- | Each component of cabal's description in the model's form: its kind,
-- its blocks, and its build fields as cabal's walk of its conditional
-- tree joins them, by cabal's own joins of its component types.
cabalComponents :: C.GenericPackageDescription -> [(ComponentKind, [Guarded BuildFields], (C.ConfVar -> Either C.ConfVar Bool) -> BuildFields)]
cabalComponents gpd =
  concat
    [ [component (Library MainLibrary) (libraryFields False) t | Just t <- [C.condLibrary gpd]]
    , [component (Library (SubLibrary (componentName n))) (libraryFields True) t | (n, t) <- C.condSubLibraries gpd]
    , [component (Executable (componentName n)) executableFields t | (n, t) <- C.condExecutables gpd]
    , [component (TestSuite (componentName n)) testSuiteFields t | (n, t) <- C.condTestSuites gpd]
    , [component (Benchmark (componentName n)) benchmarkFields t | (n, t) <- C.condBenchmarks gpd]
    ]
  where
    pd = C.packageDescription gpd
    component :: Monoid a => ComponentKind -> (a -> BuildFields) -> C.CondTree C.ConfVar a -> (ComponentKind, [Guarded BuildFields], (C.ConfVar -> Either C.ConfVar Bool) -> BuildFields)
    component kind f t = (kind, blocksOf f t, \env -> f (mempty <> simplifyCondTree env t))
    fieldsOf :: L.HasBuildInfo a => a -> BuildFields
    fieldsOf = buildInfoFields (C.pkgName (C.package pd)) (map fst (C.condExecutables gpd))
    -- The main library's visibility is not a field; the model leaves it
    -- private there.
    libraryFields sub lib =
      (fieldsOf lib)
        { exposedModules = map moduleName (C.exposedModules lib)
        , reexportedModules = [ModuleReexport (packageNameOf <$> p) (moduleName m) (moduleName n) | C.ModuleReexport p m n <- C.reexportedModules lib]
        , signatures = map moduleName (C.signatures lib)
        , visibility = if sub && C.libVisibility lib == C.LibraryVisibilityPublic then Public else Private
        }
    executableFields exe = (fieldsOf exe){mainIs = mainFile (C.modulePath exe)}
    testSuiteFields t = case C.testInterface t of
      C.TestSuiteExeV10 _ f -> (fieldsOf t){interface = Just ExitcodeStdio, mainIs = mainFile f}
      C.TestSuiteLibV09 _ _ -> (fieldsOf t){interface = Just Detailed}
      C.TestSuiteUnsupported tt -> (fieldsOf t){interface = other (prettyShow tt)}
    benchmarkFields b = case C.benchmarkInterface b of
      C.BenchmarkExeV10 _ f -> (fieldsOf b){interface = Just ExitcodeStdio, mainIs = mainFile f}
      C.BenchmarkUnsupported bt -> (fieldsOf b){interface = other (prettyShow bt)}
    -- A type cabal does not know, as it prints it; no type at all is
    -- cabal's empty one, which prints as a dash and an empty version.
    other printed = case break (== '-') (reverse printed) of
      (_, "") -> Nothing
      (_, "-") -> Nothing
      (v, _ : n) -> Just (OtherInterface (text (reverse n)) (Version (map read (splitOn '.' (reverse v)))))
    splitOn c xs = case break (== c) xs of
      (a, []) -> [a]
      (a, _ : rest) -> a : splitOn c rest
    mainFile :: SymbolicPathX k from to -> Maybe SourceFile
    mainFile p = case getSymbolicPath p of
      "" -> Nothing
      f -> Just (either (const (SourceFile 0 ["<absolute>"])) id (sourceFile (toUTF8BS f)))

-- | cabal keeps a path as written; it is given the model's form by the
-- model's own rule, so what is compared is how each was split out.
source :: SymbolicPathX k from to -> PackagePath
source p = either (const (PackagePath ["<outside the package>"])) id (packagePath (toUTF8BS (getSymbolicPath p)))

buildInfoFields :: L.HasBuildInfo a => C.PackageName -> [C.UnqualComponentName] -> a -> BuildFields
buildInfoFields self executables a =
  BuildFields
    { buildable = C.buildable bi
    , mainIs = Nothing
    , interface = Nothing
    , visibility = Private
    , reexportedModules = []
    , signatures = []
    , buildDepends = map dependency (C.targetBuildDepends bi)
    , buildToolDepends =
        [ExeDependency (packageNameOf n) (componentName e) (versionRange r) | C.ExeDependency n e r <- C.buildToolDepends bi]
          ++ [d | C.LegacyExeDependency t r <- C.buildTools bi, Just d <- [legacyTool t (versionRange r)]]
    , pkgconfigDepends = [PkgconfigDependency (text (C.unPkgconfigName n)) (pkgconfigRange r) | C.PkgconfigDependency n r <- C.pkgconfigDepends bi]
    , mixins = [Mixin (packageNameOf n) (library l) (renaming (C.includeProvidesRn i)) (renaming (C.includeRequiresRn i)) | C.Mixin n l i <- C.mixins bi]
    , exposedModules = []
    , otherModules = map moduleName (C.otherModules bi)
    , autogenModules = map moduleName (C.autogenModules bi)
    , virtualModules = map moduleName (C.virtualModules bi)
    , hsSourceDirs = map source (C.hsSourceDirs bi)
    , cSources = map source (C.cSources bi)
    , cxxSources = map source (C.cxxSources bi)
    , asmSources = map source (C.asmSources bi)
    , cmmSources = map source (C.cmmSources bi)
    , includeDirs = map directory (C.includeDirs bi)
    , includes = map (text . getSymbolicPath) (C.includes bi)
    , installIncludes = map (text . getSymbolicPath) (C.installIncludes bi)
    , autogenIncludes = map (text . getSymbolicPath) (C.autogenIncludes bi)
    , defaultLanguage = Language . text . prettyShow <$> C.defaultLanguage bi
    , defaultExtensions = map (Extension . text . prettyShow) (C.oldExtensions bi ++ C.defaultExtensions bi)
    , ghcOptions = ghc C.options
    , ghcProfOptions = ghc C.profOptions
    , ghcSharedOptions = ghc C.sharedOptions
    , ghcProfSharedOptions = ghc C.profSharedOptions
    , cppOptions = map text (C.cppOptions bi)
    , ccOptions = map text (C.ccOptions bi)
    , cxxOptions = map text (C.cxxOptions bi)
    , asmOptions = map text (C.asmOptions bi)
    , cmmOptions = map text (C.cmmOptions bi)
    , ldOptions = map text (C.ldOptions bi)
    , hsc2hsOptions = map text (C.hsc2hsOptions bi)
    , extraLibraries = map text (C.extraLibs bi)
    , extraLibrariesStatic = map text (C.extraLibsStatic bi)
    , extraGhciLibraries = map text (C.extraGHCiLibs bi)
    , extraBundledLibraries = map text (C.extraBundledLibs bi)
    , extraLibraryFlavours = map text (C.extraLibFlavours bi)
    , extraDynamicLibraryFlavours = map text (C.extraDynLibFlavours bi)
    , extraLibDirs = map directory (C.extraLibDirs bi)
    , extraLibDirsStatic = map directory (C.extraLibDirsStatic bi)
    , frameworks = map (text . getSymbolicPath) (C.frameworks bi)
    , extraFrameworkDirs = map directory (C.extraFrameworkDirs bi)
    }
  where
    bi = view L.buildInfo a
    ghc f = case f bi of PerCompilerFlavor xs _ -> map text xs
    directory :: SymbolicPathX k from to -> SearchDir
    directory p = either (const (PackageDir (PackagePath ["<outside the package>"]))) id (searchDir (toUTF8BS (getSymbolicPath p)))
    -- Lattice's own rule for the legacy field (Latti.BuildTools).
    legacyTool t r
      | C.mkUnqualComponentName t `elem` executables = Just (ExeDependency (packageNameOf self) (ComponentName (text t)) r)
      | t `elem` ["hscolour", "haddock", "happy", "alex", "hsc2hs", "c2hs", "cpphs", "hspec-discover"] = Just (ExeDependency (PackageName (text t)) (ComponentName (text t)) r)
      | otherwise = Nothing
    renaming r = case r of
      C.DefaultRenaming -> DefaultRenaming
      C.ModuleRenaming rns -> ModuleRenaming [(moduleName x, moduleName y) | (x, y) <- rns]
      C.HidingRenaming ms -> HidingRenaming (map moduleName ms)

packageNameOf :: C.PackageName -> PackageName
packageNameOf = PackageName . text . C.unPackageName

library :: C.LibraryName -> LibraryName
library C.LMainLibName = MainLibrary
library (C.LSubLibName n) = SubLibrary (componentName n)

pkgconfigRange :: C.PkgconfigVersionRange -> PkgconfigVersionRange
pkgconfigRange r = case r of
  C.PcAnyVersion -> PcAnyVersion
  C.PcThisVersion v -> PcThisVersion (pcVersion v)
  C.PcLaterVersion v -> PcLaterVersion (pcVersion v)
  C.PcEarlierVersion v -> PcEarlierVersion (pcVersion v)
  C.PcOrLaterVersion v -> PcOrLaterVersion (pcVersion v)
  C.PcOrEarlierVersion v -> PcOrEarlierVersion (pcVersion v)
  C.PcUnionVersionRanges x y -> PcUnionVersionRanges (pkgconfigRange x) (pkgconfigRange y)
  C.PcIntersectVersionRanges x y -> PcIntersectVersionRanges (pkgconfigRange x) (pkgconfigRange y)
  where
    pcVersion (C.PkgconfigVersion bytes) = SBS.toShort bytes

blocksOf :: (a -> BuildFields) -> C.CondTree C.ConfVar a -> [Guarded BuildFields]
blocksOf fieldsOf = go []
  where
    go path (C.CondNode a branches) =
      [Guarded (conjunction (reverse path)) fs | let fs = fieldsOf a, fs /= mempty]
        ++ concatMap (branch path) branches
    branch path (C.CondBranch c ifTrue ifFalse) =
      go (condition c : path) ifTrue ++ maybe [] (go (Not (condition c) : path)) ifFalse

condition :: C.Condition C.ConfVar -> Condition
condition c = case c of
  C.Var (C.OS os) -> OS (text (prettyShow os))
  C.Var (C.Arch arch) -> Arch (text (prettyShow arch))
  C.Var (C.PackageFlag f) -> Flag (FlagName (text (C.unFlagName f)))
  C.Var (C.Impl comp r) -> Impl (text (prettyShow comp)) (versionRange r)
  C.Lit b -> Lit b
  C.CNot x -> Not (condition x)
  C.COr x y -> Or (condition x) (condition y)
  C.CAnd x y -> And (condition x) (condition y)

dependency :: C.Dependency -> Dependency
dependency (C.Dependency pn r libs) =
  Dependency (packageNameOf pn) (versionRange r) (Set.fromList (map library (NES.toList libs)))

versionRange :: C.VersionRange -> VersionRange
versionRange = C.cataVersionRange $ \r -> case r of
  C.ThisVersionF v -> ThisVersion (version v)
  C.LaterVersionF v -> LaterVersion (version v)
  C.OrLaterVersionF v -> OrLaterVersion (version v)
  C.EarlierVersionF v -> EarlierVersion (version v)
  C.OrEarlierVersionF v -> OrEarlierVersion (version v)
  C.MajorBoundVersionF v -> MajorBoundVersion (version v)
  C.UnionVersionRangesF x y -> UnionVersionRanges x y
  C.IntersectVersionRangesF x y -> IntersectVersionRanges x y

version :: C.Version -> Version
version = Version . C.versionNumbers

componentName :: C.UnqualComponentName -> ComponentName
componentName = ComponentName . text . C.unUnqualComponentName

moduleName :: CM.ModuleName -> ModuleName
moduleName = ModuleName . text . prettyShow

text :: String -> SBS.ShortByteString
text = SBS.toShort . toUTF8BS

-------------------------------------------------------------------------------
-- A Configure package's .buildinfo
-------------------------------------------------------------------------------

-- | A @.buildinfo@ read by the model and by @Cabal-syntax@'s
-- 'parseHookedBuildInfo', for a package with no executables.
compareBuildInfo :: B.ByteString -> (String, [String])
compareBuildInfo bytes = case (snd (runParseResult (parseHookedBuildInfo bytes)), parseBuildInfo package bytes) of
  (Right (lib, exes), Right info)
    | expected == actual -> ("same", [])
    | otherwise -> ("DIFFERENT", ["cabal: " ++ take 900 (show expected), "model: " ++ take 900 (show actual)])
    where
      fields = normaliseFields latest . buildInfoFields (C.mkPackageName "p") []
      expected = (fields <$> lib, [(componentName n, fields bi) | (n, bi) <- exes])
      actual = (normaliseFields latest <$> buildInfoLibrary info, [(n, normaliseFields latest fs) | (n, fs) <- buildInfoExecutables info])
  (Right _, Left err)
    | "is outside the package" `isInfixOf` err -> (pathRule, [err])
    | otherwise -> ("REFUSED BY THE MODEL", [take 300 err])
  (Left _, Right _) -> ("refused by Cabal-syntax, read by the model", [])
  (Left _, Left _) -> ("refused by both", [])
  where
    latest = SpecVersion [3, 18]
    package = Package (PackageName "p") (Version [0]) latest Configure Nothing [] [] [] (PackagePath [])

-- | A package description as a @.buildinfo@: the fields of its main
-- library, then each executable's after an @executable:@ field naming
-- it. Each value goes on lines of its own, below its field's name.
asBuildInfo :: B.ByteString -> B.ByteString
asBuildInfo bytes = case Fields.readFields bytes of
  Left _ -> B.empty
  Right fields ->
    B.concat $
      concat [map render (plain body) | Section (Name _ "library") [] body <- fields]
        ++ concat
          [ render' "executable" [name] : map render (plain body)
          | Section (Name _ "executable") [SecArgName _ name] body <- fields
          ]
  where
    plain body = [(n, [l | FieldLine _ l <- ls]) | Field (Name _ n) ls <- body]
    render (n, ls) = render' n ls
    render' n ls = B.concat (n : ":" : concat [["\n  ", l] | l <- ls]) <> "\n"

-------------------------------------------------------------------------------
-- The corpus
-------------------------------------------------------------------------------

-- | A minimal streaming tar reader: enough of the format for the Hackage index.
tarEntries :: BL.ByteString -> [(FilePath, B.ByteString)]
tarEntries = go
  where
    go bl
      | BL.length header < 512 = []
      | B.all (== 0) hdr = []
      | otherwise = (name, BL.toStrict body) : go rest
      where
        (header, afterHeader) = BL.splitAt 512 bl
        hdr = BL.toStrict header
        field off len = B8.unpack (B8.takeWhile (/= '\0') (B.take len (B.drop off hdr)))
        name = case field 345 155 of
          "" -> field 0 100
          prefix -> prefix ++ "/" ++ field 0 100
        size =
          foldl (\acc c -> acc * 8 + fromEnum c - fromEnum '0') 0 $
            takeWhile (`elem` ['0' .. '7']) (field 124 12)
        padded = fromIntegral ((size + 511) `div` 512 * 512)
        (body, _) = BL.splitAt (fromIntegral size) afterHeader
        rest = BL.drop padded afterHeader

collect :: String -> FilePath -> IO [FilePath]
collect suffix p = do
  isDir <- doesDirectoryExist p
  if not isDir
    then pure [p | suffix `isSuffixOf` p]
    else do
      entries <- listDirectory p
      concat <$> mapM (collect suffix . (p </>)) (filter (`notElem` skip) entries)
  where
    skip = ["dist-newstyle", ".git", ".jj", "dist"]
