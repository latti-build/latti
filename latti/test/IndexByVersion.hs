-- | Tests for "Latti.IndexByVersion": every version of a cache is found with
-- its entries in order, versions it does not have are not, and a damaged
-- file is refused or answers nothing, at every length it can be cut to.
module Main (main) where

import Control.Exception (SomeException, evaluate, try)
import Control.Monad (unless)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import qualified Data.Map.Strict as Map
import Data.Word (Word32)
import Distribution.Client.IndexUtils (Cache (..), IndexCacheEntry (..))
import Distribution.Client.IndexUtils.Timestamp (Timestamp (NoTimestamp), epochTimeToTimestamp)
import Distribution.Types.Dependency (Dependency (..), mainLibSet)
import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Types.PackageName (mkPackageName)
import Distribution.Types.Version (mkVersion)
import Distribution.Types.VersionRange (anyVersion)
import Latti.IndexByVersion
import System.Exit (exitFailure)

main :: IO ()
main = do
    truncations <- mapM cut [0 .. BS.length file - 1]
    let results = map runCase cases ++ truncations
        failures = [name | Just name <- results]
    mapM_ (putStrLn . ("FAIL " ++)) failures
    unless (null failures) $ do
        putStrLn (show (length failures) ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

data Case = forall a. (Eq a, Show a) => Case String a a

runCase :: Case -> Maybe String
runCase (Case name actual expected)
    | actual == expected = Nothing
    | otherwise = Just (name ++ "\n  expected: " ++ show expected ++ "\n  actual:   " ++ show actual)

ts :: Integer -> Timestamp
ts = epochTimeToTimestamp . fromInteger

pid :: String -> [Int] -> PackageIdentifier
pid name version = PackageIdentifier (mkPackageName name) (mkVersion version)

-- | Names that share prefixes, versions whose numbers sort differently
-- from their text, a name outside ASCII, revisions of one version
-- interleaved with other entries, and preferences, which have no version.
entries :: [IndexCacheEntry]
entries =
    [ CachePackageId (pid "foo" [1, 0]) 1 (ts 10)
    , CachePackageId (pid "foo" [1, 9]) 2 (ts 11)
    , CachePreference (Dependency (mkPackageName "foo") anyVersion mainLibSet) 3 (ts 12)
    , CachePackageId (pid "foo" [1, 10]) 4 (ts 13)
    , CachePackageId (pid "foo-bar" [1, 0]) 5 (ts 14)
    , CachePackageId (pid "fo" [1, 0]) 6 (ts 15)
    , CachePackageId (pid "foo" [1, 0]) 7 (ts 16)
    , CachePackageId (pid "f\246\246" [2]) 8 (ts 17)
    , CachePackageId (pid "foo" [1, 0, 0]) 9 (ts 18)
    , CachePackageId (pid "foo" [1, 0]) 10 (ts 19)
    ]

cache :: Cache
cache = Cache{cacheHeadTs = ts 19, cacheEntries = entries}

file :: BS.ByteString
file = BL.toStrict (encodeIndexByVersion (B8.pack "stamp") cache)

decoded :: IndexByVersion
decoded = either error id (decodeIndexByVersion file)

-- | What the cache lists for each version, oldest first.
listed :: Map.Map PackageIdentifier [(Word32, Timestamp)]
listed = Map.fromListWith (flip (++)) [(p, [(b, t)]) | CachePackageId p b t <- entries]

absent :: [PackageIdentifier]
absent =
    [ pid "foo" [1]
    , pid "foo" [2]
    , pid "foo" [1, 0, 0, 0]
    , pid "f" [1, 0]
    , pid "foo-bar" [1, 1]
    , pid "foo-ba" [1, 0]
    , pid "zzz" [1]
    , pid "a" [0]
    ]

cases :: [Case]
cases =
    [Case ("found: " ++ show p) (versionEntries decoded p) es | (p, es) <- Map.toList listed]
        ++ [Case ("absent: " ++ show p) (versionEntries decoded p) [] | p <- absent]
        ++ [ Case "the newest timestamp" (indexByVersionHead decoded) (ts 19)
           , Case "an empty index has no newest timestamp" (fmap indexByVersionHead (decodeIndexByVersion empty)) (Right NoTimestamp)
           , Case "an empty index has no versions" (fmap (`versionEntries` pid "foo" [1, 0]) (decodeIndexByVersion empty)) (Right [])
           , Case "another file refused" (refused (B8.pack "latti-something-else\n" <> BS.drop 23 file)) True
           , Case "another format version refused" (refused (B8.pack "latti-index-by-version\n" <> BS.pack [0, 0, 0, 9] <> BS.drop 27 file)) True
           , Case "nothing refused" (refused BS.empty) True
           ]
  where
    empty = BL.toStrict (encodeIndexByVersion (B8.pack "stamp") (Cache NoTimestamp []))
    refused = either (const True) (const False) . decodeIndexByVersion

-- | The file cut to a length: refused, or every lookup answers what the
-- whole file does or nothing, and none throws.
cut :: Int -> IO (Maybe String)
cut n = do
    outcome <- try (evaluate (check (decodeIndexByVersion (BS.take n file))))
    pure $ case outcome of
        Left e -> Just ("cut to " ++ show n ++ " bytes: " ++ show (e :: SomeException))
        Right True -> Nothing
        Right False -> Just ("cut to " ++ show n ++ " bytes: a lookup answered something else")
  where
    check (Left _) = True
    check (Right ibv) =
        and [found `elem` [es, []] | (p, es) <- Map.toList listed, let found = versionEntries ibv p]
            && all (null . versionEntries ibv) absent
