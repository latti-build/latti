{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | The scheduler (*Build Systems à la Carte*; DESIGN.md §11): suspending,
-- on threads and STM. Demanding a key claims it or waits for whoever did;
-- the claimant brings the key's inputs up to date, concurrently, asks the
-- rebuilder, and runs the action if it must. Two demands of one key share
-- one run. A job semaphore bounds the actions running at once; waiting
-- holds no job.
--
-- The one monadic step is the edge file (§8): after its static inputs an
-- action fetches the edge file its rules name, reads the paths in it, and
-- fetches those too. Everything else is applicative, and fetched at once.
--
-- Failure is a value. An action that throws, or does not write an output,
-- fails; its dependents do not run and are reported as skipped for it.
-- With 'configKeepGoing' everything else goes on. Without it, the first
-- failure stops the build: actions already running finish, and every
-- action that would start after it is reported 'Stopped' instead. Nothing
-- is recorded for a failed or stopped action, so it runs next time.
module Latti.Engine.Scheduler (
    -- * Building
    Config (..),
    Event (..),
    Outcome (..),
    Failure (..),
    Result,
    build,

    -- * The dry run
    Status (..),
    check,
) where

import Control.Concurrent.Async (forConcurrently)
import Control.Concurrent.QSem
import Control.Concurrent.STM hiding (check)
import Control.Exception
import Control.Monad (forM)
import Data.Either (lefts, rights)
import Data.IORef
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (maybeToList)
import System.FilePath (normalise)

import Latti.Engine.Digest
import Latti.Engine.Rebuilder
import Latti.Engine.Rules
import Latti.Engine.Trace

data Config k = Config
    { configJobs :: Int
    -- ^ How many actions may run at once.
    , configKeepGoing :: Bool
    -- ^ Whether actions that do not depend on a failure still run after it.
    , configEvent :: Event k -> IO ()
    -- ^ Told of every action's fate as it is decided, from the thread
    -- that decided it.
    }

data Event k
    = -- | About to run, and why.
      Started k Reason
    | Finished k (Outcome k)

data Outcome k
    = Fresh
    | Rebuilt
    | Failed (Failure k)
    deriving (Show)

data Failure k
    = -- | The action threw.
      ActionFailed SomeException
    | -- | It returned but did not write this output.
      OutputNotWritten FilePath
    | -- | A source file it reads does not exist.
      MissingInput FilePath
    | -- | An input's producer failed, so it did not run.
      Upstream k
    | -- | A cycle through the edges a discovery file added.
      Cycle [k]
    | -- | A demanded key the graph does not have.
      UnknownKey k
    | -- | The build was interrupted while it ran.
      Interrupted
    | -- | Not run: an earlier failure stopped the build, and
      -- 'configKeepGoing' was off.
      Stopped
    deriving (Show)

-- | What happened to every key the build visited.
type Result k = Map k (Outcome k)

type Outputs = Map FilePath Digest

-- | A key's state: claimed and running, or done.
type Slot k = TVar (Maybe (Either (Failure k) Outputs))

data Env k a = Env
    { envConfig :: Config k
    , envRules :: Rules k a
    , envGraph :: Graph k a
    , envSlots :: TVar (Map k (Slot k))
    , envOutcomes :: TVar (Result k)
    , envTraces :: TVar (Traces k)
    , envFiles :: FileDigests
    , envJobs :: QSem
    , envStopped :: TVar Bool
    -- ^ Set by the first failure unless 'configKeepGoing'; no action
    -- starts once it is.
    }

-- | Bring the targets up to date. Returns what happened to every key it
-- visited and the database to keep for the next run.
build :: forall k a. Ord k => Config k -> Rules k a -> Graph k a -> Database k -> [k] -> IO (Result k, Database k)
build config rules g Database{databaseTraces, databaseFiles} targets = do
    env <-
        Env config rules g
            <$> newTVarIO Map.empty
            <*> newTVarIO Map.empty
            <*> newTVarIO databaseTraces
            <*> newFileDigests databaseFiles
            <*> newQSem (max 1 (configJobs config))
            <*> newTVarIO False
    _ <- forConcurrently targets (fetchKey env [])
    outcomes <- readTVarIO (envOutcomes env)
    traces <- readTVarIO (envTraces env)
    files <- snapshotFileDigests (envFiles env)
    return (outcomes, Database traces files)

-- | The digest of a path, normalised: its producer's output, or the file
-- itself.
fetchPath :: Ord k => Env k a -> [k] -> FilePath -> IO (Either (Failure k) Digest)
fetchPath env stack path = case producerOfNormalised (envGraph env) path of
    Just k ->
        fetchKey env stack k >>= \case
            Left (Cycle c) -> return (Left (Cycle c))
            Left Stopped -> return (Left Stopped)
            Left _ -> return (Left (Upstream k))
            Right outs -> case Map.lookup path outs of
                Just d -> return (Right d)
                -- Unreachable: a producer that returned wrote every output.
                Nothing -> return (Left (Upstream k))
    Nothing -> maybe (Left (MissingInput path)) Right <$> fileDigest (envFiles env) path

-- | Claim the key or wait for its result. The claimant runs the task in
-- its own thread and publishes the result; an exception on the way out
-- publishes 'Interrupted' first, so that waiters are not left hanging.
fetchKey :: forall k a. Ord k => Env k a -> [k] -> k -> IO (Either (Failure k) Outputs)
fetchKey env@Env{envSlots} stack k
    | k `elem` stack = return (Left (Cycle (k : reverse (takeWhile (/= k) stack) ++ [k])))
    | otherwise = do
        fresh <- newTVarIO Nothing
        claimed <- atomically $ do
            slots <- readTVar envSlots
            case Map.lookup k slots of
                Nothing -> do
                    writeTVar envSlots (Map.insert k fresh slots)
                    return Nothing
                Just slot ->
                    readTVar slot >>= \case
                        Nothing -> retry
                        Just r -> return (Just r)
        case claimed of
            Just r -> return r
            Nothing -> do
                r <-
                    runTask env (k : stack) k
                        `onException` atomically (writeTVar fresh (Just (Left Interrupted)))
                atomically (writeTVar fresh (Just r))
                return r

-- | The task of one key: inputs, verdict, run. Its outcome is recorded and
-- reported here, the one place that knows it.
runTask :: forall k a. Ord k => Env k a -> [k] -> k -> IO (Either (Failure k) Outputs)
runTask env@Env{envConfig, envRules = rules, envGraph, envOutcomes, envTraces, envFiles, envJobs, envStopped} stack k =
    case lookupNode envGraph k of
        Nothing -> finish (Left (UnknownKey k))
        Just (a, Paths{pathsInputs, pathsOrderOnly, pathsOutputs, pathsDiscovery}) -> do
            -- The static edges, all at once; the order-only ones only for
            -- their failures.
            statics <- forConcurrently pathsInputs fetchNamed
            orders <- forConcurrently pathsOrderOnly fetchNamed
            -- Then the one monadic step: the edge file, and what it names.
            edges <- case pathsDiscovery of
                Nothing -> return (Right [])
                Just file -> do
                    r <- fetchNamed file
                    case r of
                        (_, Left f) -> return (Left f)
                        (_, Right d) -> do
                            added <- map normalise <$> ruleReadEdges rules a
                            fetched <- forConcurrently added fetchNamed
                            return (Right ((file, Right d) : fetched))
            case edges >>= \added -> maybe (Right added) Left (firstFailure (statics ++ orders ++ added)) of
                Left f -> finish (Left f)
                Right added -> do
                    let inputs = Map.fromList [(p, d) | (p, Right d) <- statics ++ added]
                    traces <- readTVarIO envTraces
                    verdict <- verify envFiles traces k inputs
                    case verdict of
                        UpToDate outs -> do
                            report Fresh
                            return (Right outs)
                        Rebuild reason -> do
                            -- Whether the build has stopped is asked once
                            -- the job is held: a failure may land while
                            -- this action waits for one.
                            ran <- bracket_ (waitQSem envJobs) (signalQSem envJobs) $ do
                                stopped <- readTVarIO envStopped
                                if stopped
                                    then return Nothing
                                    else do
                                        configEvent envConfig (Started k reason)
                                        Just <$> trySync (ruleRun rules a)
                            case ran of
                                Nothing -> finish (Left Stopped)
                                Just (Left e) -> finish (Left (ActionFailed e))
                                Just (Right ()) -> do
                                    discovered <- map normalise <$> ruleDiscovered rules a
                                    recorded <- recordRun envFiles inputs pathsOutputs discovered
                                    case recorded of
                                        Left missing -> finish (Left (OutputNotWritten missing))
                                        Right trace -> do
                                            atomically (modifyTVar' envTraces (recordTrace k trace))
                                            finish (Right (traceOutputs trace))
  where
    fetchNamed :: FilePath -> IO (FilePath, Either (Failure k) Digest)
    fetchNamed p = (p,) <$> fetchPath env stack p

    firstFailure :: [(FilePath, Either (Failure k) Digest)] -> Maybe (Failure k)
    firstFailure xs = case [f | (_, Left f) <- xs] of
        f : _ -> Just f
        [] -> Nothing

    -- A failure stops the build before it is reported, so that whoever
    -- hears of it sees the build stopped.
    finish :: Either (Failure k) Outputs -> IO (Either (Failure k) Outputs)
    finish r = do
        case r of
            Left Stopped -> return ()
            Left _ | not (configKeepGoing envConfig) -> atomically (writeTVar envStopped True)
            _ -> return ()
        report (either Failed (const Rebuilt) r)
        return r

    report :: Outcome k -> IO ()
    report outcome = do
        atomically (modifyTVar' envOutcomes (Map.insert k outcome))
        configEvent envConfig (Finished k outcome)

-- | 'try' for synchronous exceptions only: an interrupt goes through.
trySync :: IO a -> IO (Either SomeException a)
trySync act = do
    r <- try act
    case r of
        Left e | Just (SomeAsyncException _) <- fromException e -> throwIO e
        _ -> return r

-------------------------------------------------------------------------------
-- The dry run
-------------------------------------------------------------------------------

-- | What a build would do to a key.
data Status k
    = -- | Up to date.
      Current
    | -- | Would run, for this reason.
      Stale Reason
    | -- | An input's producer would run, so whether this one would cannot
      -- be known without running it: early cutoff may stop there.
      Downstream k
    deriving (Eq, Show)

-- | The build's decisions without the build: for every key the targets
-- need, whether it would run. Sequential, and nothing is written but the
-- returned database, whose file digests are refreshed where a file's stamp
-- changed and its traces are the ones given. When every key is 'Current',
-- 'build' would run nothing and return this database.
check :: forall k a. Ord k => Rules k a -> Graph k a -> Database k -> [k] -> IO (Map k (Status k), Database k)
check rules g Database{databaseTraces, databaseFiles} targets = do
    files <- newFileDigests databaseFiles
    memo <- newIORef Map.empty
    let statusOf :: k -> IO (Status k, Maybe Outputs)
        statusOf k = do
            m <- readIORef memo
            case Map.lookup k m of
                Just r -> return r
                Nothing -> do
                    r <- compute k
                    modifyIORef' memo (Map.insert k r)
                    return r

        compute :: k -> IO (Status k, Maybe Outputs)
        compute k = case lookupNode g k of
            Nothing -> return (Stale NeverBuilt, Nothing)
            Just (a, Paths{pathsInputs = statics, pathsOrderOnly = orders, pathsDiscovery}) -> do
                let discovery = maybeToList pathsDiscovery
                staticsD <- forM statics pathDigest
                ordersD <- forM orders pathDigest
                discoveryD <- forM discovery pathDigest
                case lefts (staticsD ++ ordersD ++ discoveryD) of
                    s : _ -> return (s, Nothing)
                    [] -> do
                        -- The edge file is current, so what it names is.
                        added <- case pathsDiscovery of
                            Nothing -> return []
                            Just _ -> map normalise <$> ruleReadEdges rules a
                        addedD <- forM added pathDigest
                        case lefts addedD of
                            s : _ -> return (s, Nothing)
                            [] -> do
                                let inputs =
                                        Map.fromList $
                                            zip statics (rights staticsD)
                                                ++ zip discovery (rights discoveryD)
                                                ++ zip added (rights addedD)
                                verdict <- verify files databaseTraces k inputs
                                return $ case verdict of
                                    UpToDate outs -> (Current, Just outs)
                                    Rebuild reason -> (Stale reason, Nothing)

        -- A normalised path's digest now, or the status that stops the
        -- question.
        pathDigest :: FilePath -> IO (Either (Status k) Digest)
        pathDigest p = case producerOfNormalised g p of
            Just k ->
                statusOf k >>= \case
                    (Current, Just outs) | Just d <- Map.lookup p outs -> return (Right d)
                    _ -> return (Left (Downstream k))
            Nothing -> maybe (Left (Stale (InputMissing p))) Right <$> fileDigest files p

    mapM_ statusOf targets
    statuses <- Map.map fst <$> readIORef memo
    files' <- snapshotFileDigests files
    return (statuses, Database databaseTraces files')
