-- | A c2hs module that needs no C wrapper: c2hs writes no C file for it.
module Size (sizeOfSize) where

#include <stddef.h>

sizeOfSize :: Int
sizeOfSize = {#sizeof size_t#}
