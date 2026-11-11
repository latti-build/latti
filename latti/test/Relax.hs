{-# LANGUAGE OverloadedStrings #-}

-- | @allow-newer:@ and @allow-older:@ over the package model
-- ("Latti.Relax") against cabal-install's relaxation of @Cabal-syntax@'s
-- ranges: for every range, each bound dropped in each form, the model's
-- result converted at the solver's boundary allows the versions cabal's
-- result allows, compared as cabal's intervals.
--
-- The ranges are every range of the shapes below, and every range of
-- @build-depends@ and @setup-depends@ in the packages @latti.lock@ pins,
-- kept in @test/relax-ranges.txt@. That file is what
--
-- > cabal run latti:test:relax -- --pinned INDEX.tar ../latti.lock
--
-- prints, run from @latti/@ with the Hackage index the lock was made at:
-- every revision of a pinned version is read.
module Main (main) where

import Control.Monad (unless)
import qualified Codec.Archive.Tar as Tar
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import Data.List (intercalate, isPrefixOf, stripPrefix)
import Data.Maybe (mapMaybe)
import qualified Data.Set as Set
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)

import qualified Distribution.Types.VersionInterval as C
import qualified Distribution.Version as C

import Latti.Package
import Latti.Package.Parse (Validation (..), parsePackage)
import Latti.Package.Solver (cabalVersionRange)
import Latti.Relax

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--pinned", tar, lock] -> printPinned tar lock
    [] -> runChecks
    _ -> do
      hPutStrLn stderr "usage: relax [--pinned INDEX.tar LOCK]"
      exitFailure

runChecks :: IO ()
runChecks = do
  fixture <- B8.lines <$> BS.readFile "test/relax-ranges.txt"
  pinned <- traverse readFixture fixture
  let ranges = enumerated ++ pinned
      failures =
        [ (bound, form, r)
        | r <- ranges
        , bound <- [Upper, Lower]
        , form <- [Every, Caret]
        , not (agrees bound form r)
        ]
  results <- sequence (packageChecks : [report f | f <- take 20 failures])
  putStrLn
    ( show (length ranges) ++ " ranges ("
        ++ show (length pinned) ++ " of the pinned packages), "
        ++ show (length failures) ++ " disagreements"
    )
  unless (null failures && and results) exitFailure
  where
    report (bound, form, r) = do
      putStrLn ("FAIL " ++ show bound ++ " " ++ show form ++ " " ++ render r)
      putStrLn ("  model: " ++ show (C.asVersionIntervals (cabalVersionRange (relaxRange bound form r))))
      putStrLn ("  cabal: " ++ show (C.asVersionIntervals (cabal bound form (cabalVersionRange r))))
      pure False

    readFixture line = case rangeOf line of
      Just r | B8.pack (render r) == line -> pure r
      _ -> do
        putStrLn ("FAIL test/relax-ranges.txt: " ++ B8.unpack line ++ " does not read back as written")
        exitFailure

-- | Whether the model's relaxation allows what cabal's does.
agrees :: Bound -> Form -> VersionRange -> Bool
agrees bound form r =
  C.asVersionIntervals (cabalVersionRange (relaxRange bound form r))
    == C.asVersionIntervals (cabal bound form (cabalVersionRange r))

-- | cabal-install's relaxation ("Distribution.Client.Dependency",
-- @removeBound@).
cabal :: Bound -> Form -> C.VersionRange -> C.VersionRange
cabal Upper Every = C.removeUpperBound
cabal Lower Every = C.removeLowerBound
cabal Upper Caret = C.transformCaretUpper
cabal Lower Caret = C.transformCaretLower

-------------------------------------------------------------------------------
-- The shapes
-------------------------------------------------------------------------------

-- | Every comparison of every operator with each version, and the two
-- constants; every union and intersection of two of them; and every
-- range of three over fewer versions, nested either way.
enumerated :: [VersionRange]
enumerated = leaves wide ++ pairs ++ triples
  where
    wide = map Version [[0], [0, 0], [0, 1], [1], [1, 0], [1, 2], [1, 2, 3], [2], [2, 0, 1]]
    narrow = map Version [[0], [1], [1, 2]]
    leaves vs =
      [AnyVersion, NoVersion]
        ++ [ op v
           | v <- vs
           , op <- [ThisVersion, LaterVersion, OrLaterVersion, EarlierVersion, OrEarlierVersion, MajorBoundVersion, WithinVersion]
           ]
    ops = [UnionVersionRanges, IntersectVersionRanges]
    pairs = [op a b | a <- leaves wide, b <- leaves wide, op <- ops]
    triples =
      concat
        [ [op a (op' b c), op (op' a b) c]
        | a <- leaves narrow
        , b <- leaves narrow
        , c <- leaves narrow
        , op <- ops
        , op' <- ops
        ]

-------------------------------------------------------------------------------
-- A package's dependencies
-------------------------------------------------------------------------------

-- | 'relaxDependencies' on a package: @build-depends@ in every block and
-- @setup-depends@, for the packages named only, and no build tool.
packageChecks :: IO Bool
packageChecks = case parsePackage file of
  Failure es -> do
    putStrLn ("FAIL the package does not read: " ++ show es)
    pure False
  Success pkg -> do
    let relaxed = relaxDependencies Upper how pkg
        expected = mapRanges relax pkg
        how (PackageName n)
          | n == "foo" = Just Every
          | n == "bar" = Just Caret
          | otherwise = Nothing
        relax (PackageName n) r
          | n == "foo" = relaxRange Upper Every r
          | n == "bar" = relaxRange Upper Caret r
          | otherwise = r
    if relaxed == expected && relaxed /= pkg
      then pure True
      else do
        putStrLn "FAIL relaxDependencies"
        pure False
  where
    file =
      B8.unlines
        [ "cabal-version: 3.0"
        , "name: p"
        , "version: 1"
        , "build-type: Custom"
        , "custom-setup"
        , "  setup-depends: foo >= 1 && < 2, baz < 3"
        , "library"
        , "  build-depends: foo ^>= 1.2, bar ^>= 2 && < 2.1, baz < 3"
        , "  build-tool-depends: foo:foo < 2"
        , "  if os(windows)"
        , "    build-depends: foo < 4, bar ^>= 3"
        ]
    mapRanges f pkg =
      (mapBuildFields (\fs -> fs{buildDepends = map (dep f) (buildDepends fs)}) pkg)
        { packageSetupDepends = map (dep f) <$> packageSetupDepends pkg
        }
    dep f (Dependency n r libs) = Dependency n (f n r) libs

-------------------------------------------------------------------------------
-- Ranges as text
-------------------------------------------------------------------------------

-- | A range as cabal writes one, with every union and intersection in
-- parentheses, so that it reads back as itself.
render :: VersionRange -> String
render r = case r of
  AnyVersion -> "-any"
  NoVersion -> "-none"
  ThisVersion v -> "==" ++ version v
  LaterVersion v -> ">" ++ version v
  OrLaterVersion v -> ">=" ++ version v
  EarlierVersion v -> "<" ++ version v
  OrEarlierVersion v -> "<=" ++ version v
  MajorBoundVersion v -> "^>=" ++ version v
  WithinVersion v -> "==" ++ version v ++ ".*"
  UnionVersionRanges a b -> "(" ++ render a ++ " || " ++ render b ++ ")"
  IntersectVersionRanges a b -> "(" ++ render a ++ " && " ++ render b ++ ")"
  where
    version (Version ds) = intercalate "." (map show ds)

-- | A range read as the model reads one in @build-depends@.
rangeOf :: BS.ByteString -> Maybe VersionRange
rangeOf text = case parsePackage file of
  Success pkg
    | Just [Guarded _ c] <- packageLibrary pkg
    , [Dependency _ r _] <- buildDepends (componentBuildFields c) ->
        Just r
  _ -> Nothing
  where
    file = B8.unlines ["cabal-version: 3.0", "name: t", "version: 0", "library", "  build-depends: p " <> text]

-------------------------------------------------------------------------------
-- The pinned packages
-------------------------------------------------------------------------------

-- | Every range of the @build-depends@ and @setup-depends@ of the Hackage
-- packages a lock pins, in every revision of the version pinned, rendered,
-- once each, in order.
printPinned :: FilePath -> FilePath -> IO ()
printPinned tar lock = do
  pins <- hackagePins <$> readFile lock
  index <- BL.readFile tar
  let wanted = Set.fromList [n ++ "/" ++ v ++ "/" ++ n ++ ".cabal" | (n, v) <- pins]
      files = Tar.foldEntries (entry wanted) [] (const []) (Tar.read index)
      packages = [(path, parsePackage bytes) | (path, bytes) <- files]
  ranges <- fmap concat . traverse ranges' $ packages
  let rendered = Set.toList (Set.fromList (map render ranges))
  unless (all (\t -> fmap render (rangeOf (B8.pack t)) == Just t) rendered) $ do
    hPutStrLn stderr "a rendered range does not read back as itself"
    exitFailure
  mapM_ putStrLn rendered
  where
    entry wanted e rest = case Tar.entryContent e of
      Tar.NormalFile content _
        | Tar.entryPath e `Set.member` wanted -> (Tar.entryPath e, BL.toStrict content) : rest
      _ -> rest
    ranges' (path, parsed) = case parsed of
      Success pkg ->
        pure $
          [r | Dependency _ r _ <- concat (packageSetupDepends pkg)]
            ++ [ r
               | (_, blocks) <- components pkg
               , Guarded _ fs <- blocks
               , Dependency _ r _ <- buildDepends fs
               ]
      Failure es -> do
        hPutStrLn stderr (path ++ ": " ++ show es)
        exitFailure

-- | The name and version of every package of a lock that comes from
-- Hackage.
hackagePins :: String -> [(String, String)]
hackagePins = go . lines
  where
    go ls = case ls of
      [] -> []
      l : rest
        | Just name <- stripPrefix "package " l ->
            let (fields, rest') = span ("    " `isPrefixOf`) rest
                field k = mapMaybe (stripPrefix ("    " ++ k ++ ": ")) fields
             in case (field "version", field "source") of
                  ([v], ["hackage"]) -> (name, v) : go rest'
                  _ -> go rest'
        | otherwise -> go rest
