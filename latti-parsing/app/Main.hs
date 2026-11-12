-- | A tiny driver: read cabal files named on the command line and print the
-- fields (or the parse error) for each.
module Main (main) where

import qualified Data.ByteString as B
import qualified Data.Text.Encoding as T
import Latti.Fields.Parser (readFields')
import System.Environment (getArgs)
import System.Exit (exitFailure)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [] -> putStrLn "usage: latti-parsing FILE..." >> exitFailure
    files -> mapM_ report files

report :: FilePath -> IO ()
report file = do
  -- The bytes, decoded here: reading the file as text would decode it in
  -- the locale's encoding and translate its line endings.
  contents <- B.readFile file
  putStrLn ("== " ++ file)
  case T.decodeUtf8' contents of
    Left err -> putStrLn ("  not UTF-8: " ++ show err)
    Right text -> case readFields' text of
      Left err -> putStrLn ("  parse error: " ++ show err)
      Right (fields, warnings) -> do
        mapM_ (\w -> putStrLn ("  warning: " ++ show w)) warnings
        mapM_ (\f -> putStrLn ("  " ++ show f)) fields
