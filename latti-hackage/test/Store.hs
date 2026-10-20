-- | Tests for "Latti.Hackage.Store".
--
-- The codec first: an entry must come back equal to what went in, and the
-- test suites and benchmarks must be skipped rather than decoded, which an
-- entry whose deferred sections are not CBOR at all shows. Then the store on
-- disk: what an extension adds, what a lookup serves and what it refuses, and
-- what a stale or missing store is.
module Main (main) where

import Codec.Serialise (deserialise, deserialiseOrFail, serialise)
import Control.Exception (evaluate, try)
import Control.Monad (unless)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as B8
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Word (Word32)
import Distribution.PackageDescription.Flat (parseGenericPackageDescriptionMaybe)
import Distribution.Types.PackageName (PackageName, mkPackageName)
import Distribution.Types.Version (Version, mkVersion)
import Latti.Hackage.Store
import PubGrub.Cabal.Flatten (StoredRelease (..), toStored)
import System.Directory (createDirectory, getTemporaryDirectory, removeDirectoryRecursive)
import System.Exit (exitFailure)
import System.FilePath ((</>))

main :: IO ()
main = do
    tmp <- getTemporaryDirectory
    let dir = tmp </> "latti-hackage-store-test"
    _ <- try (removeDirectoryRecursive dir) :: IO (Either IOError ())
    createDirectory dir
    results <-
        sequence
            ( [roundTrip name src | (name, src) <- sources]
                ++ [deferredSkipped, storeOnDisk dir, staleFormat dir]
            )
    removeDirectoryRecursive dir
    let failures = length (filter not results)
    unless (failures == 0) $ do
        putStrLn (show failures ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

check :: String -> Bool -> IO Bool
check label ok = do
    unless ok (putStrLn ("FAIL: " ++ label))
    pure ok

checkAll :: String -> [(String, Bool)] -> IO Bool
checkAll label cases = and <$> mapM (\(what, ok) -> check (label ++ ": " ++ what) ok) cases

reduce :: BS.ByteString -> Maybe StoredRelease
reduce = fmap toStored . parseGenericPackageDescriptionMaybe

storedOf :: String -> StoredRelease
storedOf src = maybe (error ("the test .cabal does not parse:\n" ++ src)) id (reduce (B8.pack src))

-------------------------------------------------------------------------------
-- The codec
-------------------------------------------------------------------------------

-- | The shapes a codec could lose: else branches, os, arch and impl
-- conditions, flags, every kind of component, build tools and setup
-- dependencies, pkg-config dependencies.
sources :: [(String, String)]
sources =
    [ ("plain library", unlines ["name: p", "version: 1.0", "library", "  build-depends: base >=4 && <5, containers"])
    ,
        ( "every component, tools and setup"
        , unlines
            [ "cabal-version: 2.4"
            , "name: p"
            , "version: 1.0"
            , "build-type: Custom"
            , "custom-setup"
            , "  setup-depends: base, Cabal >=3.0"
            , "flag gen"
            , "  default: True"
            , "library"
            , "  build-depends: base"
            , "  build-tools: hsc2hs"
            , "  if flag(gen)"
            , "    build-tool-depends: alex:alex >=3"
            , "library sub"
            , "  build-depends: subdep >=1"
            , "executable gen"
            , "  main-is: Gen.hs"
            , "  build-depends: base"
            , "test-suite spec"
            , "  type: exitcode-stdio-1.0"
            , "  main-is: Spec.hs"
            , "  build-depends: base, p, hspec"
            , "  if flag(gen)"
            , "    build-depends: tasty"
            , "benchmark bench"
            , "  type: exitcode-stdio-1.0"
            , "  main-is: Bench.hs"
            , "  build-depends: base, criterion"
            , "  buildable: False"
            ]
        )
    ,
        ( "conditions and an else branch"
        , unlines
            [ "name: p"
            , "version: 1.0"
            , "flag fast"
            , "  default: False"
            , "  manual: True"
            , "library"
            , "  build-depends: base"
            , "  pkgconfig-depends: zlib >=1.2"
            , "  if os(windows)"
            , "    build-depends: Win32 >=2"
            , "  if arch(x86_64) && impl(ghc >= 9.4)"
            , "    build-depends: wide >=1"
            , "  if flag(fast)"
            , "    build-depends: fastdep >=2 && <3"
            , "  else"
            , "    build-depends: slowdep >=1"
            ]
        )
    ]

-- | An entry comes back equal, test suites and benchmarks included.
roundTrip :: String -> String -> IO Bool
roundTrip name src =
    let stored = storedOf src
     in check ("round trip: " ++ name) (deserialise (serialise stored) == stored)

-- | An entry whose deferred sections are not CBOR still decodes, and only
-- forcing them finds the damage. The tuple spells the entry's layout.
deferredSkipped :: IO Bool
deferredSkipped = do
    let stored = storedOf (snd (sources !! 1))
        garbage = BS.pack [0xff]
        damaged =
            serialise
                (srFlags stored, srManual stored, srLibrary stored, srOthers stored, garbage, garbage, srSetup stored)
    case deserialiseOrFail damaged of
        Left _ -> check "deferred: the entry around the damage decodes" False
        Right sr -> do
            forced <- try (evaluate (length (srTests sr)))
            checkAll
                "deferred"
                [ ("the library survives", srLibrary sr == srLibrary stored)
                , ("the setup dependencies survive", srSetup sr == srSetup stored)
                , ("forcing the test suites throws", either (\(StoreCorrupt _) -> True) (const False) forced)
                ]

-------------------------------------------------------------------------------
-- The store on disk
-------------------------------------------------------------------------------

-- | Three revisions at blocks 9, 5 and 12 (two of one release), and one file
-- that does not parse, at block 20.
entries :: Map.Map Word32 (PackageName, Version, String)
entries =
    Map.fromList
        [ (9, (mkPackageName "p", mkVersion [1, 0], unlines ["name: p", "version: 1.0", "library", "  build-depends: base"]))
        , (5, (mkPackageName "q", mkVersion [2], unlines ["name: q", "version: 2", "library", "  build-depends: p >=1"]))
        , (12, (mkPackageName "p", mkVersion [1, 0], unlines ["name: p", "version: 1.0", "library", "  build-depends: base, text"]))
        , (20, (mkPackageName "r", mkVersion [1], "name: r\nversion: 1\nlibrary\n  build-depends: base >=\n"))
        ]

wantedOf :: [Word32] -> [(Word32, PackageName, Version)]
wantedOf blks = [(blk, pn, v) | blk <- blks, Just (pn, v, _) <- [Map.lookup blk entries]]

storeOnDisk :: FilePath -> IO Bool
storeOnDisk dir = do
    readCount <- newIORef (0 :: Int)
    let readBytes blk = do
            modifyIORef' readCount (+ 1)
            pure (maybe BS.empty (\(_, _, src) -> B8.pack src) (Map.lookup blk entries))
        extend blks = extendStore dir (wantedOf blks) readBytes reduce (\_ _ -> pure ())
        expected blk = (\(_, _, src) -> storedOf src) <$> Map.lookup blk entries
    none <- openStore dir
    first <- extend [9, 5]
    readsFirst <- readIORef readCount
    again <- extend [9, 5]
    readsAgain <- readIORef readCount
    second <- extend [9, 5, 12, 20]
    found <- openStore dir
    case found of
        Nothing -> check "store: opens after an extension" False
        Just store -> do
            p9 <- srLookup store (mkPackageName "p") (mkVersion [1, 0]) 9
            q5 <- srLookup store (mkPackageName "q") (mkVersion [2]) 5
            p12 <- srLookup store (mkPackageName "p") (mkVersion [1, 0]) 12
            r20 <- srLookup store (mkPackageName "r") (mkVersion [1]) 20
            unknown <- srLookup store (mkPackageName "p") (mkVersion [1, 0]) 7
            otherVersion <- srLookup store (mkPackageName "p") (mkVersion [1, 0, 1]) 9
            otherName <- srLookup store (mkPackageName "q") (mkVersion [1, 0]) 9
            checkAll
                "store"
                [ ("no store before the first extension", null none)
                , ("the first extension adds both entries", first == 2)
                , ("an extension with nothing new adds nothing", again == 0)
                , ("and reads nothing", readsAgain == readsFirst)
                , ("a later extension adds only what is new and parses", second == 1)
                , ("each entry is served at its block", p9 == expected 9 && q5 == expected 5 && p12 == expected 12)
                , ("two revisions of one release are two entries", p9 /= p12)
                , ("a file that does not parse is not stored", null r20)
                , ("an unknown block is a miss", null unknown)
                , ("a block with another version is a miss", null otherVersion)
                , ("a block with another name is a miss", null otherName)
                ]

-- | An index of another format is no store, and the next extension starts
-- again from nothing.
staleFormat :: FilePath -> IO Bool
staleFormat dir = do
    let StorePaths{spIndex} = storePaths dir
    BS.writeFile spIndex (BS.pack [0, 0, 0, 0, 0, 0, 0, 0])
    stale <- openStore dir
    rebuilt <- extendStore dir (wantedOf [9]) (\blk -> pure (maybe BS.empty (\(_, _, src) -> B8.pack src) (Map.lookup blk entries))) reduce (\_ _ -> pure ())
    found <- openStore dir
    p9 <- maybe (pure Nothing) (\s -> srLookup s (mkPackageName "p") (mkVersion [1, 0]) 9) found
    checkAll
        "stale format"
        [ ("is no store", null stale)
        , ("is rebuilt by the next extension", rebuilt == 1)
        , ("which serves its entry", p9 == Just (storedOf (let (_, _, src) = entries Map.! 9 in src)))
        ]
