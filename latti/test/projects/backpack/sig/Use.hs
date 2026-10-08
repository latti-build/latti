module Use (use) where

import Str

use :: String -> String
use = render . mk
