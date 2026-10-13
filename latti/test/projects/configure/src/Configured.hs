{-# LANGUAGE CPP #-}
module Configured (library) where

library :: String
#ifdef CONFIGURED_LIB
library = "library configured"
#else
library = "library not configured"
#endif
