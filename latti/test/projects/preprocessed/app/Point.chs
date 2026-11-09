-- | A c2hs module that needs a C wrapper, since point_sum takes a
-- struct by value: c2hs writes Point.chs.c, which the link needs.
module Point (pointSum) where

import Foreign

#include "point.h"

{#pointer *point as PointPtr#}

{#fun point_sum as c_pointSum {%`PointPtr'} -> `Int'#}

pointSum :: Int -> Int -> IO Int
pointSum x y = allocaBytes {#sizeof point#} $ \p -> do
    {#set point.x#} p (fromIntegral x)
    {#set point.y#} p (fromIntegral y)
    c_pointSum p
