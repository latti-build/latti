{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}

-- | Tests for planning tasks, over a toy planning in the shape of the
-- real one (DESIGN.md §8): a project file names package directories, a
-- directory's listing names its package file, and the workspace is every
-- package read.
--
-- The properties: the values are right; what a task needs is known
-- without running it; a task's rounds are recorded as it declared them;
-- an input is read once however often it is needed, and concurrently
-- demanded keys share one computation; a file that does not exist is a
-- value; what an input throws reaches every demand of it; a task that
-- needs itself is a cycle, named; and two keys of different types with
-- one name are refused. A need cancelled because its sibling failed did
-- not fail: asked for again, by the same chain of demands or by another
-- that was waiting for it, it is brought up to date ('cancelled').
--
-- Then what a session keeps for the next ('kept'), each session started
-- from the database of the one before after a round trip through its
-- serialised form: over an unchanged world nothing is computed and no
-- input is read; an edit reaches the tasks that fetched the file and
-- their dependents, and no other; a task that computes the value it had
-- stops the rebuild; a file and a directory that appear where they were
-- looked for are seen; a kept value is read back only for a task that
-- computes and for the caller; a task without a codec is computed in
-- every session, and so is one that needs it; and a file whose stamp
-- stands is not read to be digested.
--
-- And the database as a file ('onDisk'): what is written is read back,
-- a file that is not there is an empty database, and a file that is no
-- database, or is one of another format, is refused.
--
-- These are chosen cases. "TaskModel" searches the sequences: random
-- edits, demands and interrupted demands over a toy of its own, each
-- kept session against an evaluation from nothing.
module Main (main) where

import Codec.Serialise (deserialise, serialise)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (async, concurrently, wait)
import Control.Concurrent.MVar
import Control.Exception (SomeException, fromException, try)
import Control.Monad (unless, void)
import Data.ByteString.Char8 qualified as B8
import Data.ByteString.Lazy qualified as LBS
import Data.IORef
import Data.List (isSuffixOf)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Data.Traversable (for)
import Data.Word (Word32)
import Latti.Engine.Digest (Digest, hashString)
import Latti.Engine.Task
import System.Directory.OsPath (createDirectory, getTemporaryDirectory, removeDirectoryRecursive, setModificationTime)
import Text.Read (readMaybe)
import System.Exit (exitFailure)
import System.File.OsPath qualified as File
import System.OsPath (OsPath, decodeUtf, unsafeEncodeUtf, (</>))
import System.Timeout (timeout)
import TaskModel (modelBased)

-------------------------------------------------------------------------------
-- The toy
-------------------------------------------------------------------------------

-- | The keys name files as the project file writes them, relative to the
-- root and with @/@: text, made a path where an input reads it.
data Key a where
    -- | A file's contents.
    File :: FilePath -> Key (Maybe B8.ByteString)
    -- | A directory's entries.
    Listing :: FilePath -> Key (Maybe [FilePath])
    -- | The package directories the project file names, one a line.
    Project :: Key [FilePath]
    -- | A package: the contents of the one @.pkg@ file of its directory.
    Package :: FilePath -> Key (Either String String)
    -- | Every package of the project, by directory.
    Workspace :: Key (Map FilePath (Either String String))
    -- | A key that needs itself, through 'Loop'.
    Knot :: Key Int
    Loop :: Key Int
    -- | An input that throws.
    Broken :: Key Int
    -- | Two keys of different types under one name.
    ClashInt :: Key Int
    ClashString :: Key String
    -- | Whether the note has an even number of bytes: a value that many
    -- edits of the note leave as it was.
    Parity :: Key Bool
    -- | The parity in words, and a report of it with the file @extra@.
    Verdict :: Key String
    Report :: Key String
    -- | Whether the file @later@ is there.
    Present :: Key Bool
    -- | The size of the note, without a codec, and a kept task over it.
    Unkept :: Key Int
    OnUnkept :: Key Int

-- | How often each input was read.
type Reads = IORef (Map String Int)

tasks :: OsPath -> Reads -> Tasks Key
tasks root readCounts = Tasks{keyName = KeyName . name, keyNamed = named, keyDefinition = definition}
  where
    name :: Key a -> String
    name = \case
        File path -> "file " ++ path
        Listing path -> "listing " ++ path
        Project -> "project"
        Package dir -> "package " ++ dir
        Workspace -> "workspace"
        Knot -> "knot"
        Loop -> "loop"
        Broken -> "broken"
        ClashInt -> "clash"
        ClashString -> "clash"
        Parity -> "parity"
        Verdict -> "verdict"
        Report -> "report"
        Present -> "present"
        Unkept -> "unkept"
        OnUnkept -> "on-unkept"

    -- The key of a name: what 'name' writes, read back.
    named :: KeyName -> Maybe (SomeKey Key)
    named (KeyName text) = case break (== ' ') text of
        ("file", ' ' : path) -> Just (SomeKey (File path))
        ("listing", ' ' : path) -> Just (SomeKey (Listing path))
        ("package", ' ' : dir) -> Just (SomeKey (Package dir))
        ("project", "") -> Just (SomeKey Project)
        ("workspace", "") -> Just (SomeKey Workspace)
        ("knot", "") -> Just (SomeKey Knot)
        ("loop", "") -> Just (SomeKey Loop)
        ("broken", "") -> Just (SomeKey Broken)
        ("clash", "") -> Just (SomeKey ClashInt)
        ("parity", "") -> Just (SomeKey Parity)
        ("verdict", "") -> Just (SomeKey Verdict)
        ("report", "") -> Just (SomeKey Report)
        ("present", "") -> Just (SomeKey Present)
        ("unkept", "") -> Just (SomeKey Unkept)
        ("on-unkept", "") -> Just (SomeKey OnUnkept)
        _ -> Nothing

    definition :: Key a -> Definition Key a
    definition k = case k of
        File path -> Input (reading (counted k) (fileSource (root </> unsafeEncodeUtf path)))
        Listing path -> Input (reading (\entries -> counted k entries >>= traverse (traverse decodeUtf)) (listingSource (root </> unsafeEncodeUtf path)))
        Project -> Kept shown $ compute (need (File "project")) (maybe [] (lines . B8.unpack))
        -- Two rounds: the listing names the file.
        Package dir -> Kept shown $
            needing (need (Listing dir)) $ \case
                Nothing -> done (Left "no such directory")
                Just entries -> case filter (".pkg" `isSuffixOf`) entries of
                    [file] -> compute (need (File (dir ++ "/" ++ file))) (maybe (Left "gone") (Right . B8.unpack))
                    _ -> done (Left "not one package file")
        -- Two rounds: the project names the packages.
        Workspace -> Kept shown $
            needing (need Project) $ \dirs ->
                compute (for dirs (need . Package)) (Map.fromList . zip dirs)
        Knot -> Computed (compute (need Loop) (+ 1))
        Loop -> Computed (compute (need Knot) (+ 1))
        Broken -> Input (valueSource digested (counted k () >> ioError (userError "broken on purpose")))
        ClashInt -> Input (valueSource digested (return 1))
        ClashString -> Input (valueSource digested (return "one"))
        Parity -> Kept shown $ compute (need (File "note")) (even . maybe 0 B8.length)
        Verdict -> Kept shown $ compute (need Parity) (\isEven -> if isEven then "even" else "odd")
        Report -> Kept shown $
            compute ((,) <$> need Verdict <*> need (File "extra")) (\(verdict, extra) -> verdict ++ maybe "" ((' ' :) . B8.unpack) extra)
        Present -> Kept shown $ compute (need (File "later")) isJust
        Unkept -> Computed $ compute (need (File "note")) (maybe 0 B8.length)
        OnUnkept -> Kept shown $ compute (need Unkept) (+ 1)

    -- Count a read of the input's value, and hand the value on.
    counted :: Key a -> x -> IO x
    counted k x = x <$ atomicModifyIORef' readCounts (\m -> (Map.insertWith (+) (name k) 1 m, ()))

    digested :: Show x => x -> Digest
    digested = hashString . show

-- | A value kept as what 'show' writes of it.
shown :: (Show a, Read a) => Codec a
shown = Codec{encode = B8.pack . show, decode = readMaybe . B8.unpack}

-------------------------------------------------------------------------------
-- The cases
-------------------------------------------------------------------------------

main :: IO ()
main = do
    tmp <- getTemporaryDirectory
    let root = tmp </> unsafeEncodeUtf "latti-engine-task-test"
        file path = File.writeFile' (root </> unsafeEncodeUtf path) . B8.pack
    _ <- try (removeDirectoryRecursive root) :: IO (Either IOError ())
    createDirectory root
    file "project" "one\ntwo\nmissing\n"
    createDirectory (root </> unsafeEncodeUtf "one")
    file "one/one.pkg" "the first"
    createDirectory (root </> unsafeEncodeUtf "two")
    file "two/a.pkg" "a"
    file "two/b.pkg" "b"
    file "note" "four"
    file "extra" "x"
    results <- sequence [values root, shared root, failures root, cancelled, kept root, forgotten root, onDisk root, modelBased]
    removeDirectoryRecursive root
    let failed = length (filter not results)
    unless (failed == 0) $ do
        putStrLn (show failed ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

checkAll :: String -> [(String, Bool)] -> IO Bool
checkAll label cs =
    and <$> for cs (\(what, ok) -> ok <$ unless ok (putStrLn ("FAIL: " ++ label ++ ": " ++ what)))

-- | The workspace, what its task needs before it runs, and what each
-- task fetched, round by round.
values :: OsPath -> IO Bool
values root = do
    readCounts <- newIORef Map.empty
    let ts = tasks root readCounts
    session <- newSession ts
    workspace <- fetch session Workspace
    absent <- fetch session (File "nowhere")
    rounds <- fetched session
    let names = map KeyName
    checkAll
        "values"
        [
            ( "the workspace"
            , workspace
                == Map.fromList
                    [ ("one", Right "the first")
                    , ("two", Left "not one package file")
                    , ("missing", Left "no such directory")
                    ]
            )
        , ("a file that is not there", absent == Nothing)
        , ("needs, without running", needed ts ((,) <$> need Project <*> need (Package "one")) == names ["project", "package one"])
        , ("the workspace's rounds", Map.lookup (KeyName "workspace") rounds == Just [names ["project"], names ["package one", "package two", "package missing"]])
        , ("a package's rounds", Map.lookup (KeyName "package one") rounds == Just [names ["listing one"], names ["file one/one.pkg"]])
        , ("a package that stops at its first round", Map.lookup (KeyName "package two") rounds == Just [names ["listing two"]])
        , ("an input has no rounds", Map.notMember (KeyName "file project") rounds)
        ]

-- | A key is computed once in a session, whoever asks and however many
-- at once.
shared :: OsPath -> IO Bool
shared root = do
    readCounts <- newIORef Map.empty
    session <- newSession (tasks root readCounts)
    (a, b) <- concurrently (fetch session Workspace) (fetch session (Package "one"))
    again <- fetch session Workspace
    counts <- readIORef readCounts
    checkAll
        "shared"
        [ ("one value", a == again && Map.lookup "one" a == Just b)
        , ("every input read once: " ++ show counts, all (== 1) (Map.elems counts))
        , ("the inputs read", Map.keys counts == ["file one/one.pkg", "file project", "listing missing", "listing one", "listing two"])
        ]

-- | What goes wrong is said, to everyone who asked.
failures :: OsPath -> IO Bool
failures root = do
    readCounts <- newIORef Map.empty
    session <- newSession (tasks root readCounts)
    cycle' <- try (fetch session Knot)
    broken1 <- try (fetch session Broken) :: IO (Either IOError Int)
    broken2 <- try (fetch session Broken) :: IO (Either IOError Int)
    counts <- readIORef readCounts
    one <- fetch session ClashInt
    clash <- try (fetch session ClashString)
    checkAll
        "failures"
        [ ("a cycle, closed", case cycle' of Left (TaskCycle ks) -> map show ks == ["knot", "loop", "knot"]; _ -> False)
        , ("an input's exception", either (const True) (const False) broken1)
        , ("the same to a later demand, without reading again", either (const True) (const False) broken2 && Map.lookup "broken" counts == Just 1)
        , ("a name clash", one == 1 && case clash of Left (KeyNameClash k) -> show k == "clash"; _ -> False)
        ]

-- | Where an input is held: while it is digested, which is while its key
-- is claimed, or while its value is read, which is the action a result
-- runs once. The two are the places a session remembers an outcome.
data Stage = Digesting | Reading
    deriving (Show)

-- | The keys of 'cancelled', at a stage.
data Sibling a where
    -- | An input that throws once 'Held' is under way.
    Failing :: Stage -> Sibling Int
    -- | An input that says it is under way and waits to be released.
    Held :: Stage -> Sibling Int
    -- | The task that needs both, in one round.
    Pair :: Stage -> Sibling (Int, Int)

-- | What orders the inputs of 'cancelled', so that the case does not
-- depend on how long anything takes.
data Gates = Gates
    { underWay :: MVar ()
    -- ^ Filled by 'Held' when it starts.
    , failNow :: MVar ()
    -- ^ 'Failing' throws when this is filled.
    , release :: MVar ()
    -- ^ 'Held' returns when this is filled.
    }

siblings :: Gates -> Tasks Sibling
siblings Gates{underWay, failNow, release} = Tasks{keyName = KeyName . name, keyNamed = const Nothing, keyDefinition = definition}
  where
    name :: Sibling a -> String
    name = \case
        Failing stage -> "failing " ++ show stage
        Held stage -> "held " ++ show stage
        Pair stage -> "pair " ++ show stage

    definition :: Sibling a -> Definition Sibling a
    definition = \case
        Failing _ -> Input (valueSource digested (readMVar failNow >> ioError (userError "failing on purpose")))
        Held Digesting -> Input (valueSource digested held)
        Held Reading -> Input (source (\_ -> return (hashString "held", held)))
        Pair stage -> Computed (compute ((,) <$> need (Failing stage) <*> need (Held stage)) id)

    held :: IO Int
    held = do
        void (tryPutMVar underWay ())
        readMVar release
        return 1

    digested :: Int -> Digest
    digested = hashString . show

-- | A need cancelled because its sibling failed was not brought up to
-- date, so it has no outcome: the task throws what the sibling threw, and
-- the need has its value for whoever asks next. Twice at each stage: the
-- next demand comes after the failure, or it is another chain's, waiting
-- for the need while the first chain is cancelled on it.
cancelled :: IO Bool
cancelled = do
    outcomes <- timeout 20000000 $ for [(stage, waiting) | stage <- [Digesting, Reading], waiting <- [False, True]] $ \(stage, waiting) -> do
        gates <- Gates <$> newEmptyMVar <*> newEmptyMVar <*> newEmptyMVar
        session <- newSession (siblings gates)
        first <- async (try (fetch session (Pair stage)))
        readMVar (underWay gates)
        -- The other chain cannot say that it waits, so it is given the
        -- time to. Too little time and it claims the key itself, which is
        -- the first variant again.
        other <-
            if waiting
                then Just <$> async (try (fetch session (Held stage))) <* threadDelay 100000
                else return Nothing
        putMVar (failNow gates) ()
        pair <- wait first
        putMVar (release gates) ()
        again <- maybe (try (fetch session (Held stage))) wait other :: IO (Either SomeException Int)
        let label = show stage ++ (if waiting then ", to a chain that waited" else ", to a later demand")
        return
            [ ("the task throws what the sibling threw (" ++ label ++ "): " ++ either show show pair, failedOnPurpose pair)
            , ("the cancelled need has its value (" ++ label ++ "): " ++ either show show again, either (const False) (== 1) again)
            ]
    case outcomes of
        Nothing -> False <$ putStrLn "FAIL: cancelled: a demand of the cancelled need never returned"
        Just cs -> checkAll "cancelled" (concat cs)
  where
    failedOnPurpose :: Either SomeException (Int, Int) -> Bool
    failedOnPurpose = either (maybe False (const True) . (fromException :: SomeException -> Maybe IOError)) (const False)

-- | What a session keeps for the next. The world is edited between
-- sessions, and each starts from the database of the one before.
kept :: OsPath -> IO Bool
kept root = do
    let file path = File.writeFile' (root </> unsafeEncodeUtf path) . B8.pack
        names = Set.fromList . map KeyName
        -- Long past, and even, for a file system that keeps two seconds.
        wholeSecond = posixSecondsToUTCTime 1700000000
        -- A session over the database of the one before: what it
        -- computed, what it read back, and which inputs it read.
        session :: TaskDatabase -> (Session Key -> IO r) -> IO (r, Set.Set KeyName, Set.Set KeyName, Map String Int, TaskDatabase)
        session before fetches = do
            readCounts <- newIORef Map.empty
            s <- resumeSession (tasks root readCounts) (deserialise (serialise before))
            results <- fetches s
            (,,,,) results <$> computed s <*> restored s <*> readIORef readCounts <*> sessionDatabase s
        roots s = (,,) <$> fetch s Workspace <*> fetch s Report <*> fetch s Present
        kinds = ["package missing", "package one", "package two", "parity", "present", "project", "report", "verdict", "workspace"]

    -- From nothing: every task is computed.
    (first, computed1, restored1, _, db1) <- session emptyTaskDatabase roots

    -- An unchanged world: nothing is computed, nothing is read, and the
    -- one value read back of each demand is the one the caller asked for.
    (again, computed2, restored2, reads2, db2) <- session db1 roots

    -- A task without a codec, and a kept task that needs it.
    (_, _, _, _, db2a) <- session db2 (\s -> fetch s OnUnkept)
    (onUnkept, computed2b, _, _, db2b) <- session db2a (\s -> fetch s OnUnkept)

    -- An edit to one package's file: that package and the workspace.
    file "one/one.pkg" "the first, edited"
    ((workspace3, _, _), computed3, restored3, _, db3) <- session db2b roots

    -- The note with other bytes and the same parity: the parity is
    -- computed, has the value it had, and its dependents stand. The
    -- note is given a modification time of a whole second, to be given
    -- again before the last session.
    file "note" "FOUR"
    setModificationTime (root </> unsafeEncodeUtf "note") wholeSecond
    ((_, report4, _), computed4, _, _, db4) <- session db3 roots

    -- A file and a directory that were looked for and not found.
    file "later" ""
    createDirectory (root </> unsafeEncodeUtf "missing")
    file "missing/found.pkg" "the third"
    ((workspace5, _, present5), computed5, _, _, db5) <- session db4 roots

    -- Other bytes in the note under the stamp it had, its size and its
    -- modification time. A session that read the file to digest it would
    -- compute the parity again, as the one before last did; one that
    -- digests it from its stamp computes nothing.
    --
    -- The time put back is one the test chose, not one it read: a
    -- modification time read with nanoseconds does not survive being set
    -- again where @directory@ sets it with @utimes@, which keeps
    -- microseconds. A whole second survives every way of setting it.
    file "note" "five"
    setModificationTime (root </> unsafeEncodeUtf "note") wholeSecond
    ((_, report6, _), computed6, _, reads6, _) <- session db5 roots

    checkAll
        "kept"
        [ ("from nothing, every task is computed: " ++ show computed1, computed1 == names kinds && Set.null restored1)
        , ("unchanged, the same values", again == first)
        , ("unchanged, no task is computed: " ++ show computed2, Set.null computed2)
        , ("unchanged, no input is read: " ++ show reads2, Map.null reads2)
        , ("unchanged, only what the caller asked for is read back: " ++ show restored2, restored2 == names ["present", "report", "workspace"])
        , ("without a codec, computed in every session, with what needs it: " ++ show computed2b, onUnkept == 5 && computed2b == names ["on-unkept", "unkept"])
        , ("an edit reaches its package and the workspace, and no other: " ++ show computed3, computed3 == names ["package one", "workspace"])
        , ("the edited value", Map.lookup "one" workspace3 == Just (Right "the first, edited"))
        , ("what the workspace computes with is read back: " ++ show restored3, restored3 == names ["package missing", "package two", "present", "project", "report"])
        , ("the same value stops the rebuild: " ++ show computed4, computed4 == names ["parity"] && report4 == "even x")
        , ("a file and a directory that appear are seen: " ++ show computed5, computed5 == names ["package missing", "present", "workspace"])
        , ("their values", present5 && Map.lookup "missing" workspace5 == Just (Right "the third"))
        , ("a file whose stamp stands is not read: " ++ show (computed6, reads6), Set.null computed6 && Map.null reads6 && report6 == "even x")
        ]

-- | What a session no longer keeps: a task that every task which needed
-- it has been computed again without, with what only it needed and the
-- file digests of its inputs. A session that reaches part of the keys
-- leaves the rest as they were.
forgotten :: OsPath -> IO Bool
forgotten above = do
    let root = above </> unsafeEncodeUtf "forgotten"
        file path = File.writeFile' (root </> unsafeEncodeUtf path) . B8.pack
        names = Set.fromList . map KeyName
        session ts before fetches = do
            s <- resumeSession ts (deserialise (serialise before))
            _ <- fetches s
            (,) <$> computed s <*> sessionDatabase s
    createDirectory root
    createDirectory (root </> unsafeEncodeUtf "one")
    createDirectory (root </> unsafeEncodeUtf "two")
    file "project" "one\ntwo\n"
    file "one/one.pkg" "the first"
    file "two/two.pkg" "the second"
    file "note" "four"
    file "extra" "x"
    readCounts <- newIORef Map.empty
    let ts = tasks root readCounts
        everything s = fetch s Workspace >> fetch s Report >> fetch s Present
    (_, db1) <- session ts emptyTaskDatabase everything

    -- The project loses a package, and the session reaches the workspace
    -- alone: the package's task and its file go, and the report, which
    -- the session did not ask for, stays with all it needs.
    file "project" "one\n"
    (computed2, db2) <- session ts db1 (\s -> fetch s Workspace)
    (computed3, db3) <- session ts db2 everything

    -- A key space that no longer reads a name.
    let narrower = ts{keyNamed = \name -> if name == KeyName "present" then Nothing else keyNamed ts name}
    (_, db4) <- session narrower db3 (\s -> fetch s Workspace)

    let keys1 = taskDatabaseKeys db1
        keys2 = taskDatabaseKeys db2
        gone = names ["package two", "file two/two.pkg"]
        rest = names ["report", "verdict", "parity", "present", "file note", "file extra", "package one", "file one/one.pkg", "project", "workspace"]
    checkAll
        "forgotten"
        [ ("the first session keeps every task and the files of its inputs: " ++ show (Set.toList keys1), (gone <> rest) `Set.isSubsetOf` keys1)
        , ("only the project and the workspace are computed again: " ++ show (Set.toList computed2), computed2 == names ["project", "workspace"])
        , ("the package that left is gone, with its file: " ++ show (Set.toList keys2), Set.null (gone `Set.intersection` keys2))
        , ("its file's name is nowhere in what is written", not (B8.pack "two.pkg" `B8.isInfixOf` LBS.toStrict (serialise db2)) && B8.pack "one.pkg" `B8.isInfixOf` LBS.toStrict (serialise db2))
        , ("what the session did not reach stays: " ++ show (Set.toList keys2), rest `Set.isSubsetOf` keys2)
        , ("and the session after computes nothing: " ++ show (Set.toList computed3), Set.null computed3)
        , ("a session that changes nothing keeps the database it had", db3 == db2)
        , ("a name the key space does not read is dropped: " ++ show (Set.toList (taskDatabaseKeys db4)), KeyName "present" `Set.notMember` taskDatabaseKeys db4 && KeyName "report" `Set.member` taskDatabaseKeys db4)
        ]

-- | The database as a file.
onDisk :: OsPath -> IO Bool
onDisk root = do
    readCounts <- newIORef Map.empty
    session <- newSession (tasks root readCounts)
    _ <- fetch session Workspace
    db <- sessionDatabase session
    let path = root </> unsafeEncodeUtf "database"
    missing <- loadTaskDatabase path
    saveTaskDatabase path db
    back <- loadTaskDatabase path
    -- Over the file that is there.
    saveTaskDatabase path emptyTaskDatabase
    over <- loadTaskDatabase path
    File.writeFile' path (B8.pack "not a database")
    garbage <- loadTaskDatabase path
    File.writeFile path (serialise (0 :: Word32, db))
    otherFormat <- loadTaskDatabase path
    checkAll
        "on disk"
        [ ("the session kept something", db /= emptyTaskDatabase)
        , ("no file is an empty database", missing == Right emptyTaskDatabase)
        , ("what is written is read back", back == Right db)
        , ("written over the file that is there", over == Right emptyTaskDatabase)
        , ("a file that is no database is refused", either (const True) (const False) garbage)
        , ("a database of another format is refused: " ++ either id (const "read") otherFormat, either (const True) (const False) otherFormat)
        ]
