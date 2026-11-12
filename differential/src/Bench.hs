{-# LANGUAGE PackageImports #-}

-- | Throughput of the two implementations on real cabal files.
module Main (main) where

import Control.DeepSeq (force)
import Control.Exception (evaluate)
import Criterion.Main
import qualified Data.ByteString as B
import Data.Either (rights)
import qualified Data.Text.Encoding as T
import Data.Text.Unsafe (lengthWord8)
import Data.List (isSuffixOf, sortOn)
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs, withArgs)
import System.FilePath ((</>))

import qualified "Cabal-syntax" Distribution.Fields.Field as RefF
import qualified "Cabal-syntax" Distribution.Fields.Parser as Ref
import qualified "Cabal-syntax" Distribution.Parsec.Position as RefP
import Data.Foldable (toList)
import qualified "latti-parsing" Latti.Fields.Syntax as Exact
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
    go (NewF.Field n ls) = nameLen n + sum [lengthWord8 b + pos p | NewF.FieldLine p b <- ls]
    go (NewF.Section n as fs) = nameLen n + length as + sum (map go fs)
    nameLen (NewF.Name p b) = pos p + lengthWord8 b
    pos (NewP.Position a b) = a + b

-- What a consumer that hands the fields to @Cabal-syntax@ pays: every text
-- as its UTF-8 bytes, in the reference's types.
toRef :: NewF.Field NewP.Position -> RefF.Field RefP.Position
toRef f = case f of
  NewF.Field n ls -> RefF.Field (name n) [RefF.FieldLine (pos p) (T.encodeUtf8 l) | NewF.FieldLine p l <- ls]
  NewF.Section n as fs -> RefF.Section (name n) (map arg as) (map toRef fs)
  where
    name (NewF.Name p t) = RefF.Name (pos p) (T.encodeUtf8 t)
    arg a = case a of
      NewF.SecArgName p t -> RefF.SecArgName (pos p) (T.encodeUtf8 t)
      NewF.SecArgStr p t -> RefF.SecArgStr (pos p) (T.encodeUtf8 t)
      NewF.SecArgOther p t -> RefF.SecArgOther (pos p) (T.encodeUtf8 t)
    pos (NewP.Position r c) = RefP.Position r c

-- Every token, every byte of trivia.
docSize :: Exact.Document Exact.Token -> Int
docSize = sum . map (lengthWord8 . Exact.tokenText) . toList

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
  -- The same files as text, decoded once, outside what is measured.
  texts <- evaluate (force (rights (map T.decodeUtf8' corpus)))
  putStrLn ("of which UTF-8: " ++ show (length texts) ++ " files")
  withArgs rest $
    defaultMain
      [ bench "Cabal-syntax (alex + parsec)" $
          nf (map (either (const 0) refSize . Ref.readFields)) corpus
      , bench "latti-parsing (flatparse)" $
          nf (map (either (const 0) newSize . New.readFields)) texts
      , bench "latti-parsing parseDocument" $
          nf (map (either (const 0) docSize . New.parseDocument)) texts
      , bench "latti-parsing parseDocument + render" $
          nf (map (either (const 0) (lengthWord8 . Exact.render) . New.parseDocument)) texts
      , bench "decodeUtf8'" $
          nf (map (either (const 0) lengthWord8 . T.decodeUtf8')) corpus
      , bench "decodeUtf8' + latti-parsing (flatparse)" $
          nf (map (either (const 0) (either (const 0) newSize . New.readFields) . T.decodeUtf8')) corpus
      , bench "decodeUtf8' + latti-parsing (flatparse) + fields as bytes" $
          nf (map (either (const 0) (either (const 0) (refSize . map toRef) . New.readFields) . T.decodeUtf8')) corpus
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
