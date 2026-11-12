-- | Internal helpers copied from Distribution.Pretty and Distribution.Utils.Generic,
-- so that this package does not depend on Cabal-syntax.
module Latti.Fields.Internal
  ( showToken
  , showTokenStr
  ) where

import Data.Char (isSpace)
import Data.List (isPrefixOf, isSuffixOf)
import qualified Text.PrettyPrint as PP

-- | Pretty-print a token, quoting it if it looks dodgy.
showToken :: String -> PP.Doc
showToken = PP.text . showTokenStr

-- | Quote a token if printing it unquoted would be ambiguous — i.e. if it looks
-- like a comment (@--@ prefix), ends with @:@, is empty, or contains a space or
-- comma. Otherwise it is returned unchanged.
showTokenStr :: String -> String
showTokenStr str
  -- if token looks like a comment (starts with --), print it in quotes
  | "--" `isPrefixOf` str = show str
  -- also if token ends with a colon (e.g. executable name), print it in quotes
  | ":" `isSuffixOf` str = show str
  | not (any dodgy str) && not (null str) = str
  | otherwise = show str
  where
    dodgy c = isSpace c || c == ','
