-- | Tests for "Latti.Analysis.Listing", the listings an inventory looks
-- its sources up in, over a tree written to a temporary directory.
--
-- The properties: a file is found by its segments below the directory a
-- search starts from; a name that differs in case is another name, and is
-- offered as a variant; a directory that is not there, at the start or on
-- the way, has nothing in it and is no error; a file named like a
-- directory on the way has nothing below it; and a listing is read once,
-- so a file added afterwards is seen by the next set of listings and not
-- by this one.
module Main (main) where

import Control.Exception (try)
import Control.Monad (unless)
import Latti.Analysis.Listing
import System.Directory.OsPath (createDirectoryIfMissing, getTemporaryDirectory, removeDirectoryRecursive)
import System.Exit (exitFailure)
import System.File.OsPath qualified as File
import System.OsPath (OsPath, unsafeEncodeUtf, (</>))

main :: IO ()
main = do
    tmp <- getTemporaryDirectory
    let top = tmp </> path "latti-listing-test"
    _ <- try (removeDirectoryRecursive top) :: IO (Either IOError ())
    let src = top </> path "src"
    createDirectoryIfMissing True (src </> path "Data" </> path "Map")
    mapM_
        (\segments -> File.writeFile' (foldl (</>) src (map path segments)) mempty)
        [ ["Main.hs"]
        , ["Data", "Map.hs"]
        , ["Data", "Map", "Strict.hsc"]
        , ["Data", "lower.hs"]
        , ["README"]
        ]
    listings <- newListings
    let has = listed listings src . map path
    results <-
        sequence
            [ check "a file of the directory" True =<< has ["Main.hs"]
            , check "a file two directories down" True =<< has ["Data", "Map", "Strict.hsc"]
            , check "another suffix of a file that is there" False =<< has ["Data", "Map", "Strict.hs"]
            , check "a name that differs in case" False =<< has ["Data", "Lower.hs"]
            , check "its variants in case" [path "lower.hs"] =<< caseVariants listings src (map path ["Data", "Lower.hs"])
            , check "no variants of a name that is there" [] =<< caseVariants listings src (map path ["Data", "Map.hs"])
            , check "a directory on the way that is not there" False =<< has ["Control", "Monad.hs"]
            , check "a file on the way, named like a directory" False =<< has ["README", "Extra.hs"]
            , check "no segments" False =<< has []
            , check "a directory to start from that is not there" False
                =<< listed listings (top </> path "nowhere") [path "Main.hs"]
            , check "its variants, which are none" []
                =<< caseVariants listings (top </> path "nowhere") [path "Main.hs"]
            , -- A listing is read once: a file added afterwards is seen by
              -- the next set of listings, the next plan's, and not by
              -- this one.
              do
                missing <- has ["Data", "Set.hs"]
                File.writeFile' (src </> path "Data" </> path "Set.hs") mempty
                stale <- has ["Data", "Set.hs"]
                next <- newListings
                seen <- listed next src (map path ["Data", "Set.hs"])
                check "a file added after its directory was listed" (False, False, True) (missing, stale, seen)
            ]
    removeDirectoryRecursive top
    let failed = length (filter not results)
    unless (failed == 0) $ do
        putStrLn (show failed ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

path :: String -> OsPath
path = unsafeEncodeUtf

check :: (Eq a, Show a) => String -> a -> a -> IO Bool
check label expected actual
    | expected == actual = pure True
    | otherwise = do
        putStrLn ("FAIL " ++ label)
        putStrLn ("  expected: " ++ show expected)
        putStrLn ("  actual:   " ++ show actual)
        pure False
