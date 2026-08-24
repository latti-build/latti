{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE LambdaCase #-}

-- | Compare this package's 'GenericPackageDescription' parser against the one
-- in @Cabal-syntax@, over whatever cabal files you point it at.
--
-- Both sides produce the same types, so the comparison is exact: the
-- 'GenericPackageDescription' has an 'Eq' instance, and warnings and errors are
-- compared as rendered by 'show'.
module Main (main) where

import Control.Exception (SomeException, evaluate, try)
import Control.DeepSeq (rnf)
import Control.Monad (unless, when)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import Data.List (isSuffixOf, sort)
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.FilePath ((</>))

import Distribution.Fields (PWarningWithSource, ParseResult, runParseResult)
import Distribution.PackageDescription (GenericPackageDescription)
import qualified Distribution.PackageDescription.Flat as Flat
import qualified Distribution.PackageDescription.Parsec as Ref

-- | What one parser made of one file: the warnings it emitted, and either the
-- rendered errors or the package description.
data Outcome = Outcome
  { outWarnings :: [String]
  , outResult :: Either String GenericPackageDescription
  }
  deriving (Eq)

runRef :: B.ByteString -> Outcome
runRef bs =
  toOutcome (runParseResult (Ref.parseGenericPackageDescription bs :: ParseResult () GenericPackageDescription))

runNew :: B.ByteString -> Outcome
runNew bs =
  toOutcome (runParseResult (Flat.parseGenericPackageDescription bs :: ParseResult () GenericPackageDescription))

toOutcome
  :: Show e
  => ([PWarningWithSource ()], Either e GenericPackageDescription)
  -> Outcome
toOutcome (ws, r) = Outcome (map show ws) (either (Left . show) Right r)

data Verdict
  = Same
  | -- | both rejected the file, but worded it differently
    DiffMessage
  | DiffResult
  | DiffWarnings
  | Crash String

check :: B.ByteString -> IO Verdict
check bs = do
  r <- guarded (runRef bs)
  n <- guarded (runNew bs)
  pure $ case (r, n) of
    (Left e, _) -> Crash ("reference: " ++ e)
    (_, Left e) -> Crash ("flat: " ++ e)
    (Right ro, Right no)
      | outWarnings ro /= outWarnings no -> DiffWarnings
      | outResult ro == outResult no -> Same
      | Left _ <- outResult ro
      , Left _ <- outResult no ->
          -- Both rejected it. The condition parser is a reimplementation, not a
          -- transcription of Parsec's error machinery, so it words and places
          -- its complaints differently; that is a difference worth counting but
          -- not one worth failing over.
          DiffMessage
      | otherwise -> DiffResult

-- | Force everything, so that a bottom inside either result is reported as a
-- crash on that side rather than escaping the comparison.
guarded :: Outcome -> IO (Either String Outcome)
guarded o =
  try (evaluate (rnf (outWarnings o) `seq` rnf (outResult o))) >>= \case
    Left e -> pure (Left (show (e :: SomeException)))
    Right _ -> pure (Right o)

tag :: Verdict -> String
tag = \case
  Same -> "same"
  DiffMessage -> "same verdict, different error message"
  DiffResult -> "results differ"
  DiffWarnings -> "warnings differ"
  Crash _ -> "crash"

report :: String -> FilePath -> B.ByteString -> IO ()
report what name bs = do
  putStrLn (what ++ ": " ++ name)
  putStrLn ("  ref warns: " ++ trunc (show (outWarnings (runRef bs))))
  putStrLn ("  new warns: " ++ trunc (show (outWarnings (runNew bs))))
  putStrLn ("  ref value: " ++ trunc (show (outResult (runRef bs))))
  putStrLn ("  new value: " ++ trunc (show (outResult (runNew bs))))
  where
    trunc s = if length s > 600 then take 600 s ++ "..." else s

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--tar", f] -> tarball f
    [] -> putStrLn "usage: gpd-differential (--tar FILE | DIR-OR-FILE...)" >> exitFailure
    roots -> do
      files <- concat <$> mapM collect roots
      putStrLn ("checking " ++ show (length files) ++ " files")
      shown <- newIORef 0
      verdicts <- mapM (\f -> B.readFile f >>= one shown f) files
      summarise verdicts

-- | How many message-only differences to print before going quiet about them.
messageExamples :: Int
messageExamples = 3

one :: IORef Int -> FilePath -> B.ByteString -> IO String
one shown name bs = do
  v <- check bs
  case v of
    Same -> pure ()
    Crash e -> putStrLn ("crash " ++ name ++ ": " ++ e)
    DiffMessage -> do
      n <- readIORef shown
      when (n < messageExamples) $ do
        writeIORef shown (n + 1)
        report (tag v) name bs
    _ -> report (tag v) name bs
  pure (tag v)

summarise :: [String] -> IO ()
summarise verdicts = do
  putStrLn ""
  mapM_ (\k -> putStrLn ("  " ++ k ++ ": " ++ show (length (filter (== k) verdicts)))) (uniq (sort verdicts))
  unless (all (`elem` ["same", tag DiffMessage]) verdicts) exitFailure
  where
    uniq = foldr (\x a -> if take 1 a == [x] then a else x : a) []

tarball :: FilePath -> IO ()
tarball path = do
  entries <- tarEntries <$> BL.readFile path
  shown <- newIORef 0
  verdicts <- go shown 0 [] [e | e <- entries, ".cabal" `isSuffixOf` fst e]
  summarise verdicts
  where
    go _ !n acc [] = putStrLn ("checked " ++ show (n :: Int) ++ " entries") >> pure acc
    go shown !n acc ((name, bs) : rest) = do
      v <- one shown name bs
      when (n `mod` 20000 == 0 && n > 0) $
        putStrLn ("  ... " ++ show n ++ " entries, " ++ show (length (filter (/= "same") acc)) ++ " disagreements")
      go shown (n + 1) (v : acc) rest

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
