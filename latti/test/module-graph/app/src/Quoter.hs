-- | A quasi-quoter. Defining one runs no splice, so no extension is on.
module Quoter (text) where

import Language.Haskell.TH (litE, stringL)
import Language.Haskell.TH.Quote (QuasiQuoter (..))

text :: QuasiQuoter
text =
    QuasiQuoter
        { quoteExp = litE . stringL
        , quotePat = const (fail "text: not a pattern")
        , quoteType = const (fail "text: not a type")
        , quoteDec = const (fail "text: not a declaration")
        }
