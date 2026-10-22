module Main (main) where

import Discovered (answer, greeting, message)

main :: IO ()
main = do
    putStrLn greeting
    putStrLn message
    print answer
