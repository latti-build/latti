-- | Tests for "Latti.Cmd": an argument's pieces as they render, and the
-- inputs and outputs a command names.
module Main (main) where

import Control.Monad (unless)
import Latti.Cmd
import System.Exit (exitFailure)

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

-- | A GHC command line, its paths spelled by a function of the test's.
command :: [Arg String]
command = [textArg "-i" <> pathArg "src", textArg "-o", outputArg "bin/u", inputArg "app/Main.hs", textArg "-optP" <> inputArg "cabal_macros.h"]

cases :: [Case]
cases =
    [ Case "text alone" (renderArg id (textArg "-Wall" :: Arg String)) "-Wall"
    , Case "pieces join with nothing between" (map (renderArg id) command) ["-isrc", "-o", "bin/u", "app/Main.hs", "-optPcabal_macros.h"]
    , Case "each path spelled by the renderer" (map (renderArg ("../" ++)) command) ["-i../src", "-o", "../bin/u", "../app/Main.hs", "-optP../cabal_macros.h"]
    , Case "the inputs, in order" (argInputs command) ["app/Main.hs", "cabal_macros.h"]
    , Case "the outputs" (argOutputs command) ["bin/u"]
    , Case "a path told is neither" (argInputs [pathArg "src" :: Arg String] ++ argOutputs [pathArg "src"]) []
    , Case "the text of an argument with no path" (map argText [textArg "+RTS", textArg "-i" <> pathArg "src"]) [Just "+RTS", Nothing]
    , Case "the empty argument" (renderArg id (mempty :: Arg String)) ""
    ]
