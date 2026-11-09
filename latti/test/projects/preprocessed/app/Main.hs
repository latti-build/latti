module Main (main) where

import Point (pointSum)
import Size (sizeOfSize)
import Twice (twice)

main :: IO ()
main = do
    print (twice 21)
    print (sizeOfSize > 0)
    print =<< pointSum 2 3
