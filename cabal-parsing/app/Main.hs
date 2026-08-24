-- | A tiny driver: read cabal files named on the command line and print the
-- fields (or the parse error) for each.
module Main (main) where

import qualified Data.ByteString as B
import Distribution.Fields.Parser (readFields')
import System.Environment (getArgs)
import System.Exit (exitFailure)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [] -> putStrLn "usage: cabal-parsing FILE..." >> exitFailure
    files -> mapM_ report files

report :: FilePath -> IO ()
report file = do
  contents <- B.readFile file
  putStrLn ("== " ++ file)
  case readFields' contents of
    Left err -> putStrLn ("  parse error: " ++ show err)
    Right (fields, warnings) -> do
      mapM_ (\w -> putStrLn ("  warning: " ++ show w)) warnings
      mapM_ (\f -> putStrLn ("  " ++ show f)) fields
