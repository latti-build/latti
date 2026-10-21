{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
-- | The one solver setting the plan still carries. The modular solver's
-- other settings went with it (2026-10-21).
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
