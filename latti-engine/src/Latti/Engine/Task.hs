{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Planning tasks (DESIGN.md §8, §11): the steps of planning as tasks in
-- the sense of *Build Systems à la Carte*, computations whose one way to
-- learn anything is to fetch a key.
--
-- A key @k a@ names a value of type @a@. It is an 'Input', read from the
-- world, or it is computed by a 'Task'. A task is pure: it declares
-- what it needs, a value of 'Needs', and computes from what it is given.
-- 'Needs' is applicative and nothing more, so a task's needs are known
-- before it computes anything ('needed'), and are fetched together.
-- Needs that a fetched value names are another /round/ ('needing'). A
-- task has no monad, so that a round is written only where a value names
-- a key (§8). Only an input does I/O.
--
-- Running ('fetch') follows the scheduler ("Latti.Engine.Scheduler"): a
-- key is claimed or waited for, so two demands of one key share one
-- computation, and a round's needs are fetched concurrently. A 'Session'
-- brings each key up to date at most once and records what each task
-- fetched, round by round ('fetched'). When a need of a round throws,
-- the others are cancelled. A cancelled key was not brought up to date
-- and has no outcome: its claim is released, and the next demand of it
-- claims it.
--
-- What is kept between sessions is a 'TaskDatabase'. Every value has a
-- digest: an input's is taken without reading it whole where that can be
-- done ('Source'), and a task's is that of its value's serialised form
-- ('Kept'). A kept task has a verifying trace: round by round, the keys
-- it fetched with their digests, and the digest of its own value. To
-- bring it up to date the session brings the keys of the trace up to
-- date, a round at a time, and compares digests. When every round
-- stands, so does the task, with the digest recorded: nothing is
-- computed, and its value is not read back until a task that computes,
-- or the caller, asks for it. When one does not, the task is computed,
-- and if its value has the digest it had, its dependents stand (early
-- cutoff). A task that is only 'Computed' has no codec, so no digest:
-- it is computed in every session, and so is a task that needs it.
--
-- A trace names its keys, and a later session has to find them again, so
-- 'Tasks' gives a key for a name as well as a name for a key.
--
-- The database is one file between runs ('loadTaskDatabase',
-- 'saveTaskDatabase'), as the actions' is ("Latti.Engine.Trace"); the
-- caller says where.
module Latti.Engine.Task (
    -- * Needs
    Needs,
    need,
    needed,

    -- * Tasks
    Task,
    done,
    needing,
    compute,

    -- * Keys
    KeyName (..),
    SomeKey (..),
    Definition (..),
    Tasks (..),
    mapKeys,
    mapDefinition,

    -- * Inputs
    Source,
    source,
    fileSource,
    listingSource,
    valueSource,
    reading,
    deferred,

    -- * Kept values
    Codec (..),
    TaskDatabase,
    taskDatabaseKeys,
    emptyTaskDatabase,
    loadTaskDatabase,
    saveTaskDatabase,

    -- * Running
    Session,
    newSession,
    resumeSession,
    sessionDatabase,
    fetch,
    fetched,
    computed,
    restored,
    TaskError (..),

    -- * Reading the world, for inputs
    readFileIfExists,
    listDirectoryIfExists,
) where

import Codec.Serialise (Serialise, deserialiseOrFail, serialise)
import Control.Concurrent.Async (Concurrently (..))
import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.Dynamic (Dynamic, fromDynamic, toDyn)
import Data.Functor.Const (Const (..))
import Data.List (sort)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Typeable (Typeable)
import Data.Word (Word32)
import GHC.Generics (Generic)
import System.Directory.OsPath (doesDirectoryExist, doesFileExist, listDirectory, renameFile)
import qualified System.File.OsPath as File
import System.OsPath (OsPath, unsafeEncodeUtf, (<.>))

import Latti.Engine.Digest
import Latti.Engine.Path (Path, fromOsPath)

-------------------------------------------------------------------------------
-- Needs
-------------------------------------------------------------------------------

-- | What a task needs: the values of some keys, combined. Applicative
-- only, so the keys are there to see without a value in hand.
newtype Needs k a = Needs (forall f. Applicative f => (forall x. k x -> f x) -> f a)

instance Functor (Needs k) where
    fmap f (Needs n) = Needs (\get -> fmap f (n get))

instance Applicative (Needs k) where
    pure a = Needs (\_ -> pure a)
    Needs f <*> Needs a = Needs (\get -> f get <*> a get)

-- | The value of a key.
need :: k a -> Needs k a
need k = Needs (\get -> get k)

-- | The keys a value of 'Needs' names, in order, by the names the tasks
-- give them.
needed :: Tasks k -> Needs k a -> [KeyName]
needed Tasks{keyName} (Needs n) = getConst (n (\k -> Const [keyName k]))

-------------------------------------------------------------------------------
-- Tasks
-------------------------------------------------------------------------------

-- | A task: rounds of needs, each named by the values of the rounds
-- before it, and at the end a value. Deliberately not a monad.
data Task k a
    = Done a
    | forall x. Round (Needs k x) (x -> Task k a)

instance Functor (Task k) where
    fmap f = \case
        Done a -> Done (f a)
        Round n next -> Round n (fmap f . next)

-- | A task that needs nothing more.
done :: a -> Task k a
done = Done

-- | A round: fetch these, then go on with their values. The continuation
-- is for a value that names a key (§8); what can be computed from this
-- round's values alone belongs in 'compute'.
needing :: Needs k x -> (x -> Task k a) -> Task k a
needing = Round

-- | A task of one round, which most are: fetch these, and compute.
compute :: Needs k x -> (x -> a) -> Task k a
compute n f = Round n (Done . f)

-------------------------------------------------------------------------------
-- Keys
-------------------------------------------------------------------------------

-- | A key's name: what tells it from every other key, the same in every
-- run. Two keys with one name are one key.
newtype KeyName = KeyName String
    deriving stock (Eq, Ord)
    deriving newtype (Serialise)

instance Show KeyName where
    show (KeyName s) = s

-- | A key of some type.
data SomeKey k = forall a. SomeKey (k a)

-- | What a key is.
data Definition k a where
    -- | Read from the world: a file, a directory's listing, a fact of the
    -- invocation. The one place planning does I/O.
    Input :: Typeable a => Source a -> Definition k a
    -- | Computed from other keys, in every session: its value has no
    -- serialised form, so it has no digest and nothing is kept of it.
    Computed :: Typeable a => Task k a -> Definition k a
    -- | Computed from other keys, and kept: brought up to date from its
    -- trace, and its value read back from its serialised form.
    Kept :: Typeable a => Codec a -> Task k a -> Definition k a

-- | The name and the definition of every key, and the key of a name: a
-- trace names the keys a task fetched, and the session that checks it
-- needs them again. A name that is no key's, of a key that is gone since
-- the trace was made, is 'Nothing', and the trace does not stand.
data Tasks k = Tasks
    { keyName :: forall a. k a -> KeyName
    , keyNamed :: KeyName -> Maybe (SomeKey k)
    , keyDefinition :: forall a. k a -> Definition k a
    }

-- | A task over the keys of a wider key type: of a stage whose keys are
-- among the keys of planning as a whole.
mapKeys :: (forall x. k x -> k' x) -> Task k a -> Task k' a
mapKeys f = \case
    Done a -> Done a
    Round (Needs n) next -> Round (Needs (\get -> n (get . f))) (mapKeys f . next)

-- | A definition over the keys of a wider key type ('mapKeys').
mapDefinition :: (forall x. k x -> k' x) -> Definition k a -> Definition k' a
mapDefinition f = \case
    Input s -> Input s
    Computed t -> Computed (mapKeys f t)
    Kept c t -> Kept c (mapKeys f t)

-------------------------------------------------------------------------------
-- Inputs
-------------------------------------------------------------------------------

-- | An input: how to digest what it reads, and how to read it. The two
-- are apart so that an input whose digest stands is not read: a file's
-- digest comes from its stamp, through the session's cache of file
-- digests, and its bytes are read only for a task that computes.
newtype Source a = Source (FileDigests -> IO (Digest, IO a))

instance Functor Source where
    fmap f (Source s) = Source (fmap (fmap (fmap f)) . s)

-- | An input from its two parts: the digest, taken now, and the action
-- that reads the value, run at most once and only if the value is asked
-- for.
source :: (FileDigests -> IO (Digest, IO a)) -> Source a
source = Source

-- | A file's contents, or 'Nothing' when there is no such file. Its
-- digest is the file's, from the cache when its stamp stands.
fileSource :: OsPath -> Source (Maybe BS.ByteString)
fileSource path = Source $ \files -> do
    d <- fileDigest files (fromOsPath path)
    return (maybe (hashString "no file") (\bytes -> hashDigests [hashString "file", bytes]) d, readFileIfExists path)

-- | A directory's entries, sorted, or 'Nothing' when there is no such
-- directory. A listing has no stamp that says less than itself, so it is
-- read to be digested, once.
listingSource :: OsPath -> Source (Maybe [OsPath])
listingSource path = Source $ \_ -> do
    entries <- listDirectoryIfExists path
    let d = case entries of
            Nothing -> hashString "no directory"
            Just names -> hashDigests (hashString "directory" : map (hashLazyBytes . serialise . fromOsPath) names)
    return (d, return entries)

-- | A value that is read whole to be digested: a register, a fact of the
-- invocation.
valueSource :: (a -> Digest) -> IO a -> Source a
valueSource digest act = Source $ \_ -> do
    a <- act >>= evaluate
    return (digest a, return a)

-- | An input whose value goes through an action when it is read: a
-- conversion that needs 'IO'. The digest is the input's as it was.
reading :: (a -> IO b) -> Source a -> Source b
reading f (Source s) = Source $ \files -> do
    (d, value) <- s files
    return (d, value >>= f)

-- | An input that an action makes: one whose path has to be converted
-- before it names a file.
deferred :: IO (Source a) -> Source a
deferred make = Source $ \files -> do
    Source s <- make
    s files

-------------------------------------------------------------------------------
-- Kept values
-------------------------------------------------------------------------------

-- | A value's serialised form: what it is kept as, and what its digest
-- is of. Two values with one encoding are one value to the engine, so
-- 'encode' has to tell apart whatever a dependent can.
data Codec a = Codec
    { encode :: a -> BS.ByteString
    , decode :: BS.ByteString -> Maybe a
    }

-- | A task's trace: what it fetched, round by round, each key with the
-- digest of its value, and the digest of the value it computed.
data TaskTrace = TaskTrace
    { traceRounds :: [[(KeyName, Digest)]]
    , traceValue :: Digest
    }
    deriving (Eq, Generic, Serialise)

-- | The digest of everything a task fetched: what its kept value is
-- stored under, with its key.
inputsDigest :: [[(KeyName, Digest)]] -> Digest
inputsDigest rounds = hashDigests [hashDigests (hashString name : [d]) | (KeyName name, d) <- concat rounds]

-- | What planning keeps between sessions: the trace of every kept task,
-- its value by the digest of what it fetched, the cache of file digests,
-- and the files each input's digest asked that cache for. One trace and
-- one value a key: a task whose needs go back to an earlier combination
-- is computed again. Two databases are equal when a session started from
-- either would do the same, so a session that left its database as it
-- found it has nothing to write.
data TaskDatabase = TaskDatabase
    { taskTraces :: Map KeyName TaskTrace
    , taskValues :: Map KeyName (Digest, BS.ByteString)
    , taskFiles :: FileCache
    , taskInputFiles :: Map KeyName (Set Path)
    }
    deriving (Eq, Generic, Serialise)

emptyTaskDatabase :: TaskDatabase
emptyTaskDatabase = TaskDatabase Map.empty Map.empty Map.empty Map.empty

-- | The names a database holds anything under: the kept tasks, and the
-- inputs whose files it has digests of.
taskDatabaseKeys :: TaskDatabase -> Set KeyName
taskDatabaseKeys db = Set.unions [Map.keysSet (taskTraces db), Map.keysSet (taskValues db), Map.keysSet (taskInputFiles db)]

-- | Bumped when the encoding changes; a database of another format is
-- dropped, which costs one planning from nothing.
taskDatabaseFormat :: Word32
taskDatabaseFormat = 2

-- | Read the database. A missing file is an empty database; a file that
-- does not decode, or decodes to another format, is 'Left', and the caller
-- may go on with an empty one.
loadTaskDatabase :: OsPath -> IO (Either String TaskDatabase)
loadTaskDatabase path = do
    exists <- doesFileExist path
    if not exists
        then return (Right emptyTaskDatabase)
        else do
            -- Strictly, so that the file is closed before 'saveTaskDatabase'
            -- renames over it: the decoder does not ask for the end of the
            -- file, and Windows cannot rename over an open one.
            r <- try (LBS.fromStrict <$> File.readFile' path)
            return $ case r of
                Left (e :: IOException) -> Left (show e)
                Right bytes -> case deserialiseOrFail bytes of
                    Left err -> Left (show err)
                    Right (format, db)
                        | format == taskDatabaseFormat -> Right db
                        | otherwise -> Left ("database format " ++ show (format :: Word32) ++ ", expected " ++ show taskDatabaseFormat)

-- | Write the database, to a temporary name first and then over the old
-- one, so that an interrupted write leaves the old database in place.
saveTaskDatabase :: OsPath -> TaskDatabase -> IO ()
saveTaskDatabase path db = do
    let tmp = path <.> unsafeEncodeUtf "tmp"
    File.writeFile tmp (serialise (taskDatabaseFormat, db))
    renameFile tmp path

-------------------------------------------------------------------------------
-- Running
-------------------------------------------------------------------------------

data TaskError
    = -- | A task needs its own value, through these keys; the first is at
      -- both ends.
      TaskCycle [KeyName]
    | -- | Two keys of different types have this name.
      KeyNameClash KeyName
    deriving (Show)

instance Exception TaskError where
    displayException = \case
        TaskCycle names -> "a planning task depends on itself: " ++ unwords (map show names)
        KeyNameClash name -> "two planning keys of different types are named " ++ show name

-- | A key brought up to date: the digest of its value, when it has one,
-- and its value, which is in hand or is read on the first demand.
data Result = Result
    { resultDigest :: Maybe Digest
    , resultValue :: IO Dynamic
    }

-- | A key's state: claimed, or up to date, or failed with what bringing
-- it up to date threw.
type Slot = TVar (Maybe (Either SomeException Result))

-- | One run of planning: every key brought up to date so far, what each
-- task fetched, and what the session keeps.
data Session k = Session
    { sessionTasks :: Tasks k
    , sessionSlots :: TVar (Map KeyName Slot)
    , sessionFetched :: TVar (Map KeyName [[KeyName]])
    , sessionBefore :: TaskDatabase
    , sessionTraces :: TVar (Map KeyName TaskTrace)
    , sessionValues :: TVar (Map KeyName (Digest, BS.ByteString))
    , sessionFiles :: FileDigests
    , sessionInputFiles :: TVar (Map KeyName (Set Path))
    -- ^ The files the digest of each input brought up to date asked for.
    , sessionComputed :: TVar (Set KeyName)
    , sessionRestored :: TVar (Set KeyName)
    }

-- | A session that starts from nothing: every task is computed.
newSession :: Tasks k -> IO (Session k)
newSession tasks = resumeSession tasks emptyTaskDatabase

-- | A session that starts from what an earlier one kept.
resumeSession :: Tasks k -> TaskDatabase -> IO (Session k)
resumeSession tasks before =
    Session tasks
        <$> newTVarIO Map.empty
        <*> newTVarIO Map.empty
        <*> pure before
        <*> newTVarIO (taskTraces before)
        <*> newTVarIO (taskValues before)
        <*> newFileDigests (taskFiles before)
        <*> newTVarIO Map.empty
        <*> newTVarIO Set.empty
        <*> newTVarIO Set.empty

-- | What the session keeps for the next: what it started from, with the
-- traces and the values of the tasks it computed in place of theirs, and
-- without what nothing needs any more.
--
-- A kept task stays when the session brought it up to date; when no
-- trace needed it before, so that it is one the caller fetches, which a
-- session that stopped short of it leaves alone; or when the trace of a
-- task that stays needs it. So a task is dropped once every task that
-- needed it has been computed again without it, and what only it needed
-- goes with it. A task both fetched by the caller and needed by another
-- task is in the last case: it is dropped when that trace goes and the
-- session did not fetch it. A name the key space does not read is
-- dropped: no session of these tasks can ask for it.
--
-- A file's digest stays while an input that stays asked for it: an
-- input the session brought up to date, or one that the trace of a task
-- that stays needs.
sessionDatabase :: Session k -> IO TaskDatabase
sessionDatabase Session{sessionTasks, sessionSlots, sessionBefore, sessionTraces, sessionValues, sessionFiles, sessionInputFiles} = do
    reached <- Map.keysSet <$> readTVarIO sessionSlots
    traces <- readTVarIO sessionTraces
    values <- readTVarIO sessionValues
    files <- snapshotFileDigests sessionFiles
    asked <- readTVarIO sessionInputFiles
    let needs trace = Set.fromList (map fst (concat (traceRounds trace)))
        neededBefore = foldMap needs (taskTraces sessionBefore)
        known name = isJust (keyNamed sessionTasks name)
        -- The tasks that stay: from the ones reached and the ones the
        -- caller fetched, through the traces.
        staying = closure Set.empty [name | name <- Map.keys traces, known name, name `Set.member` reached || name `Set.notMember` neededBefore]
        closure seen [] = seen
        closure seen (name : rest)
            | name `Set.member` seen = closure seen rest
            | otherwise =
                closure
                    (Set.insert name seen)
                    ([need' | Just trace <- [Map.lookup name traces], need' <- Set.toList (needs trace), known need', need' `Map.member` traces] ++ rest)
        stayingTraces = Map.restrictKeys traces staying
        -- An input reached has the files it asked for now, which may be
        -- none; one not reached, those it asked for when it last was.
        inputFiles =
            Map.filter (not . Set.null) $
                Map.union asked (Map.restrictKeys (taskInputFiles sessionBefore) (foldMap needs stayingTraces `Set.difference` reached))
    return
        TaskDatabase
            { taskTraces = stayingTraces
            , taskValues = Map.restrictKeys values staying
            , taskFiles = Map.restrictKeys files (Set.unions (Map.elems inputFiles))
            , taskInputFiles = inputFiles
            }

-- | The value of a key, brought up to date at most once in the session.
-- What an input or a task throws is thrown here, and to every other
-- demand of the key. An asynchronous exception is not the key's: it ends
-- the demand it reaches, and no other.
fetch :: forall k a. Session k -> k a -> IO a
fetch session k = case keyDefinition (sessionTasks session) k of
    Input{} -> typed
    Computed{} -> typed
    Kept{} -> typed
  where
    typed :: Typeable a => IO a
    typed = bring session [] k >>= valueOf session (keyName (sessionTasks session) k)

-- | What every task brought up to date so far fetched, round by round:
-- as it ran, or as its trace has it when the trace stood. An input has
-- no entry.
fetched :: Session k -> IO (Map KeyName [[KeyName]])
fetched Session{sessionFetched} = readTVarIO sessionFetched

-- | The tasks the session computed.
computed :: Session k -> IO (Set KeyName)
computed Session{sessionComputed} = readTVarIO sessionComputed

-- | The tasks whose kept value the session read back.
restored :: Session k -> IO (Set KeyName)
restored Session{sessionRestored} = readTVarIO sessionRestored

-- | A result's value at its key's type. Another type is another key
-- with the same name.
valueOf :: Typeable a => Session k -> KeyName -> Result -> IO a
valueOf _ name result = resultValue result >>= maybe (throwIO (KeyNameClash name)) return . fromDynamic

-- | An action run on the first demand, whose outcome every demand gets:
-- its value, or what it threw. A run that an interrupt ends has no
-- outcome, and the next demand runs the action again: 'modifyMVar' puts
-- the empty cell back.
once :: forall a. IO a -> IO (IO a)
once act = do
    cell <- newMVar Nothing
    return $ do
        r <- modifyMVar cell $ \case
            Just r -> return (Just r, r)
            Nothing -> do
                r <- try act
                case r of
                    Left e | interrupt e -> throwIO e
                    _ -> return (Just r, r)
        either (throwIO :: SomeException -> IO a) return r

-- | Whether an exception is an interrupt: thrown to the thread, not by
-- what it ran. It says nothing of the key being brought up to date, so it
-- is never a key's outcome. The scheduler draws the same line for
-- actions.
interrupt :: SomeException -> Bool
interrupt e = case fromException e of
    Just (SomeAsyncException _) -> True
    Nothing -> False

-- | Bring a key up to date: claim it or wait for whoever did. A cycle is
-- reported only by the chain of demands that closes it. Two chains that
-- each claimed a key the other needs wait on each other and are not
-- detected, as in the scheduler.
bring :: forall k a. Session k -> [KeyName] -> k a -> IO Result
bring session@Session{sessionTasks, sessionSlots, sessionFetched, sessionBefore, sessionTraces, sessionValues, sessionFiles, sessionInputFiles, sessionComputed, sessionRestored} stack k
    | name `elem` stack = throwIO (TaskCycle (name : reverse (takeWhile (/= name) stack) ++ [name]))
    | otherwise = claim $ case keyDefinition sessionTasks k of
        Input (Source src) -> do
            -- The files its digest asks the cache for are the input's,
            -- for what the session keeps ('sessionDatabase').
            (files, asked) <- watchingFileDigests sessionFiles
            (d, value) <- src files
            paths <- asked
            atomically (modifyTVar' sessionInputFiles (Map.insert name paths))
            Result (Just d) <$> once (toDyn <$> (value >>= evaluate))
        Computed task -> do
            (a, _) <- run task
            return (Result Nothing (return (toDyn a)))
        Kept codec task -> case Map.lookup name (taskTraces sessionBefore) of
            Nothing -> computeAndKeep codec task
            Just trace -> do
                stands <- verify (traceRounds trace)
                if stands
                    then do
                        atomically (modifyTVar' sessionFetched (Map.insert name (map (map fst) (traceRounds trace))))
                        Result (Just (traceValue trace)) <$> once (toDyn <$> restore codec task trace)
                    else computeAndKeep codec task
  where
    name = keyName sessionTasks k

    -- Masked from the claim to the slot's change, so that a claimed slot
    -- is never left as it is, with its waiters; the wait for another
    -- claimant is interruptible all the same. An interrupt of the
    -- computation releases the claim: the slot leaves the map, which
    -- wakes the waiters, and the first of them claims the key.
    claim :: IO Result -> IO Result
    claim act = do
        fresh <- newTVarIO Nothing
        mask $ \unmasked -> do
            claimed <- atomically $ do
                slots <- readTVar sessionSlots
                case Map.lookup name slots of
                    Nothing -> do
                        writeTVar sessionSlots (Map.insert name fresh slots)
                        return Nothing
                    Just slot -> readTVar slot >>= maybe retry (return . Just)
            case claimed of
                Just r -> either throwIO return r
                Nothing -> do
                    r <- try (unmasked act)
                    case r of
                        Left e | interrupt e -> do
                            atomically (modifyTVar' sessionSlots (Map.delete name))
                            throwIO e
                        _ -> do
                            atomically (writeTVar fresh (Just r))
                            either (throwIO :: SomeException -> IO Result) return r

    -- Whether a trace stands: its rounds in turn, the keys of one round
    -- at once, each brought up to date and its digest compared. A round
    -- is looked at only when the ones before it stand, since its keys
    -- are named by their values. What bringing a key up to date throws
    -- is this key's too: computing the task would fetch the same key.
    verify :: [[(KeyName, Digest)]] -> IO Bool
    verify [] = return True
    verify (keys : rest) = do
        same <- runConcurrently (traverse (Concurrently . unchanged) keys)
        if and same then verify rest else return False

    unchanged :: (KeyName, Digest) -> IO Bool
    unchanged (needName, d) = case keyNamed sessionTasks needName of
        Nothing -> return False
        Just (SomeKey needKey) -> (== Just d) . resultDigest <$> bring session (name : stack) needKey

    -- The kept value of a task whose trace stood. One that is gone, is
    -- under other inputs or does not decode is computed after all.
    restore :: Typeable a => Codec a -> Task k a -> TaskTrace -> IO a
    restore codec task trace = case Map.lookup name (taskValues sessionBefore) of
        Just (inputs, bytes)
            | inputs == inputsDigest (traceRounds trace)
            , Just a <- decode codec bytes -> do
                atomically (modifyTVar' sessionRestored (Set.insert name))
                return a
        _ -> fst <$> runAndKeep codec task

    computeAndKeep :: Typeable a => Codec a -> Task k a -> IO Result
    computeAndKeep codec task = do
        (a, d) <- runAndKeep codec task
        return (Result (Just d) (return (toDyn a)))

    -- Compute a kept task: its value, and the digest of its serialised
    -- form. The trace is recorded when every key it fetched has a digest;
    -- one that fetched a key without has no trace, and is computed again
    -- next time.
    runAndKeep :: Codec a -> Task k a -> IO (a, Digest)
    runAndKeep codec task = do
        (a, rounds) <- run task
        let bytes = encode codec a
            d = hashBytes bytes
        atomically $ case traverse (traverse (\(needName, needDigest) -> (,) needName <$> needDigest)) rounds of
            Just digested -> do
                modifyTVar' sessionTraces (Map.insert name (TaskTrace digested d))
                modifyTVar' sessionValues (Map.insert name (inputsDigest digested, bytes))
            Nothing -> do
                modifyTVar' sessionTraces (Map.delete name)
                modifyTVar' sessionValues (Map.delete name)
        return (a, d)

    -- Run a task: the rounds in turn, the needs of one round at once,
    -- each with its value. The value is forced to weak head normal form
    -- here, so that an exception from computing that much is this key's.
    -- One from deeper in the value is thrown wherever it is forced.
    run :: Task k a -> IO (a, [[(KeyName, Maybe Digest)]])
    run task = do
        (a, rounds) <- go [] task
        atomically $ do
            modifyTVar' sessionFetched (Map.insert name (map (map fst) rounds))
            modifyTVar' sessionComputed (Set.insert name)
        return (a, rounds)
      where
        go rounds = \case
            Done a -> do
                a' <- evaluate a
                return (a', reverse rounds)
            Round (Needs n) next -> do
                (round', x) <- runConcurrently (getFetching (n (Fetching . Concurrently . needValue)))
                go (round' : rounds) (next x)

    needValue :: forall x. k x -> IO ([(KeyName, Maybe Digest)], x)
    needValue needKey = case keyDefinition sessionTasks needKey of
        Input{} -> typed
        Computed{} -> typed
        Kept{} -> typed
      where
        needName = keyName sessionTasks needKey
        typed :: Typeable x => IO ([(KeyName, Maybe Digest)], x)
        typed = do
            result <- bring session (name : stack) needKey
            x <- valueOf session needName result
            return ([(needName, resultDigest result)], x)

-- | The needs of a round, fetched at once: each key's name and digest, in
-- the order the task declared them, with the values combined.
newtype Fetching a = Fetching {getFetching :: Concurrently ([(KeyName, Maybe Digest)], a)}

instance Functor Fetching where
    fmap f (Fetching c) = Fetching (fmap (fmap f) c)

instance Applicative Fetching where
    pure a = Fetching (pure ([], a))
    Fetching f <*> Fetching a = Fetching ((\(ks, g) (ks', x) -> (ks ++ ks', g x)) <$> f <*> a)

-------------------------------------------------------------------------------
-- Reading the world
-------------------------------------------------------------------------------

-- | A file's contents, or 'Nothing' when there is no such file.
readFileIfExists :: OsPath -> IO (Maybe BS.ByteString)
readFileIfExists path = do
    exists <- doesFileExist path
    if exists then Just <$> File.readFile' path else return Nothing

-- | A directory's entries, or 'Nothing' when there is no such directory.
-- They are sorted, so that a listing is one value however the file system
-- hands its entries out, and by the platform's representation of a name
-- (DESIGN.md §14): a reader that wants another order sorts again.
listDirectoryIfExists :: OsPath -> IO (Maybe [OsPath])
listDirectoryIfExists path = do
    exists <- doesDirectoryExist path
    if exists then Just . sort <$> listDirectory path else return Nothing
