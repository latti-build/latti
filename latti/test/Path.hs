-- | Tests for "Latti.Path": what a relative path accepts and refuses, on
-- each platform, and where a rooted path resolves.
module Main (main) where

import Control.Monad (unless)
import Latti.Path
import System.Exit (exitFailure)
import System.FilePath ((</>))
import System.Info (os)

main :: IO ()
main = do
    results <- mapM runCase cases
    let failures = length (filter not results)
    unless (failures == 0) $ do
        putStrLn (show failures ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

data Case = forall a. (Eq a, Show a) => Case String a a

runCase :: Case -> IO Bool
runCase (Case name actual expected)
    | actual == expected = return True
    | otherwise = do
        putStrLn ("FAIL " ++ name)
        putStrLn ("  expected: " ++ show expected)
        putStrLn ("  actual:   " ++ show actual)
        return False

windows :: Bool
windows = os == "mingw32"

-- | An absolute directory on this platform.
top :: FilePath
top = if windows then "C:\\p" else "/p"

-- | Roots with and without a trailing separator, the file system's root
-- and the empty directory, under which a path resolves.
bases :: [FilePath]
bases = [top, top </> "src", top ++ "/", "/", "", "a"] ++ if windows then ["C:\\", "C:\\a\\"] else []

-- | Relative paths of no, one and several segments.
rels :: [FilePath]
rels = [".", "a", "a/b", "a/b/c.hs", "a/./b/"]

segmentsOf :: FilePath -> Either PathError [String]
segmentsOf = fmap segments . relPath

cases :: [Case]
cases =
    [ Case "segments" (segmentsOf "src/Data/Map.hs") (Right ["src", "Data", "Map.hs"])
    , Case "dots and trailing separators dropped" (segmentsOf "./src/./Data/") (Right ["src", "Data"])
    , Case "the directory itself" (segmentsOf ".") (Right [])
    , Case "empty, the directory itself" (segmentsOf "") (Right [])
    , Case "climbing" (segmentsOf "../src") (Left (Climbs "../src"))
    , Case "climbing in the middle" (segmentsOf "src/../../x") (Left (Climbs "src/../../x"))
    , Case "absolute" (segmentsOf top) (Left (Absolute top))
    , Case "a leading separator" (segmentsOf "/src") (Left (Absolute "/src"))
    , Case "joined" (fmap segments ((<>) <$> relPath "a/b" <*> relPath "c")) (Right ["a", "b", "c"])
    , Case "resolved" (resolve (const top) (Rooted () (either (error . show) id (relPath "src/A.hs")))) (top </> "src" </> "A.hs")
    , Case "the root resolved" (resolve (const top) (Rooted () mempty)) top
    , Case
        "resolved as folding </>, below every kind of root"
        [resolve (const base) (Rooted () (either (error . show) id (relPath rel))) | base <- bases, rel <- rels]
        [foldl (</>) base (either (error . show) segments (relPath rel)) | base <- bases, rel <- rels]
    , Case "below a directory" (segments <$> relPathUnder top (top </> "src" </> "A.hs")) (Just ["src", "A.hs"])
    , Case "the directory itself, below it" (segments <$> relPathUnder top top) (Just [])
    , Case "not below a directory" (segments <$> relPathUnder (top </> "src") (top </> "test" </> "A.hs")) Nothing
    , Case "a sibling with the directory's name as a prefix" (segments <$> relPathUnder (top </> "src") (top </> "src2" </> "A.hs")) Nothing
    , Case "rendered" (renderRelPath (either (error . show) id (relPath "src/A.hs"))) ("src" </> "A.hs")
    ]
        ++ if windows
            then
                [ Case "either separator" (segmentsOf "src\\Data/Map.hs") (Right ["src", "Data", "Map.hs"])
                , Case "a drive without a separator" (segmentsOf "C:src") (Left (Absolute "C:src"))
                , Case "a leading backslash" (segmentsOf "\\src") (Left (Absolute "\\src"))
                ]
            else
                [Case "a backslash is a character" (segmentsOf "src\\x") (Right ["src\\x"])]
