{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Constructive traces (DESIGN.md §11), and the database that keeps them
-- and the file digests between runs.
--
-- A trace records one run of an action: the digest of its command, the
-- digests of the inputs it was given, the digests of the inputs it
-- discovered while running, and the digests of what it wrote. A later run
-- with the same command and the same inputs, whose
-- discovered files still have the same digests, and whose outputs are
-- still on disk with the same digests, need not run again: that is the
-- two-step lookup of §11, as Buck2's dep files and ccache's direct mode
-- do it.
--
-- Several traces are kept per key, so that a key whose inputs go back to
-- an earlier combination is still up to date; the content-addressed store
-- of §9 will serve those outputs, and today they are checked on disk.
module Latti.Engine.Trace (
    -- * Traces
    Trace (..),
    Traces,
    emptyTraces,
    tracesFor,
    recordTrace,

    -- * The database
    Database (..),
    emptyDatabase,
    loadDatabase,
    saveDatabase,
) where

import Codec.Serialise (Serialise, deserialiseOrFail, serialise)
import Control.Exception (IOException, try)
import qualified Data.ByteString.Lazy as LBS
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Word (Word32)
import GHC.Generics (Generic)
import System.Directory.OsPath (doesFileExist, renameFile)
import qualified System.File.OsPath as File
import System.OsPath (OsPath, unsafeEncodeUtf, (<.>))

import Latti.Engine.Digest
import Latti.Engine.Path (Path)

-- | One run of an action.
data Trace = Trace
    { traceCommand :: Digest
    -- ^ What the action did ('Latti.Engine.Rules.ruleCommand').
    , traceInputs :: Map Path Digest
    -- ^ The static inputs, the edge file and the inputs it added.
    , traceDiscovered :: Map Path Digest
    -- ^ What the action reported it read, after running.
    , traceOutputs :: Map Path Digest
    }
    deriving (Eq, Show, Generic, Serialise)

-- | The traces of every key, most recent first.
newtype Traces k = Traces (Map k [Trace])
    deriving stock (Show)
    deriving newtype (Serialise)

emptyTraces :: Traces k
emptyTraces = Traces Map.empty

tracesFor :: Ord k => k -> Traces k -> [Trace]
tracesFor k (Traces m) = Map.findWithDefault [] k m

-- | How many traces a key keeps. Each distinct combination of inputs a key
-- was built with costs one; beyond this many the oldest goes.
tracesPerKey :: Int
tracesPerKey = 8

-- | Record a run. It replaces an earlier trace with the same command, the
-- same inputs and the same discovered files, since that one's outputs are
-- what the run just overwrote.
recordTrace :: Ord k => k -> Trace -> Traces k -> Traces k
recordTrace k t (Traces m) = Traces (Map.insert k (take tracesPerKey (t : filter (not . same) old)) m)
  where
    old = Map.findWithDefault [] k m
    same t' = traceCommand t' == traceCommand t && traceInputs t' == traceInputs t && Map.keys (traceDiscovered t') == Map.keys (traceDiscovered t)

-------------------------------------------------------------------------------
-- The database
-------------------------------------------------------------------------------

-- | What a build keeps between runs.
data Database k = Database
    { databaseTraces :: Traces k
    , databaseFiles :: FileCache
    }
    deriving (Generic, Serialise)

emptyDatabase :: Database k
emptyDatabase = Database emptyTraces Map.empty

-- | Bumped when the encoding changes; a database of another version is
-- dropped, which costs one rebuild.
databaseFormat :: Word32
databaseFormat = 3

-- | Read the database. A missing file is an empty database; a file that
-- does not decode, or decodes to another format, is 'Left', and the caller
-- may go on with an empty one.
loadDatabase :: (Ord k, Serialise k) => OsPath -> IO (Either String (Database k))
loadDatabase path = do
    exists <- doesFileExist path
    if not exists
        then return (Right emptyDatabase)
        else do
            -- Strictly: the decoder stops at the end of the value without
            -- asking for the end of the file, so a lazy read would leave the
            -- file open until a collection, and on Windows 'saveDatabase'
            -- cannot rename over an open file.
            r <- try (LBS.fromStrict <$> File.readFile' path)
            case r of
                Left (e :: IOException) -> return (Left (show e))
                Right bytes -> case deserialiseOrFail bytes of
                    Left err -> return (Left (show err))
                    Right (format, db)
                        | format == databaseFormat -> return (Right db)
                        | otherwise -> return (Left ("database format " ++ show (format :: Word32) ++ ", expected " ++ show databaseFormat))

-- | Write the database, to a temporary name first and then over the old
-- one, so that an interrupted write leaves the old database in place.
saveDatabase :: (Ord k, Serialise k) => OsPath -> Database k -> IO ()
saveDatabase path db = do
    let tmp = path <.> unsafeEncodeUtf "tmp"
    File.writeFile tmp (serialise (databaseFormat, db))
    renameFile tmp path
