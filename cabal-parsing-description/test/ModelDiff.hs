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
import Data.List (isSuffixOf, sortOn)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.FilePath ((</>))

import Distribution.CabalSpecVersion (cabalSpecToVersionDigits)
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
import qualified Distribution.Version as C

import Latti.Package
import Latti.Package.Parse (parsePackage)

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
    when (verdict `elem` disagreements) $ do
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

compareOne :: B.ByteString -> (String, [String])
compareOne bytes =
  case (snd (runParseResult (Flat.parseGenericPackageDescription bytes :: ParseResult () C.GenericPackageDescription)), parsePackage bytes) of
    (Right gpd, Right pkg)
      | expected == actual -> ("same", [])
      | fst (patchQuirks bytes) -> ("patched by Cabal-syntax, read as written by the model", [])
      | otherwise -> ("DIFFERENT", difference expected actual)
      where
        expected = normalise (project gpd)
        actual = normalise pkg
    (Right _, Left err)
      -- A published file that Cabal-syntax reads only after patching it,
      -- by its checksum (Distribution.PackageDescription.Quirks).
      | fst (patchQuirks bytes) -> ("patched by Cabal-syntax, refused by the model", [])
      | otherwise -> ("REFUSED BY THE MODEL", [take 300 err])
    (Left _, Right _) -> ("refused by Cabal-syntax, read by the model", [])
    (Left _, Left _) -> ("refused by both", [])

-- | Where two packages differ, shortly.
difference :: Package -> Package -> [String]
difference a b
  | packageName a /= packageName b = ["name: " ++ show (packageName a) ++ " /= " ++ show (packageName b)]
  | packageVersion a /= packageVersion b = ["version: " ++ show (packageVersion a) ++ " /= " ++ show (packageVersion b)]
  | packageSpecVersion a /= packageSpecVersion b = ["cabal-version: " ++ show (packageSpecVersion a) ++ " /= " ++ show (packageSpecVersion b)]
  | packageFlags a /= packageFlags b = ["flags: " ++ show (packageFlags a), "    /= " ++ show (packageFlags b)]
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
normalise :: Package -> Package
normalise pkg =
  pkg{packageComponents = map component (sortOn (rank . componentKind) (packageComponents pkg))}
  where
    rank :: ComponentKind -> Int
    rank kind = case kind of
      Library MainLibrary -> 0
      Library (SubLibrary _) -> 1
      Executable _ -> 2
      TestSuite _ -> 3
      Benchmark _ -> 4
    component c = c{componentBlocks = [Guarded (guard g) (fields fs) | Guarded g fs <- componentBlocks c]}
    fields fs = fs{buildDepends = [Dependency n (range r) ls | Dependency n r ls <- buildDepends fs]}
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
    , packageFlags = [FlagDeclaration (FlagName (text (C.unFlagName (C.flagName f)))) (C.flagDefault f) (C.flagManual f) | f <- C.genPackageFlags gpd]
    , packageComponents =
        concat
          [ [Component (Library MainLibrary) (blocksOf libraryFields t) | Just t <- [C.condLibrary gpd]]
          , [Component (Library (SubLibrary (componentName n))) (blocksOf libraryFields t) | (n, t) <- C.condSubLibraries gpd]
          , [Component (Executable (componentName n)) (blocksOf buildInfoFields t) | (n, t) <- C.condExecutables gpd]
          , [Component (TestSuite (componentName n)) (blocksOf buildInfoFields t) | (n, t) <- C.condTestSuites gpd]
          , [Component (Benchmark (componentName n)) (blocksOf buildInfoFields t) | (n, t) <- C.condBenchmarks gpd]
          ]
    }
  where
    pd = C.packageDescription gpd
    libraryFields lib = (buildInfoFields lib){exposedModules = map moduleName (C.exposedModules lib)}

buildInfoFields :: L.HasBuildInfo a => a -> BuildFields
buildInfoFields a =
  BuildFields
    { buildDepends = map dependency (C.targetBuildDepends bi)
    , exposedModules = []
    , otherModules = map moduleName (C.otherModules bi)
    }
  where
    bi = view L.buildInfo a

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
  Dependency (PackageName (text (C.unPackageName pn))) (versionRange r) (Set.fromList (map library (NES.toList libs)))
  where
    library C.LMainLibName = MainLibrary
    library (C.LSubLibName n) = SubLibrary (componentName n)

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
