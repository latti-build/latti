-- | End-to-end throughput: bytes to 'GenericPackageDescription', this parser
-- against the one in @Cabal-syntax@.
module Main (main) where

import Control.DeepSeq (force)
import Control.Exception (evaluate)
import Criterion.Main
import qualified Data.ByteString as B
import Data.List (isSuffixOf, sortOn)
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs, withArgs)
import System.FilePath ((</>))

import Distribution.Fields (ParseResult, runParseResult)
import Distribution.PackageDescription
import qualified Distribution.PackageDescription.Flat as Flat
import qualified Distribution.PackageDescription.Parsec as Ref

-- | Parse and reduce to something small, so the benchmark measures parsing
-- rather than the cost of forcing a big value twice.
countRef :: B.ByteString -> Int
countRef = summarise . runParseResult . typed . Ref.parseGenericPackageDescription
  where
    typed = id :: ParseResult () GenericPackageDescription -> ParseResult () GenericPackageDescription

countNew :: B.ByteString -> Int
countNew = summarise . runParseResult . typed . Flat.parseGenericPackageDescription
  where
    typed = id :: ParseResult () GenericPackageDescription -> ParseResult () GenericPackageDescription

-- Both parsers deepseq the description before returning it, so a cheap summary
-- is enough: the value is already fully forced by the time we see it.
summarise :: ([w], Either e GenericPackageDescription) -> Int
summarise (ws, Left _) = length ws
summarise (ws, Right gpd) =
  length ws
    + length (genPackageFlags gpd)
    + maybe 0 (const 1) (condLibrary gpd)
    + length (condSubLibraries gpd)
    + length (condForeignLibs gpd)
    + length (condExecutables gpd)
    + length (condTestSuites gpd)
    + length (condBenchmarks gpd)

main :: IO ()
main = do
  args <- getArgs
  let (roots, rest) = span (\a -> take 1 a /= "-") args
      dirs = if null roots then [".."] else roots
  files <- concat <$> mapM collect dirs
  sized <- mapM (\f -> (,) f . B.length <$> B.readFile f) files
  contents <- mapM B.readFile (take 200 (reverse (map fst (sortOn snd sized))))
  corpus <- evaluate (force contents)
  putStrLn ("corpus: " ++ show (length corpus) ++ " files, " ++ show (sum (map B.length corpus)) ++ " bytes")
  withArgs rest $
    defaultMain
      [ bench "Cabal-syntax" $ nf (map countRef) corpus
      , bench "cabal-parsing-description" $ nf (map countNew) corpus
      ]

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
