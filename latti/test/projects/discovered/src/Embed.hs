{-# LANGUAGE TemplateHaskell #-}

-- | A file's contents as a string literal, declared with
-- addDependentFile, as file-embed declares them.
module Embed (embedFile) where

import Language.Haskell.TH (Exp, Q, runIO)
import Language.Haskell.TH.Syntax (addDependentFile, lift)

embedFile :: FilePath -> Q Exp
embedFile path = do
    addDependentFile path
    contents <- runIO (readFile path)
    length contents `seq` lift contents
