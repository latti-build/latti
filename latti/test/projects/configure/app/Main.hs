{-# LANGUAGE CPP #-}
module Main (main) where

import Configured (library)

main :: IO ()
main = do
    putStrLn library
#ifdef CONFIGURED_EXE
    putStrLn "executable configured"
#else
    putStrLn "executable not configured"
#endif
