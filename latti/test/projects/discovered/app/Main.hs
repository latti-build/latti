{-# LANGUAGE CPP #-}

module Main (main) where

-- A header the library installs, which the module graph reads before
-- the library is compiled.
#include "installed.h"

#ifndef DISCOVERED_INSTALLED
#error "installed.h is not the library's"
#endif

import Discovered (answer, greeting, message)

main :: IO ()
main = do
    putStrLn greeting
    putStrLn message
    print answer
