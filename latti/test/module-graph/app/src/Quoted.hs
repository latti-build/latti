{-# LANGUAGE QuasiQuotes #-}

-- | Uses a quasi-quote, with TemplateHaskell off.
module Quoted (motto) where

import Quoter (text)

motto :: String
motto = [text|per module|]
