-- | Imports no module but the Prelude, and has no extension on.
module Plain (twice) where

twice :: String -> String
twice s = s ++ " " ++ s
