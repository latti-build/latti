module WithSplit (parts) where

import Data.List.Split (splitOn)

parts :: String -> [String]
parts = splitOn ","
