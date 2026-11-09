{-# LANGUAGE CPP #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE ScopedTypeVariables #-}

module Distribution.Client.Utils (
    MergeResult (..),
    mergeBy,
    duplicatesBy,
    readMaybe,
    determineNumJobs,
    numberOfProcessors,
    withTempFileName,
    ProgressPhase (..),
    progressMessage,
    concatMapM,
) where

import Latti.Logger (Logger, logInfo)

import qualified Control.Exception.Safe as Safe (
    bracket,
 )
import Data.List (groupBy, sortBy)
import Distribution.Simple.Setup (Flag, pattern Flag, pattern NoFlag)
import Distribution.Simple.Utils (removeFileForcibly)

import System.IO (hClose, openTempFile)
import System.IO.Unsafe (unsafePerformIO)

import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (mapMaybe)
import Distribution.Simple.PackageDescription ()
import GHC.Conc.Sync (getNumProcessors)
import Text.Read (readMaybe)

-- | Generic merging utility. For sorted input lists this is a full outer join.
mergeBy :: forall a b. (a -> b -> Ordering) -> [a] -> [b] -> [MergeResult a b]
mergeBy cmp = merge
  where
    merge :: [a] -> [b] -> [MergeResult a b]
    merge [] ys = [OnlyInRight y | y <- ys]
    merge xs [] = [OnlyInLeft x | x <- xs]
    merge (x : xs) (y : ys) =
        case x `cmp` y of
            GT -> OnlyInRight y : merge (x : xs) ys
            EQ -> InBoth x y : merge xs ys
            LT -> OnlyInLeft x : merge xs (y : ys)

data MergeResult a b = OnlyInLeft a | InBoth a b | OnlyInRight b


duplicatesBy :: forall a. (a -> a -> Ordering) -> [a] -> [NonEmpty a]
duplicatesBy cmp = mapMaybe moreThanOne . groupBy eq . sortBy cmp
  where
    eq :: a -> a -> Bool
    eq a b = case cmp a b of
        EQ -> True
        _ -> False
    moreThanOne (x : xs@(_ : _)) = Just (x :| xs)
    moreThanOne _ = Nothing

-- | A variant of 'withTempFile' that only gives us the file name, and while
-- it will clean up the file afterwards, it's lenient if the file is
-- moved\/deleted.
withTempFileName ::
    FilePath ->
    String ->
    (FilePath -> IO a) ->
    IO a
withTempFileName tmpDir template action =
    Safe.bracket
        (openTempFile tmpDir template)
        (\(name, _) -> removeFileForcibly name)
        (\(name, h) -> hClose h >> action name)


-- The number of processors is not going to change during the duration of the
-- program, so unsafePerformIO is safe here.
numberOfProcessors :: Int
numberOfProcessors = unsafePerformIO getNumProcessors
{-# NOINLINE numberOfProcessors #-}

-- | Determine the number of jobs to use given the value of the '-j' flag.
determineNumJobs :: Flag (Maybe Int) -> Int
determineNumJobs numJobsFlag =
    case numJobsFlag of
        NoFlag -> 1
        Flag Nothing -> numberOfProcessors
        Flag (Just n) -> n


--------------------
-- Modification time


-- | Phase of building a dependency. Represents current status of package
-- dependency processing. See #4040 for details.
data ProgressPhase
    = ProgressDownloading
    | ProgressDownloaded
    | ProgressStarting
    | ProgressBuilding
    | ProgressInstalling
    | ProgressCompleted

progressMessage :: Logger -> ProgressPhase -> String -> IO ()
progressMessage logger phase subject = do
    logInfo logger $ phaseStr ++ subject ++ "\n"
  where
    phaseStr = case phase of
        ProgressDownloading ->
            "Downloading  "
        ProgressDownloaded ->
            "Downloaded   "
        ProgressStarting ->
            "Starting     "
        ProgressBuilding ->
            "Building     "
        ProgressInstalling ->
            "Installing   "
        ProgressCompleted ->
            "Completed    "


-- | From Control.Monad.Extra
--   https://hackage.haskell.org/package/extra-1.7.9
concatMapM :: Monad m => (a -> m [b]) -> [a] -> m [b]
{-# INLINE concatMapM #-}
concatMapM op = foldr f (pure [])
  where
    f x xs = do x' <- op x; if null x' then xs else do xs' <- xs; pure $ x' ++ xs'


