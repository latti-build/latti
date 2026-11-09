{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}

-- | File modification times, at 100 ns resolution.
--
-- From Cabal 3.18.1.0, Distribution.Compat.Time.
module Distribution.Utils.ModTime
  ( ModTime
  , getModTime
  )
where

import Data.Time.Clock.POSIX (POSIXTime, utcTimeToPOSIXSeconds)
import Data.Word (Word64)
import GHC.Generics (Generic)
import System.Directory (getModificationTime)

-- | File's modification time, represented
-- internally as a 64-bit unsigned integer in the Windows UTC format.
newtype ModTime = ModTime Word64
  deriving (Generic, Bounded, Eq, Ord)


instance Show ModTime where
  show (ModTime x) = show x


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

