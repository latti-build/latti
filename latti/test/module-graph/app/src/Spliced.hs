{-# LANGUAGE TemplateHaskell #-}

-- | Runs a splice.
module Spliced (answer) where

import Language.Haskell.TH (integerL, litE)

answer :: Integer
answer = $(litE (integerL 42))
