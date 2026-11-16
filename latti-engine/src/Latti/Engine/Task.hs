{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Planning tasks (DESIGN.md §8, §11): the steps of planning as tasks in
-- the sense of *Build Systems à la Carte*, computations whose one way to
-- learn anything is to fetch a key.
--
-- A key @k a@ names a value of type @a@. It is an 'Input', read from the
-- world, or it is 'Computed' by a 'Task'. A task is pure: it declares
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
-- computes each key at most once and records what each task fetched,
-- round by round ('fetched'). Nothing is kept between sessions: there is
-- no trace and no rebuilder for tasks.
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
    Definition (..),
    Tasks (..),

    -- * Running
    Session,
    newSession,
    fetch,
    fetched,
    TaskError (..),

    -- * Reading the world, for inputs
    readFileIfExists,
    listDirectoryIfExists,
) where

import Control.Concurrent.Async (Concurrently (..))
import Control.Concurrent.STM
import Control.Exception
import qualified Data.ByteString as BS
import Data.Dynamic (Dynamic, fromDynamic, toDyn)
import Data.Functor.Const (Const (..))
import Data.List (sort)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Typeable (Typeable)
import System.Directory.OsPath (doesDirectoryExist, doesFileExist, listDirectory)
import qualified System.File.OsPath as File
import System.OsPath (OsPath)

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
    deriving (Eq, Ord)

instance Show KeyName where
    show (KeyName s) = s

-- | What a key is.
data Definition k a where
    -- | Read from the world: a file, a directory's listing, a fact of the
    -- invocation. The one place planning does I/O.
    Input :: Typeable a => IO a -> Definition k a
    -- | Computed from other keys.
    Computed :: Typeable a => Task k a -> Definition k a

-- | The name and the definition of every key.
data Tasks k = Tasks
    { keyName :: forall a. k a -> KeyName
    , keyDefinition :: forall a. k a -> Definition k a
    }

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

-- | A key's state: claimed, or done with a value or with what its
-- computation threw.
type Slot = TVar (Maybe (Either SomeException Dynamic))

-- | One run of planning: every key fetched so far, and what each task
-- fetched.
data Session k = Session
    { sessionTasks :: Tasks k
    , sessionSlots :: TVar (Map KeyName Slot)
    , sessionFetched :: TVar (Map KeyName [[KeyName]])
    }

newSession :: Tasks k -> IO (Session k)
newSession tasks = Session tasks <$> newTVarIO Map.empty <*> newTVarIO Map.empty

-- | The value of a key, computed at most once in the session. What an
-- input or a task throws is thrown here, and to every other demand of
-- the key.
fetch :: Session k -> k a -> IO a
fetch session = fetchKey session []

-- | What every task computed so far fetched, round by round. An input
-- has no entry.
fetched :: Session k -> IO (Map KeyName [[KeyName]])
fetched Session{sessionFetched} = readTVarIO sessionFetched

-- | Claim the key or wait for whoever did. A cycle is reported only by
-- the chain of demands that closes it. Two chains that each claimed a
-- key the other needs wait on each other and are not detected, as in the
-- scheduler.
fetchKey :: forall k a. Session k -> [KeyName] -> k a -> IO a
fetchKey session@Session{sessionTasks, sessionSlots, sessionFetched} stack k
    | name `elem` stack = throwIO (TaskCycle (name : reverse (takeWhile (/= name) stack) ++ [name]))
    | otherwise = case keyDefinition sessionTasks k of
        Input act -> claim (act >>= evaluate)
        Computed task -> claim $ do
            (a, rounds) <- runTask [] task
            atomically (modifyTVar' sessionFetched (Map.insert name (reverse rounds)))
            return a
  where
    name = keyName sessionTasks k

    claim :: Typeable a => IO a -> IO a
    claim act = do
        fresh <- newTVarIO Nothing
        claimed <- atomically $ do
            slots <- readTVar sessionSlots
            case Map.lookup name slots of
                Nothing -> do
                    writeTVar sessionSlots (Map.insert name fresh slots)
                    return Nothing
                Just slot -> readTVar slot >>= maybe retry (return . Just)
        case claimed of
            Just (Left e) -> throwIO e
            Just (Right value) -> maybe (throwIO (KeyNameClash name)) return (fromDynamic value)
            Nothing -> do
                r <- try act
                atomically (writeTVar fresh (Just (toDyn <$> r)))
                either (throwIO :: SomeException -> IO a) return r

    -- The rounds in turn; the needs of one round at once. The value is
    -- forced to weak head normal form here, so that an exception from
    -- computing that much is this key's. One from deeper in the value
    -- is thrown wherever it is forced.
    runTask :: [[KeyName]] -> Task k a -> IO (a, [[KeyName]])
    runTask rounds = \case
        Done a -> do
            a' <- evaluate a
            return (a', rounds)
        Round needs@(Needs n) next -> do
            x <- runConcurrently (n (Concurrently . fetchKey session (name : stack)))
            runTask (needed sessionTasks needs : rounds) (next x)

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
