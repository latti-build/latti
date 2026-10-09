{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}

-- | File modification times, as the file monitor records and compares them.
--
-- From Cabal 3.18.1.0, Distribution.Compat.Time.
module Distribution.Utils.ModTime
  ( ModTime
  , getModTime
  , getCurTime
  )
where

import Data.Bifunctor (first)
import Data.Binary (Binary)
import Data.Time.Clock.POSIX (POSIXTime, getPOSIXTime, utcTimeToPOSIXSeconds)
import Data.Word (Word64)
import Distribution.Utils.Structured (Structured)
import GHC.Generics (Generic)
import System.Directory (getModificationTime)

-- | File's modification time, represented
-- internally as a 64-bit unsigned integer in the Windows UTC format.
newtype ModTime = ModTime Word64
  deriving (Binary, Generic, Bounded, Eq, Ord)

instance Structured ModTime

instance Show ModTime where
  show (ModTime x) = show x

instance Read ModTime where
  readsPrec p str = map (first ModTime) (readsPrec p str)

-- | Return modification time of the given file.
getModTime :: FilePath -> IO ModTime
getModTime = fmap (posixTimeToModTime . utcTimeToPOSIXSeconds) . getModificationTime

windowsTick, secToUnixEpoch :: Word64
windowsTick = 10000000
secToUnixEpoch = 11644473600

-- | Convert 'POSIXTime' to 'ModTime'.
posixTimeToModTime :: POSIXTime -> ModTime
posixTimeToModTime p =
  ModTime $
    ceiling (p * 1e7) -- 100 ns precision
      + (secToUnixEpoch * windowsTick)

-- | Return the current time as 'ModTime'.
getCurTime :: IO ModTime
getCurTime = posixTimeToModTime `fmap` getPOSIXTime
