{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
-- | The one solver setting the plan carries. cabal-install's modular
-- solver has others; latti resolves with PubGrub ("Latti.Solve").
module Distribution.Solver.Types.Settings
    ( IndependentGoals(..)
    ) where

import Control.DeepSeq (NFData)
import Data.Binary (Binary)
import Distribution.Utils.Structured (Structured)
import GHC.Generics (Generic)

import Distribution.Simple.Setup ( BooleanFlag(..) )

newtype IndependentGoals = IndependentGoals Bool
  deriving (BooleanFlag, Eq, Generic, Show)

instance Binary IndependentGoals
instance Structured IndependentGoals
instance NFData IndependentGoals
