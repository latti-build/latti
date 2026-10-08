module Str (S, render, mk) where

newtype S = S String

render :: S -> String
render (S s) = s

mk :: String -> S
mk = S
