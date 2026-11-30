-- | Imports a module of the dependency, and a module of its own unit.
module Uses (shout) where

import Dep.Greeting (greeting)
import Plain (twice)

shout :: String
shout = twice greeting
