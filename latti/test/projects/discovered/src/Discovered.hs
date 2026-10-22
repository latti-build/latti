{-# LANGUAGE CPP #-}
{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE TemplateHaskell #-}

-- | Three things the build learns only by running: a header CPP
-- includes, a file a splice declares, a header a C source includes.
module Discovered (greeting, message, answer) where

#include "greeting.h"

import Embed (embedFile)
import Foreign.C.Types (CInt (..))

greeting :: String
greeting = GREETING

message :: String
message = $(embedFile "data/message.txt")

foreign import ccall unsafe "answer" c_answer :: CInt

answer :: Int
answer = fromIntegral c_answer
