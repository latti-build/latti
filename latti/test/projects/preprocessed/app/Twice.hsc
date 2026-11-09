-- | A C function hsc2hs writes into Twice_hsc.c, through @#def@: the
-- link needs that file's object.
module Twice (twice) where

import Foreign.C.Types (CInt (..))

#def int twice(int x) { return 2 * x; }

foreign import ccall unsafe "twice" c_twice :: CInt -> CInt

twice :: Int -> Int
twice = fromIntegral . c_twice . fromIntegral
