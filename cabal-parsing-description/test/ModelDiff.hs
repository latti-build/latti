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

import Control.Monad (forM_, unless, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import qualified Data.ByteString.Short as SBS
import Data.IORef
import Data.List (isInfixOf, isSuffixOf, sortOn)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.FilePath ((</>))

import Distribution.CabalSpecVersion (cabalSpecToVersionDigits)
import Distribution.Compiler (PerCompilerFlavor (..))
import qualified Distribution.Compat.NonEmptySet as NES
import Distribution.Fields (ParseResult, runParseResult)
import qualified Distribution.ModuleName as CM
import qualified Distribution.PackageDescription as C
import qualified Distribution.PackageDescription.Flat as Flat
import Distribution.PackageDescription.Quirks (patchQuirks)
import Distribution.Pretty (prettyShow)
import qualified Distribution.Types.BuildInfo.Lens as L
import Distribution.Compat.Lens (view)
import Distribution.Utils.Generic (toUTF8BS)
import Distribution.Utils.Path (SymbolicPathX, getSymbolicPath)
import qualified Distribution.Version as C

import Latti.Package
import Latti.Package.Parse (parsePackage)
import Latti.Package.Path (packagePath, searchDir, sourceFile)

main :: IO ()
main = do
  args <- getArgs
  entries <- case args of
    ["--tar", f] -> tarEntries <$> BL.readFile f
    [] -> putStrLn "usage: model-differential (--tar FILE | DIR-OR-FILE...)" >> exitFailure
    roots -> do
      files <- concat <$> mapM collect roots
      mapM (\f -> (,) f <$> B.readFile f) files
  tally <- newIORef (Map.empty :: Map.Map String Int)
  shown <- newIORef (Map.empty :: Map.Map String Int)
  forM_ [e | e@(n, _) <- entries, ".cabal" `isSuffixOf` n] $ \(name, bytes) -> do
    let (verdict, detail) = compareOne bytes
    modifyIORef' tally (Map.insertWith (+) verdict 1)
    when (verdict `elem` (pathRule : disagreements)) $ do
      n <- Map.findWithDefault 0 verdict <$> readIORef shown
      when (n < 12) $ do
        modifyIORef' shown (Map.insertWith (+) verdict 1)
        putStrLn (verdict ++ ": " ++ name)
        mapM_ (putStrLn . ("  " ++)) detail
  counts <- readIORef tally
  putStrLn ""
  forM_ (Map.toList counts) $ \(v, n) -> putStrLn ("  " ++ v ++ ": " ++ show n)
  unless (all (`Map.notMember` counts) disagreements) exitFailure

disagreements :: [String]
disagreements = ["DIFFERENT", "REFUSED BY THE MODEL"]

-- | A file with a path to a source outside the package, which the model
-- refuses by design (DESIGN.md §2): shown, and no disagreement.
pathRule :: String
pathRule = "refused by the model's path rule"

compareOne :: B.ByteString -> (String, [String])
compareOne bytes =
  case (snd (runParseResult (Flat.parseGenericPackageDescription bytes :: ParseResult () C.GenericPackageDescription)), parsePackage bytes) of
    (Right gpd, Right pkg)
      | expected == actual -> ("same", [])
      -- Read as written, and as cabal reads it once patched.
      | (True, patched) <- patchQuirks bytes
      , Right pkg' <- parsePackage patched
      , expected == normalise pkg' ->
          ("patched by Cabal-syntax, read as written by the model", [])
      | otherwise -> ("DIFFERENT", difference expected actual)
      where
        expected = normalise (project gpd)
        actual = normalise pkg
    (Right _, Left err)
      -- A published file that Cabal-syntax reads only after patching it,
      -- by its checksum (Distribution.PackageDescription.Quirks).
      | fst (patchQuirks bytes) -> ("patched by Cabal-syntax, refused by the model", [])
      | "is outside the package" `isInfixOf` err -> (pathRule, [err])
      | otherwise -> ("REFUSED BY THE MODEL", [take 300 err])
    (Left _, Right _) -> ("refused by Cabal-syntax, read by the model", [])
    (Left _, Left _) -> ("refused by both", [])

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
    , packageSetupDepends = fmap (map dep) (packageSetupDepends pkg)
    }
  where
    legacyPkgconfig = packageSpecVersion pkg < SpecVersion [3, 0]
    dep (Dependency n r ls) = Dependency n (range r) ls
    rank :: ComponentKind -> Int
    rank kind = case kind of
      Library MainLibrary -> 0
      Library (SubLibrary _) -> 1
      Executable _ -> 2
      TestSuite _ -> 3
      Benchmark _ -> 4
    component c = c{componentBlocks = [Guarded (guard g) (fields fs) | Guarded g fs <- componentBlocks c]}
    fields fs =
      fs
        { buildDepends = map dep (buildDepends fs)
        , buildToolDepends = [ExeDependency n e (range r) | ExeDependency n e r <- buildToolDepends fs]
        , pkgconfigDepends = [PkgconfigDependency n (if legacyPkgconfig then intervals r else r) | PkgconfigDependency n r <- pkgconfigDepends fs]
        }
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
    guard c = case c of
      Not x -> Not (guard x)
      And x y -> And (guard x) (guard y)
      Or x y -> Or (guard x) (guard y)
      Impl comp r -> Impl comp (range r)
      _ -> c
    range r = case r of
      AnyVersion -> OrLaterVersion (Version [0])
      NoVersion -> EarlierVersion (Version [0])
      WithinVersion v@(Version ds) -> IntersectVersionRanges (OrLaterVersion v) (EarlierVersion (Version (init ds ++ [last ds + 1])))
      UnionVersionRanges x y -> UnionVersionRanges (range x) (range y)
      IntersectVersionRanges x y -> IntersectVersionRanges (range x) (range y)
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
    , packageComponents =
        concat
          [ [Component (Library MainLibrary) (blocksOf (libraryFields False) t) | Just t <- [C.condLibrary gpd]]
          , [Component (Library (SubLibrary (componentName n))) (blocksOf (libraryFields True) t) | (n, t) <- C.condSubLibraries gpd]
          , [Component (Executable (componentName n)) (blocksOf executableFields t) | (n, t) <- C.condExecutables gpd]
          , [Component (TestSuite (componentName n)) (blocksOf testSuiteFields t) | (n, t) <- C.condTestSuites gpd]
          , [Component (Benchmark (componentName n)) (blocksOf benchmarkFields t) | (n, t) <- C.condBenchmarks gpd]
          ]
    , packageDataFiles = map source (C.dataFiles pd)
    , packageDataDir = source (C.dataDir pd)
    }
  where
    pd = C.packageDescription gpd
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

collect :: FilePath -> IO [FilePath]
collect p = do
  isDir <- doesDirectoryExist p
  if not isDir
    then pure [p | ".cabal" `isSuffixOf` p]
    else do
      entries <- listDirectory p
      concat <$> mapM (collect . (p </>)) (filter (`notElem` skip) entries)
  where
    skip = ["dist-newstyle", ".git", ".jj", "dist"]
