{-# LANGUAGE PackageImports #-}

-- | Throughput of the two implementations on real cabal files.
module Main (main) where

import Control.DeepSeq (force)
import Control.Exception (evaluate)
import Criterion.Main
import qualified Data.ByteString as B
import Data.List (isSuffixOf, sortOn)
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs, withArgs)
import System.FilePath ((</>))

import qualified "Cabal-fields" Distribution.Fields.Field as RefF
import qualified "Cabal-fields" Distribution.Fields.Parser as Ref
import qualified "Cabal-fields" Distribution.Fields.Position as RefP
import Data.Foldable (toList)
import qualified "latti-parsing" Latti.Fields.Exact.Parse as Exact
import qualified "latti-parsing" Latti.Fields.Exact.Syntax as Exact
import qualified "latti-parsing" Latti.Fields.Field as NewF
import qualified "latti-parsing" Latti.Fields.Parser as New
import qualified "latti-parsing" Latti.Fields.Position as NewP

-- Enough forcing that neither side can leave work undone.
refSize :: [RefF.Field RefP.Position] -> Int
refSize = sum . map go
  where
    go (RefF.Field n ls) = nameLen n + sum [B.length b + pos p | RefF.FieldLine p b <- ls]
    go (RefF.Section n as fs) = nameLen n + length as + sum (map go fs)
    nameLen (RefF.Name p b) = pos p + B.length b
    pos (RefP.Position a b) = a + b

newSize :: [NewF.Field NewP.Position] -> Int
newSize = sum . map go
  where
    go (NewF.Field n ls) = nameLen n + sum [B.length b + pos p | NewF.FieldLine p b <- ls]
    go (NewF.Section n as fs) = nameLen n + length as + sum (map go fs)
    nameLen (NewF.Name p b) = pos p + B.length b
    pos (NewP.Position a b) = a + b

-- Every token, every byte of trivia.
docSize :: Exact.Document Exact.Token -> Int
docSize = sum . map (\(Exact.Token l t r) -> B.length l + B.length t + B.length r) . toList

main :: IO ()
main = do
  args <- getArgs
  let (roots, rest) = span (\a -> take 1 a /= "-") args
      dirs = if null roots then [".."] else roots
  files <- concat <$> mapM collect dirs
  sized <- mapM (\f -> (,) f . B.length <$> B.readFile f) files
  -- The 200 largest files, so the measurement is dominated by parsing rather
  -- than by per-call overhead.
  let biggest = take 200 (reverse (map fst (sortOn snd sized)))
  contents <- mapM B.readFile biggest
  corpus <- evaluate (force (contents :: [B.ByteString]))
  putStrLn ("corpus: " ++ show (length corpus) ++ " files, " ++ show (sum (map B.length corpus)) ++ " bytes")
  withArgs rest $
    defaultMain
      [ bench "Cabal-fields (alex + parsec)" $
          nf (map (either (const 0) refSize . Ref.readFields)) corpus
      , bench "latti-parsing (flatparse)" $
          nf (map (either (const 0) newSize . New.readFields)) corpus
      , bench "latti-parsing parseDocument" $
          nf (map (either (const 0) docSize . Exact.parseDocument)) corpus
      , bench "latti-parsing parseDocument + render" $
          nf (map (either (const 0) (B.length . Exact.render) . Exact.parseDocument)) corpus
      ]

collect :: FilePath -> IO [FilePath]
collect p = do
  isDir <- doesDirectoryExist p
  if not isDir
    then pure [p | ".cabal" `isSuffixOf` p]
    else do
      entries <- listDirectory p
      concat <$> mapM (collect . (p </>)) (filter (not . skip) entries)
  where
    skip e = e `elem` ["dist-newstyle", ".git", ".jj", "dist"]
