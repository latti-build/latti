{-# LANGUAGE LambdaCase #-}

-- | Tests for the engine, over a toy graph of actions on text files.
--
-- The properties: a first build runs everything and a second runs
-- nothing, with the database saved and reloaded in between; an edit
-- reruns exactly the dependents; early cutoff stops at an action whose
-- output did not change; an edge file adds inputs; two demands of one key
-- share one run; a failure skips its dependents and nothing else, and is
-- not recorded; without keep-going, a failure stops actions that have not
-- started, and with it they run; a discovered input reruns its action; a
-- deleted output is
-- rebuilt; an order-only input is awaited but not traced; the dry run
-- says what the build would do; and a changed command reruns its action
-- and nothing whose inputs it left alone. Then the graph's refusals, and
-- the engine's path type.
--
-- The toy's paths are 'OsPath's, as the engine's are, and its files hold
-- ASCII text, an edge file's paths among it.
module Main (main) where

import Control.Concurrent.MVar
import Control.Exception (throwIO, try)
import Codec.Serialise (deserialise, serialise)
import Control.Monad (unless)
import Data.ByteString.Char8 qualified as B8
import Data.Char (toUpper)
import Data.IORef
import Data.List (isInfixOf)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Time (UTCTime (..), fromGregorian)
import Latti.Engine
import System.Directory.OsPath (createDirectory, doesFileExist, getTemporaryDirectory, removeDirectoryRecursive, removeFile, setModificationTime)
import System.Exit (exitFailure)
import System.File.OsPath qualified as File
import System.OsPath (OsPath, decodeUtf, encodeUtf, normalise, unsafeEncodeUtf, (</>))

-------------------------------------------------------------------------------
-- The toy
-------------------------------------------------------------------------------

-- | An action over text files. Everything is a path under the test
-- directory; the engine sees the paths the rules hand it.
data Toy = Toy
    { toyKey :: String
    , toyInputs :: [OsPath]
    , toyOrderOnly :: [OsPath]
    , toyOutputs :: [OsPath]
    , toyEdges :: Maybe OsPath
    , toyOp :: Op
    }

-- | A name in the test directory, or in no directory at all.
name :: String -> OsPath
name = unsafeEncodeUtf

readText :: OsPath -> IO String
readText = fmap B8.unpack . File.readFile'

writeText :: OsPath -> String -> IO ()
writeText path = File.writeFile' path . B8.pack

-- | An edge file: the paths it names, one a line.
readEdges :: OsPath -> IO [OsPath]
readEdges file = mapM encodeUtf . lines =<< readText file

writeEdges :: OsPath -> [OsPath] -> IO ()
writeEdges file paths = writeText file . unlines =<< mapM decodeUtf paths

data Op
    = -- | Concatenate the inputs, static then added, into the first output.
      Concat
    | -- | Upper-case the first input into the first output: an action whose
      -- output does not change when its input changes case.
      Upper
    | -- | Concat, plus the contents of this undeclared file, which the
      -- action then reports as discovered.
      ConcatWith OsPath
    | -- | Throw.
      Fail
    | -- | Wait until @bad@ has failed, then concat: an action already
      -- running when a failure stops the build.
      Gate
    deriving (Show)

-- | A log of what ran, in order, and how often.
-- The gate is opened when @bad@ is reported failed.
data Runs = Runs {runOrder :: IORef [String], runCounts :: IORef (Map String Int), runGate :: MVar ()}

rules :: Runs -> Rules String Toy
rules Runs{runOrder, runCounts, runGate} =
    Rules
        { ruleKey = toyKey
        , ruleCommand = hashString . show . toyOp
        , ruleInputs = map fromOsPath . toyInputs
        , ruleOrderOnly = map fromOsPath . toyOrderOnly
        , ruleOutputs = map fromOsPath . toyOutputs
        , ruleDiscovery = fmap fromOsPath . toyEdges
        , ruleReadEdges = \t -> maybe (return []) (fmap (map fromOsPath) . readEdges) (toyEdges t)
        , ruleRun = run
        , ruleDiscovered = \t -> return $ case toyOp t of
            ConcatWith extra -> [fromOsPath extra]
            _ -> []
        }
  where
    -- Actions run on several threads at once, so the log is updated
    -- atomically. Reads are strict: a lazy handle left open on an output
    -- makes the next write to it fail with "resource busy".
    run t = do
        atomicModifyIORef' runOrder (\ks -> (toyKey t : ks, ()))
        atomicModifyIORef' runCounts (\m -> (Map.insertWith (+) (toyKey t) 1 m, ()))
        added <- maybe (return []) readEdges (toyEdges t)
        let write text = mapM_ (\out -> writeText out text) (take 1 (toyOutputs t))
        case toyOp t of
            Concat -> write . concat =<< mapM readText (toyInputs t ++ added)
            Upper -> write . map toUpper . concat =<< mapM readText (take 1 (toyInputs t))
            ConcatWith extra -> write . concat =<< mapM readText (toyInputs t ++ added ++ [extra])
            Fail -> throwIO (userError ("action " ++ toyKey t ++ " fails on purpose"))
            Gate -> do
                readMVar runGate
                write . concat =<< mapM readText (toyInputs t)

-- | The graph: sources a, b, c, list and hidden; actions on them.
--
-- > cat  = a ++ b                  up    = upper a       both = up.txt
-- > edges = list (an edge file)    dyn   = a ++ what list names
-- > th   = a ++ hidden (discovered)  ord = a, after cat
-- > sem  = b;  s1 = sem.txt;  s2 = sem.txt
-- > bad fails;  after-bad = bad.txt
-- > gate = c, once bad failed;  after-gate = gate.txt
toys :: OsPath -> [Toy]
toys dir =
    [ plain "cat" [f "a.txt", f "b.txt"] (f "cat.txt") Concat
    , plain "up" [f "a.txt"] (f "up.txt") Upper
    , plain "both" [f "up.txt"] (f "both.txt") Concat
    , plain "edges" [f "list.txt"] (f "edges.txt") Concat
    , (plain "dyn" [f "a.txt"] (f "dyn.txt") Concat){toyEdges = Just (f "edges.txt")}
    , plain "th" [f "a.txt"] (f "th.txt") (ConcatWith (f "hidden.txt"))
    , (plain "ord" [f "a.txt"] (f "ord.txt") Concat){toyOrderOnly = [f "cat.txt"]}
    , plain "sem" [f "b.txt"] (f "sem.txt") Concat
    , plain "s1" [f "sem.txt"] (f "s1.txt") Concat
    , plain "s2" [f "sem.txt"] (f "s2.txt") Concat
    , plain "bad" [f "a.txt"] (f "bad.txt") Fail
    , plain "after-bad" [f "bad.txt"] (f "after-bad.txt") Concat
    , plain "no-source" [f "missing.txt"] (f "no-source.txt") Concat
    , plain "gate" [f "c.txt"] (f "gate.txt") Gate
    , plain "after-gate" [f "gate.txt"] (f "after-gate.txt") Concat
    ]
  where
    f = (dir </>) . name
    plain k ins out op = Toy k ins [] [out] Nothing op

good :: [String]
good = ["cat", "both", "dyn", "th", "ord", "s1", "s2"]

-------------------------------------------------------------------------------
-- Running
-------------------------------------------------------------------------------

data World = World
    { wDir :: OsPath
    , wRules :: Rules String Toy
    , wGraph :: Graph String Toy
    , wRuns :: Runs
    , wEvents :: IORef [Event String]
    }

-- | Build the targets with the database on disk, as latti would: load, build,
-- save. Returns the outcomes and the keys that ran, in order.
buildWorld :: World -> [String] -> IO (Result String, [String])
buildWorld = buildWorldWith True

buildWorldWith :: Bool -> World -> [String] -> IO (Result String, [String])
buildWorldWith keepGoing World{wDir, wRules, wGraph, wRuns, wEvents} targets = do
    writeIORef (runOrder wRuns) []
    writeIORef wEvents []
    -- The gate opens on bad's failure in this build, not an earlier one.
    _ <- tryTakeMVar (runGate wRuns)
    db <- either (\e -> fail ("database: " ++ e)) return =<< loadDatabase (wDir </> name "db")
    let event e = do
            atomicModifyIORef' wEvents (\es -> (e : es, ()))
            case e of
                Finished "bad" (Failed _) -> () <$ tryPutMVar (runGate wRuns) ()
                _ -> return ()
        config = Config{configJobs = 4, configKeepGoing = keepGoing, configEvent = event}
    (result, db') <- build config wRules wGraph db targets
    saveDatabase (wDir </> name "db") db'
    ran <- reverse <$> readIORef (runOrder wRuns)
    return (result, ran)

checkWorld :: World -> [String] -> IO (Map String (Status String))
checkWorld w targets = fst <$> checkWorldDatabase w targets

-- | The dry run with the database it returns, and the one it was given.
checkWorldDatabase :: World -> [String] -> IO (Map String (Status String), (Database String, Database String))
checkWorldDatabase World{wDir, wRules, wGraph} targets = do
    db <- either (\e -> fail ("database: " ++ e)) return =<< loadDatabase (wDir </> name "db")
    (statuses, db') <- check wRules wGraph db targets
    return (statuses, (db, db'))

reasonsOf :: World -> IO (Map String Reason)
reasonsOf World{wEvents} = do
    events <- readIORef wEvents
    return (Map.fromList [(k, r) | Started k r <- events])

countOf :: World -> String -> IO Int
countOf World{wRuns} k = Map.findWithDefault 0 k <$> readIORef (runCounts wRuns)

isFresh, isRebuilt :: Outcome k -> Bool
isFresh Fresh = True
isFresh _ = False
isRebuilt Rebuilt = True
isRebuilt _ = False

outcomeIs :: Result String -> String -> (Outcome String -> Bool) -> Bool
outcomeIs result k p = maybe False p (Map.lookup k result)

-------------------------------------------------------------------------------
-- The cases
-------------------------------------------------------------------------------

main :: IO ()
main = do
    tmp <- getTemporaryDirectory
    let dir = tmp </> name "latti-engine-test"
    _ <- try (removeDirectoryRecursive dir) :: IO (Either IOError ())
    createDirectory dir
    mapM_ (\(file, text) -> writeText (dir </> name file) text) sources
    runs <- Runs <$> newIORef [] <*> newIORef Map.empty <*> newEmptyMVar
    events <- newIORef []
    let r = rules runs
    g <- either (\e -> fail ("graph: " ++ show e)) return (graph r (toys dir))
    let world = World dir r g runs events
    results <- sequence (map ($ world) cases ++ [graphRefusals, pathsRoundTrip, stampedOnce (dir </> name "stamped.txt")])
    removeDirectoryRecursive dir
    let failures = length (filter not results)
    unless (failures == 0) $ do
        putStrLn (show failures ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")
  where
    sources =
        [ ("a.txt", "hello ")
        , ("b.txt", "world")
        , ("c.txt", "!")
        , ("list.txt", "") -- filled in by the first case: it names b.txt by its full path
        , ("hidden.txt", "(hidden)")
        ]

check' :: String -> Bool -> IO Bool
check' label ok = do
    unless ok (putStrLn ("FAIL: " ++ label))
    pure ok

checkAll :: String -> [(String, Bool)] -> IO Bool
checkAll label cs = and <$> mapM (\(what, ok) -> check' (label ++ ": " ++ what) ok) cs

cases :: [World -> IO Bool]
cases =
    [ firstBuild
    , secondBuildIsFresh
    , touchedSourceRefreshed
    , editReachesDependents
    , earlyCutoff
    , discoveredInput
    , edgeFileAddsInputs
    , failureSkipsDependents
    , failureStopsTheBuild
    , deletedOutput
    , missingSource
    , dryRun
    , commandChanged
    ]

-- | Everything runs once; dependencies run before dependents, including
-- the order-only one; two demands of sem share one run.
firstBuild :: World -> IO Bool
firstBuild w@World{wDir} = do
    writeEdges (wDir </> name "list.txt") [wDir </> name "b.txt"]
    (result, ran) <- buildWorld w good
    counts <- mapM (countOf w) ["cat", "up", "both", "edges", "dyn", "th", "ord", "sem", "s1", "s2"]
    cat <- readText (wDir </> name "cat.txt")
    dyn <- readText (wDir </> name "dyn.txt")
    th <- readText (wDir </> name "th.txt")
    let before x y = case (lookup x (zip ran [0 :: Int ..]), lookup y (zip ran [0 ..])) of
            (Just i, Just j) -> i < j
            _ -> False
    checkAll
        "first build"
        [ ("every good key rebuilt", all (\k -> outcomeIs result k isRebuilt) good)
        , ("every action ran once, counts " ++ show counts, all (== 1) counts)
        , ("ten actions ran", length ran == 10)
        , ("cat before ord (order-only)", before "cat" "ord")
        , ("up before both", before "up" "both")
        , ("edges before dyn", before "edges" "dyn")
        , ("cat.txt", cat == "hello world")
        , ("dyn.txt has the edge's input", dyn == "hello world")
        , ("th.txt has the hidden input", th == "hello (hidden)")
        ]

-- | The database came back from disk and nothing runs.
secondBuildIsFresh :: World -> IO Bool
secondBuildIsFresh w = do
    (result, ran) <- buildWorld w good
    checkAll
        "second build"
        [ ("nothing ran", null ran)
        , ("every good key fresh", all (\k -> outcomeIs result k isFresh) good)
        , ("sem fresh too", outcomeIs result "sem" isFresh)
        ]

-- | a is written again with the same bytes: the dry run finds everything
-- current, and the database it returns has a's new stamp, so that a build
-- that runs nothing can keep it without hashing a again.
touchedSourceRefreshed :: World -> IO Bool
touchedSourceRefreshed w@World{wDir} = do
    let a = wDir </> name "a.txt"
    setModificationTime a (UTCTime (fromGregorian 2001 1 1) 0)
    (statuses, (before, after)) <- checkWorldDatabase w good
    let stampIn db = fst <$> Map.lookup (fromOsPath a) (databaseFiles db)
    checkAll
        "touched source"
        [ ("every good key current", all (\k -> Map.lookup k statuses == Just Current) good)
        , ("a's stamp refreshed", stampIn before /= stampIn after && isJust (stampIn after))
        ]

-- | b changes: cat, dyn (b is an edge), sem and its dependents rerun; the
-- rest, among them ord with its order-only input on cat, do not.
editReachesDependents :: World -> IO Bool
editReachesDependents w@World{wDir} = do
    statuses <- do
        writeText (wDir </> name "b.txt") "there"
        checkWorld w good
    (result, ran) <- buildWorld w good
    reasons <- reasonsOf w
    checkAll
        "edit b"
        [ ("dry run: cat stale on b", Map.lookup "cat" statuses == Just (Stale (InputChanged (fromOsPath (wDir </> name "b.txt")))))
        , ("dry run: dyn stale on b, through the edge file", Map.lookup "dyn" statuses == Just (Stale (InputChanged (fromOsPath (wDir </> name "b.txt")))))
        , ("dry run: s1 downstream of sem", Map.lookup "s1" statuses == Just (Downstream "sem"))
        , ("dry run: both current", Map.lookup "both" statuses == Just Current)
        , ("ran exactly cat dyn sem s1 s2, ran " ++ show ran, Map.fromList (zip ran (repeat ())) == Map.fromList (zip ["cat", "dyn", "sem", "s1", "s2"] (repeat ())))
        , ("ord fresh", outcomeIs result "ord" isFresh)
        , ("th fresh", outcomeIs result "th" isFresh)
        , ("reason for cat", Map.lookup "cat" reasons == Just (InputChanged (fromOsPath (wDir </> name "b.txt"))))
        ]

-- | a changes case only: up reruns and writes the same bytes, so both does
-- not run; the others that read a do.
earlyCutoff :: World -> IO Bool
earlyCutoff w@World{wDir} = do
    writeText (wDir </> name "a.txt") "HELLO "
    (result, ran) <- buildWorld w good
    checkAll
        "early cutoff"
        [ ("up ran", "up" `elem` ran)
        , ("both did not, ran " ++ show ran, "both" `notElem` ran && outcomeIs result "both" isFresh)
        , ("cat ran", "cat" `elem` ran)
        , ("sem did not", "sem" `notElem` ran)
        ]

-- | hidden changes: only th, which discovered it, reruns.
discoveredInput :: World -> IO Bool
discoveredInput w@World{wDir} = do
    writeText (wDir </> name "hidden.txt") "(seen)"
    (_, ran) <- buildWorld w good
    reasons <- reasonsOf w
    th <- readText (wDir </> name "th.txt")
    checkAll
        "discovered input"
        [ ("only th ran", ran == ["th"])
        , ("for the discovered file", Map.lookup "th" reasons == Just (DiscoveredChanged (fromOsPath (wDir </> name "hidden.txt"))))
        , ("th.txt updated", th == "HELLO (seen)")
        ]

-- | The edge file changes to name c: edges and dyn rerun, c is now dyn's
-- input and b no longer is.
edgeFileAddsInputs :: World -> IO Bool
edgeFileAddsInputs w@World{wDir} = do
    writeEdges (wDir </> name "list.txt") [wDir </> name "c.txt"]
    (_, ran1) <- buildWorld w good
    dyn1 <- readText (wDir </> name "dyn.txt")
    writeText (wDir </> name "c.txt") "?"
    (result2, ran2) <- buildWorld w good
    writeText (wDir </> name "b.txt") "again"
    (result3, ran3) <- buildWorld w good
    checkAll
        "edge file"
        [ ("edges and dyn reran", Map.fromList (zip ran1 (repeat ())) == Map.fromList [("edges", ()), ("dyn", ())])
        , ("dyn reads c now", dyn1 == "HELLO !")
        , ("c changed: only dyn, " ++ show (Map.lookup "dyn" result2), ran2 == ["dyn"] && outcomeIs result2 "dyn" isRebuilt)
        , ("b changed: dyn fresh, ran " ++ show ran3, outcomeIs result3 "dyn" isFresh && "dyn" `notElem` ran3)
        ]

-- | bad fails: after-bad is skipped for it, cat still builds, and bad has
-- no trace, so it runs again next time.
failureSkipsDependents :: World -> IO Bool
failureSkipsDependents w = do
    (result1, _) <- buildWorld w ["after-bad", "cat"]
    n1 <- countOf w "bad"
    (result2, _) <- buildWorld w ["after-bad"]
    n2 <- countOf w "bad"
    let failedWith k p = case Map.lookup k result1 of
            Just (Failed f) -> p f
            _ -> False
    checkAll
        "failure"
        [ ("bad failed with its exception", failedWith "bad" (\case ActionFailed e -> "on purpose" `isInfixOf` show e; _ -> False))
        , ("after-bad skipped for bad", failedWith "after-bad" (\case Upstream "bad" -> True; _ -> False))
        , ("cat fresh", outcomeIs result1 "cat" isFresh)
        , ("bad ran again", n2 == n1 + 1 && maybe False (\case Failed _ -> True; _ -> False) (Map.lookup "bad" result2))
        ]

-- | Without keep-going, bad's failure stops after-gate, which could only
-- start after it: gate waits for the failure. gate, if it started first,
-- finishes. With keep-going, after-gate runs, and bad still fails.
failureStopsTheBuild :: World -> IO Bool
failureStopsTheBuild w = do
    (result1, ran1) <- buildWorldWith False w ["bad", "after-gate"]
    (result2, ran2) <- buildWorldWith True w ["bad", "after-gate"]
    let failedWith result k p = case Map.lookup k result of
            Just (Failed f) -> p f
            _ -> False
        isStopped = \case Stopped -> True; _ -> False
    checkAll
        "keep-going"
        [ ("stopped: after-gate stopped", failedWith result1 "after-gate" isStopped)
        , ("stopped: after-gate did not run, ran " ++ show ran1, "after-gate" `notElem` ran1)
        , ("stopped: gate finished or never started", if "gate" `elem` ran1 then outcomeIs result1 "gate" isRebuilt else failedWith result1 "gate" isStopped)
        , ("keep going: after-gate rebuilt, ran " ++ show ran2, outcomeIs result2 "after-gate" isRebuilt && "after-gate" `elem` ran2)
        , ("keep going: bad failed", failedWith result2 "bad" (\case ActionFailed _ -> True; _ -> False))
        ]

-- | up.txt is deleted: up reruns for the missing output, both stays fresh.
deletedOutput :: World -> IO Bool
deletedOutput w@World{wDir} = do
    removeFile (wDir </> name "up.txt")
    (result, ran) <- buildWorld w good
    reasons <- reasonsOf w
    exists <- doesFileExist (wDir </> name "up.txt")
    checkAll
        "deleted output"
        [ ("only up ran, ran " ++ show ran, ran == ["up"])
        , ("for the missing output", Map.lookup "up" reasons == Just (OutputMissing (fromOsPath (wDir </> name "up.txt"))))
        , ("up.txt is back", exists)
        , ("both fresh", outcomeIs result "both" isFresh)
        ]

-- | A source that does not exist fails the action that reads it.
missingSource :: World -> IO Bool
missingSource w@World{wDir} = do
    statuses <- checkWorld w ["no-source"]
    (result, ran) <- buildWorld w ["no-source"]
    checkAll
        "missing source"
        [ ("dry run says so", Map.lookup "no-source" statuses == Just (Stale (InputMissing (fromOsPath (wDir </> name "missing.txt")))))
        , ("build fails with the path", maybe False (\case Failed (MissingInput p) -> p == fromOsPath (wDir </> name "missing.txt"); _ -> False) (Map.lookup "no-source" result))
        , ("nothing ran", null ran)
        ]

-- | The dry run on an up-to-date world is all current, and on a never
-- built key says so.
dryRun :: World -> IO Bool
dryRun w = do
    statuses <- checkWorld w (good ++ ["bad"])
    checkAll
        "dry run"
        [ ("good keys current", all (\k -> Map.lookup k statuses == Just Current) good)
        , ("bad never built", Map.lookup "bad" statuses == Just (Stale NeverBuilt))
        ]

-- | cat's command changes and nothing it reads does: the dry run says so,
-- and the build reruns cat and nothing else, ord reading cat.txt only as
-- an order-only input. Changed back, cat runs again, its output on disk
-- not the one its earlier trace recorded.
commandChanged :: World -> IO Bool
commandChanged w@World{wDir, wRules} = do
    let upperCat t = if toyKey t == "cat" then t{toyOp = Upper} else t
    g' <- either (\e -> fail ("graph: " ++ show e)) return (graph wRules (map upperCat (toys wDir)))
    let w' = w{wGraph = g'}
    statuses <- checkWorld w' good
    (result, ran) <- buildWorld w' good
    reasons <- reasonsOf w'
    a <- readText (wDir </> name "a.txt")
    b <- readText (wDir </> name "b.txt")
    changed <- readText (wDir </> name "cat.txt")
    (_, ranBack) <- buildWorld w good
    back <- readText (wDir </> name "cat.txt")
    checkAll
        "command changed"
        [ ("dry run says so", Map.lookup "cat" statuses == Just (Stale CommandChanged))
        , ("only cat ran, ran " ++ show ran, ran == ["cat"])
        , ("for its command", Map.lookup "cat" reasons == Just CommandChanged)
        , ("ord fresh", outcomeIs result "ord" isFresh)
        , ("cat.txt by the new command", changed == map toUpper a)
        , ("changed back, only cat ran, ran " ++ show ranBack, ranBack == ["cat"])
        , ("cat.txt by the old command", back == a ++ b)
        ]

-- | The graph refuses two producers of one path and a static cycle.
graphRefusals :: IO Bool
graphRefusals = do
    let r = rules (Runs undefined undefined undefined)
        toy k ins out = Toy k (map name ins) [] [name out] Nothing Concat
        twoWriters = graph r [toy "x" ["a"] "out", toy "y" ["b"] "out"]
        cycle3 = graph r [toy "x" ["y.o"] "x.o", toy "y" ["z.o"] "y.o", toy "z" ["x.o"] "z.o"]
        viaOrderOnly = graph r [toy "x" [] "x.o", (toy "y" [] "y.o"){toyOrderOnly = [name "x.o"]}, (toy "x" [] "x.o"){toyOrderOnly = [name "y.o"]}]
        cycleKeys = case cycle3 of
            Left (StaticCycle ks) -> Just ks
            _ -> Nothing
    checkAll
        "graph"
        [ ("two writers", case twoWriters of Left (DuplicateProducer p "x" "y") | p == fromOsPath (name "out") -> True; _ -> False)
        , ("a cycle, closed", maybe False (\ks -> length ks == 4 && take 1 ks == drop 3 ks) cycleKeys)
        , ("a duplicate key", case viaOrderOnly of Left (DuplicateKey "x") -> True; _ -> False)
        ]

-- | A file is stamped once a run: the run has it as it was when it first
-- looked, also where there was none, until an action of the run writes
-- it, which stamps it again. The next run sees it as it is.
stampedOnce :: OsPath -> IO Bool
stampedOnce file = do
    let path = fromOsPath file
    writeText file "before"
    run <- newFileDigests Map.empty
    first <- fileDigest run path
    -- Written behind the run's back, with another size.
    writeText file "after, and longer"
    behind <- fileDigest run path
    written <- fileDigestAfterWrite run path
    after <- fileDigest run path
    next <- newFileDigests =<< snapshotFileDigests run
    fresh <- fileDigest next path
    removeFile file
    other <- newFileDigests Map.empty
    missing <- fileDigest other path
    writeText file "made"
    still <- fileDigest other path
    made <- fileDigestAfterWrite other path
    there <- fileDigest other path
    removeFile file
    checkAll
        "stamps"
        [ ("a file has a digest", isJust first)
        , ("a file changed behind the run is the file the run first saw", behind == first)
        , ("a file an action wrote is stamped again", isJust written && written /= first)
        , ("and is that file from then on", after == written)
        , ("the next run sees the file as it is", fresh == written)
        , ("no file is no digest", missing == Nothing)
        , ("a file that appears behind the run is not there for it", still == Nothing)
        , ("one an action made is", isJust made && there == made)
        ]

-- | A path comes back from a 'Path' normalised, whether the engine
-- normalised it or took it as it was: every spelling over these
-- characters up to eight long. And a 'Path' comes back from the database
-- as it went in.
pathsRoundTrip :: IO Bool
pathsRoundTrip = do
    let spellings = concat (take 9 (iterate (\ss -> [c : s | c <- "a/.", s <- ss]) [""]))
        normalised = [s | s <- spellings, toOsPath (fromOsPath (name s)) /= normalise (name s)]
        stored = [s | s <- spellings, let p = fromOsPath (name s), deserialise (serialise p) /= p]
    checkAll
        "paths"
        [ ("normalised, wrong for " ++ show (take 5 normalised) ++ " of " ++ show (length spellings), null normalised)
        , ("stored, wrong for " ++ show (take 5 stored), null stored)
        ]
