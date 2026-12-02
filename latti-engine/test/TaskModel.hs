{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}

-- | A model-based property of planning tasks: whatever happened before,
-- a demand of a kept session gives what an evaluation from nothing gives
-- (DESIGN.md §8, "The oracle is a plan made from nothing").
--
-- The world is a few directories of a few files, held in memory, so
-- that a case is thousands of sessions a second and nothing depends on a
-- file system's stamps. A case is a sequence of steps: an edit (a file
-- written, created or deleted, a directory made or removed with what it
-- holds), a demand of some keys in one session, or a demand that is
-- interrupted while it runs. Every session starts from the database the
-- one before it left, after a round trip through its serialised form, as
-- between two runs. After every demand the same key is asked of a session
-- that starts from nothing over the same world: the two give the same
-- value, or fail with the same failure.
--
-- The toy tasks are the shapes that go wrong in sequences:
--
--   - a task whose second round is named by a value of its first
--     ('Pointer', 'Sum'), so that an edit stops naming a key its trace
--     holds;
--   - a task that computes the value it had after an edit to its inputs
--     ('Parity', 'Count'), which stops a rebuild;
--   - an input and a task that fail in some states of the world ('Must',
--     'Strict'), whose failure must not outlive its cause;
--   - a task without a codec ('Names') and a kept one over it ('Count').
--
-- At most one need of a round can fail, so that which failure a key
-- reports does not depend on which of two threads threw first.
--
-- A case that fails is shrunk, by leaving steps and demanded keys out
-- while it still fails, and printed with the seed that makes it again.
-- The seed and the number of cases are @LATTI_TASK_SEED@ and
-- @LATTI_TASK_CASES@. The seed fixes the steps. It does not fix which
-- of a round's inputs an interrupt finds being read, which is the
-- scheduler's: the outcomes compared do not depend on it, and the counts
-- of what the cases reached, printed at the end, move by a few from run
-- to run.
--
-- The property is of values. A session that computes more than it has
-- to agrees with an evaluation from nothing all the same: what is
-- computed and what is read is pinned by the chosen cases of the suite.
-- One check is of what a session keeps: the demands of a session that
-- all gave values, asked again at once of a session started from its
-- database, compute no task the first had not.
module TaskModel (modelBased) where

import Codec.Serialise (deserialise, serialise)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (async, cancel, race, waitCatch, withAsync)
import Control.Concurrent.MVar
import Control.Exception (Exception, throw, throwIO)
import Control.Monad (foldM, forever, unless, when)
import Data.Bits (shiftR, xor)
import Data.ByteString.Char8 qualified as B8
import Data.Char (isDigit)
import Data.IORef
import Data.List (intercalate)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Data.Word (Word64)
import Latti.Engine.Digest (hashString)
import Latti.Engine.Task
import System.Environment (lookupEnv)
import System.Timeout (timeout)
import Text.Read (readMaybe)

-------------------------------------------------------------------------------
-- The world
-------------------------------------------------------------------------------

-- | Directories by name, each with its files' contents by name. A
-- directory that is there may be empty.
type World = Map String (Map String String)

-- | A file, by its directory and its name.
type Path = (String, String)

directories :: [String]
directories = ["d0", "d1"]

paths :: [Path]
paths = [(d, f) | d <- directories, f <- ["a", "b", "c"]]

spell :: Path -> String
spell (d, f) = d ++ "/" ++ f

unspell :: String -> Maybe Path
unspell s = case break (== '/') s of
    (d, '/' : f) | (d, f) `elem` paths -> Just (d, f)
    _ -> Nothing

-- | What the toy's inputs and tasks throw.
data ToyFailure
    = -- | A file that has to be there is not.
      Missing String
    | -- | A file that has to hold a number does not.
      Malformed String
    deriving (Show)

instance Exception ToyFailure

-------------------------------------------------------------------------------
-- The tasks
-------------------------------------------------------------------------------

data Key a where
    -- | A file's contents, or 'Nothing' when it is not there.
    File :: Path -> Key (Maybe String)
    -- | A directory's files, or 'Nothing' when it is not there.
    Listing :: String -> Key (Maybe [String])
    -- | A file's contents: an input that fails when it is not there.
    Must :: Path -> Key String
    -- | A directory's files, none when it is not there. Without a codec.
    Names :: String -> Key [String]
    -- | The number a file holds, 0 when it holds none or is not there.
    Lenient :: Path -> Key Int
    -- | The number a file holds: a task that fails when it holds none.
    Strict :: Path -> Key Int
    -- | Whether a file's number is even: the same after most edits.
    Parity :: Path -> Key Bool
    -- | The number of the file this one names, or -1 when it names none.
    -- The second round is named by the first's value.
    Pointer :: Path -> Key Int
    -- | How many files a directory has: kept, over 'Names', which is not.
    Count :: String -> Key Int
    -- | The numbers of a directory's files, added: the listing names the
    -- second round.
    Sum :: String -> Key Int
    -- | The length of a file that has to be there.
    Checked :: Path -> Key Int
    -- | Kept tasks over kept tasks.
    Total :: Key Int

-- | The world, and what stops a session in the middle: a count of input
-- reads left before one blocks, and where it says that it did.
data Toy = Toy
    { toyWorld :: IORef World
    , toyGate :: IORef (Maybe Int)
    , toyReached :: MVar ()
    }

tasks :: Toy -> Tasks Key
tasks Toy{toyWorld, toyGate, toyReached} = Tasks{keyName = KeyName . name, keyNamed = named, keyDefinition = definition}
  where
    name :: Key a -> String
    name = \case
        File p -> "file " ++ spell p
        Listing d -> "listing " ++ d
        Must p -> "must " ++ spell p
        Names d -> "names " ++ d
        Lenient p -> "lenient " ++ spell p
        Strict p -> "strict " ++ spell p
        Parity p -> "parity " ++ spell p
        Pointer p -> "pointer " ++ spell p
        Count d -> "count " ++ d
        Sum d -> "sum " ++ d
        Checked p -> "checked " ++ spell p
        Total -> "total"

    named :: KeyName -> Maybe (SomeKey Key)
    named (KeyName text) = case break (== ' ') text of
        ("total", "") -> Just (SomeKey Total)
        (kind, ' ' : rest) -> case kind of
            "file" -> SomeKey . File <$> unspell rest
            "must" -> SomeKey . Must <$> unspell rest
            "lenient" -> SomeKey . Lenient <$> unspell rest
            "strict" -> SomeKey . Strict <$> unspell rest
            "parity" -> SomeKey . Parity <$> unspell rest
            "pointer" -> SomeKey . Pointer <$> unspell rest
            "checked" -> SomeKey . Checked <$> unspell rest
            "listing" -> Just (SomeKey (Listing rest))
            "names" -> Just (SomeKey (Names rest))
            "count" -> Just (SomeKey (Count rest))
            "sum" -> Just (SomeKey (Sum rest))
            _ -> Nothing
        _ -> Nothing

    definition :: Key a -> Definition Key a
    definition = \case
        File (d, f) -> Input (input (return . (Map.lookup f =<<) . Map.lookup d))
        Listing d -> Input (input (return . fmap Map.keys . Map.lookup d))
        Must p@(d, f) -> Input (input (maybe (throwIO (Missing (spell p))) return . (Map.lookup f =<<) . Map.lookup d))
        Names d -> Computed (compute (need (Listing d)) (fromMaybe []))
        Lenient p -> Kept shown (compute (need (File p)) (fromMaybe 0 . (number =<<)))
        Strict p -> Kept shown (compute (need (File p)) (fromMaybe (throw (Malformed (spell p))) . (number =<<)))
        Parity p -> Kept shown (compute (need (Lenient p)) even)
        Pointer p -> Kept shown . needing (need (File p)) $ \contents -> case contents >>= pointer of
            Just q -> compute (need (Strict q)) id
            Nothing -> done (-1)
        Count d -> Kept shown (compute (need (Names d)) length)
        Sum d -> Kept shown . needing (need (Listing d)) $ \files ->
            compute (traverse (\f -> need (Lenient (d, f))) (filter (\f -> (d, f) `elem` paths) (fromMaybe [] files))) sum
        Checked p -> Kept shown (compute (need (Must p)) length)
        -- Of these needs only the pointer can fail.
        Total ->
            Kept shown $
                compute
                    ((,,,) <$> need (Sum "d0") <*> need (Sum "d1") <*> need (Parity ("d0", "a")) <*> need (Pointer ("d1", "a")))
                    (\(s0, s1, par, ptr) -> s0 + s1 + (if par then 1 else 0) + ptr)

    -- An input: a reading of the world, digested by what it reads. It
    -- counts down the gate first, and blocks where the count ends, until
    -- the session is interrupted.
    input :: Show a => (World -> IO a) -> Source a
    input readWorld = source $ \_ -> do
        blocked <- atomicModifyIORef' toyGate $ \case
            Just n -> (Just (n - 1), n == 1)
            Nothing -> (Nothing, False)
        when blocked $ do
            putMVar toyReached ()
            forever (threadDelay 1000000)
        a <- readIORef toyWorld >>= readWorld
        return (hashString (show a), return a)

number :: String -> Maybe Int
number s = if not (null s) && all isDigit s then readMaybe s else Nothing

-- | The file a file's contents name, written @>dir/file@.
pointer :: String -> Maybe Path
pointer = \case
    '>' : rest -> unspell rest
    _ -> Nothing

shown :: (Show a, Read a) => Codec a
shown = Codec{encode = B8.pack . show, decode = readMaybe . B8.unpack}

-------------------------------------------------------------------------------
-- Steps
-------------------------------------------------------------------------------

-- | A key to demand, as data.
data Want
    = WantLenient Path
    | WantStrict Path
    | WantParity Path
    | WantPointer Path
    | WantCount String
    | WantSum String
    | WantChecked Path
    | WantTotal
    deriving (Eq, Show)

data Step
    = Write Path String
    | Delete Path
    | MakeDir String
    | RemoveDir String
    | -- | One session: these keys, in turn.
      Demand [Want]
    | -- | One session: this key, interrupted at the input read of this
      -- number if it gets that far, and then demanded again in the same
      -- session or not.
      Interrupt Want Int Bool
    deriving (Show)

-- | The value of a key, as text.
ask :: Session Key -> Want -> IO String
ask session = \case
    WantLenient p -> show <$> fetch session (Lenient p)
    WantStrict p -> show <$> fetch session (Strict p)
    WantParity p -> show <$> fetch session (Parity p)
    WantPointer p -> show <$> fetch session (Pointer p)
    WantCount d -> show <$> fetch session (Count d)
    WantSum d -> show <$> fetch session (Sum d)
    WantChecked p -> show <$> fetch session (Checked p)
    WantTotal -> show <$> fetch session Total

-- | A demand's outcome: a value, or the failure it ended with.
type Outcome = Either String String

-- | Run a demand to its outcome. It runs in a thread of its own, so that
-- whatever it ends with is its outcome, an interrupt that a session kept
-- as a key's failure included, while an interrupt of this thread, the
-- case's time limit, still ends the case.
outcome :: IO String -> IO Outcome
outcome act = either (Left . show) Right <$> withAsync act waitCatch

edit :: Step -> World -> World
edit = \case
    Write (d, f) contents -> Map.insertWith (\_ old -> Map.insert f contents old) d (Map.singleton f contents)
    Delete (d, f) -> Map.adjust (Map.delete f) d
    MakeDir d -> Map.insertWith (\_ old -> old) d Map.empty
    RemoveDir d -> Map.delete d
    Demand _ -> id
    Interrupt{} -> id

-------------------------------------------------------------------------------
-- Running a case
-------------------------------------------------------------------------------

-- | What a case exercised, to see that the cases reach what they are for.
data Coverage = Coverage
    { demands :: !Int
    , failures :: !Int
    -- ^ Demands that failed, in both sessions alike.
    , recoveries :: !Int
    -- ^ Demands that gave a value for a key that had failed earlier in
    -- its case.
    , interrupted :: !Int
    -- ^ Demands interrupted while they ran.
    , restoredOnly :: !Int
    -- ^ Demands whose kept session computed no task.
    , cutoffs :: !Int
    -- ^ Demands whose kept session computed some task and left another,
    -- which fetched it, standing.
    }

instance Semigroup Coverage where
    Coverage a b c d e f <> Coverage a' b' c' d' e' f' = Coverage (a + a') (b + b') (c + c') (d + d') (e + e') (f + f')

instance Monoid Coverage where
    mempty = Coverage 0 0 0 0 0 0

-- | Run a case: 'Left' says where a kept session and an evaluation from
-- nothing disagree.
runCase :: [Step] -> IO (Either String Coverage)
runCase steps = do
    toy <- Toy <$> newIORef Map.empty <*> newIORef Nothing <*> newEmptyMVar
    let ts = tasks toy
        resume db = resumeSession ts (deserialise (serialise db))
        -- One demand of a kept session, against the same from nothing.
        -- The keys that failed when they were last demanded are handed
        -- on, to see a failure followed by a value.
        compared session at (failed, coverage) want = do
            kept <- outcome (ask session want)
            fresh <- newSession ts >>= \nothing -> outcome (ask nothing want)
            if kept /= fresh
                then return (Left (disagreement at want kept fresh))
                else do
                    ran <- computed session
                    fetches <- fetched session
                    let stood = or [any (`elem` ran) (concat rounds) | (k, rounds) <- Map.toList fetches, k `notElem` ran]
                        fails = either (const True) (const False) kept
                        seen =
                            mempty
                                { demands = 1
                                , failures = if fails then 1 else 0
                                , recoveries = if want `elem` failed && not fails then 1 else 0
                                , restoredOnly = if null ran then 1 else 0
                                , cutoffs = if not (null ran) && stood then 1 else 0
                                }
                    return (Right ([want | fails] ++ filter (/= want) failed, coverage <> seen))
        step (db, failed, coverage) (at, s) = case s of
            Demand wants -> do
                session <- resume db
                r <- foldM (\acc want -> either (return . Left) (\st -> compared session at st want) acc) (Right (failed, coverage)) wants
                db' <- sessionDatabase session
                -- What the session keeps is enough for the same demands:
                -- asked again at once, they compute no task the session
                -- did not. Only where every demand gave a value: one that
                -- fails cancels the needs beside the failing one, and
                -- which of them had finished is a matter of timing.
                first <- computed session
                again <- resume db'
                mapM_ (outcome . ask again) wants
                second <- computed again
                let gaveValues = either (const False) (\(failed', _) -> not (any (`elem` failed') wants)) r
                return $
                    if not gaveValues || second `Set.isSubsetOf` first
                        then fmap (\(failed', coverage') -> (db', failed', coverage')) r
                        else Left ("step " ++ show at ++ ": asked again at once, " ++ show wants ++ " computed " ++ show (Set.toList (second `Set.difference` first)) ++ ", which the session before had not")
            Interrupt want n again -> do
                session <- resume db
                writeIORef (toyGate toy) (Just n)
                running <- async (ask session want)
                stopped <- race (takeMVar (toyReached toy)) (waitCatch running)
                cancel running
                writeIORef (toyGate toy) Nothing
                _ <- tryTakeMVar (toyReached toy)
                r <- case stopped of
                    Left ()
                        | again -> compared session at (failed, coverage <> mempty{interrupted = 1}) want
                        | otherwise -> return (Right (failed, coverage <> mempty{interrupted = 1}))
                    -- It ended before the gate: a demand like any other.
                    Right _ -> compared session at (failed, coverage) want
                db' <- sessionDatabase session
                return (fmap (\(failed', coverage') -> (db', failed', coverage')) r)
            _ -> do
                modifyIORef' (toyWorld toy) (edit s)
                return (Right (db, failed, coverage))
    fmap (\(_, _, coverage) -> coverage)
        <$> foldM (\acc s -> either (return . Left) (`step` s) acc) (Right (emptyTaskDatabase, [], mempty)) (zip [1 :: Int ..] steps)
  where
    disagreement at want kept fresh =
        "step " ++ show at ++ ", " ++ show want ++ ": the kept session " ++ says kept ++ ", and an evaluation from nothing " ++ says fresh
    says = either ("fails with " ++) ("gives " ++)

-- | A case, with a limit on its time: a session that waits for ever is a
-- failure too.
runCaseTimed :: [Step] -> IO (Either String Coverage)
runCaseTimed steps = fromMaybe (Left "the case did not end in 20 seconds") <$> timeout 20000000 (runCase steps)

-------------------------------------------------------------------------------
-- Generating and shrinking
-------------------------------------------------------------------------------

-- | A generator: a function of a seed, which it hands on.
newtype Gen a = Gen (Word64 -> (a, Word64))

instance Functor Gen where
    fmap f (Gen g) = Gen (\s -> let (a, s') = g s in (f a, s'))

instance Applicative Gen where
    pure a = Gen (\s -> (a, s))
    Gen f <*> Gen a = Gen (\s -> let (g, s') = f s; (x, s'') = a s' in (g x, s''))

instance Monad Gen where
    Gen a >>= f = Gen (\s -> let (x, s') = a s; Gen b = f x in b s')

generate :: Word64 -> Gen a -> a
generate seed (Gen g) = fst (g seed)

-- | SplitMix's step: a seed's successor, and a number mixed from it.
word :: Gen Word64
word = Gen $ \s ->
    let s' = s + 0x9e3779b97f4a7c15
        a = (s' `xor` (s' `shiftR` 30)) * 0xbf58476d1ce4e5b9
        b = (a `xor` (a `shiftR` 27)) * 0x94d049bb133111eb
     in (b `xor` (b `shiftR` 31), s')

-- | A number from 0 up to but not including @n@.
below :: Int -> Gen Int
below n = (\w -> fromIntegral (w `mod` fromIntegral n)) <$> word

oneOf :: [a] -> Gen a
oneOf xs = (xs !!) <$> below (length xs)

-- | One of these generators, each as often as its weight says.
weighted :: [(Int, Gen a)] -> Gen a
weighted gens = below (sum (map fst gens)) >>= pick gens
  where
    pick ((w, g) : rest) n = if n < w then g else pick rest (n - w)
    pick [] _ = error "weighted: no generator"

listOf :: Int -> Gen a -> Gen [a]
listOf n g = sequenceA (replicate n g)

genContents :: Gen String
genContents =
    weighted
        [ (6, show <$> below 6)
        , (3, ('>' :) . spell <$> oneOf paths)
        , (1, pure "x")
        ]

genWant :: Gen Want
genWant =
    weighted
        [ (2, WantLenient <$> oneOf paths)
        , (3, WantStrict <$> oneOf paths)
        , (3, WantParity <$> oneOf paths)
        , (4, WantPointer <$> oneOf paths)
        , (2, WantCount <$> oneOf directories)
        , (3, WantSum <$> oneOf directories)
        , (3, WantChecked <$> oneOf paths)
        , (5, pure WantTotal)
        ]

genStep :: Gen Step
genStep =
    weighted
        [ (10, Write <$> oneOf paths <*> genContents)
        , (3, Delete <$> oneOf paths)
        , (1, MakeDir <$> oneOf directories)
        , (1, RemoveDir <$> oneOf directories)
        , (12, below 3 >>= \n -> Demand <$> listOf (n + 1) genWant)
        , (3, Interrupt <$> genWant <*> ((+ 1) <$> below 6) <*> ((== 0) <$> below 2))
        ]

genCase :: Gen [Step]
genCase = below 36 >>= \n -> listOf (n + 5) genStep

-- | A case that still fails with less in it, and what it fails with.
-- Chunks of the steps are left out, halves first and single steps last,
-- then single keys of the demands, for as long as the case fails without
-- them: what is left fails, and fails no more with any one step or key
-- gone.
shrink :: [Step] -> String -> IO ([Step], String)
shrink steps0 why0 = do
    (steps, why) <- chunks steps0 why0 (max 1 (length steps0 `div` 2))
    wants steps why 0 >>= \case
        (steps', why', True) -> shrink steps' why'
        (steps', why', False) -> return (steps', why')
  where
    chunks steps why size = do
        (steps', why', dropped) <- dropping steps why size 0
        if dropped
            then chunks steps' why' (min size (max 1 (length steps')))
            else if size > 1 then chunks steps' why' (size `div` 2) else return (steps', why')
    -- Leave out the chunk at each offset in turn, keeping every leaving
    -- out that still fails.
    dropping steps why size at
        | at >= length steps = return (steps, why, False)
        | otherwise = do
            let candidate = take at steps ++ drop (at + size) steps
            runCaseTimed candidate >>= \case
                Left why' -> do
                    (steps', why'', _) <- dropping candidate why' size at
                    return (steps', why'', True)
                Right _ -> dropping steps why size (at + size)
    -- Leave out one key of the demand at each place in turn.
    wants steps why at = case drop at steps of
        [] -> return (steps, why, False)
        Demand ws : rest | length ws > 1 -> do
            let candidates = [take at steps ++ Demand (take i ws ++ drop (i + 1) ws) : rest | i <- [0 .. length ws - 1]]
            firstFailing candidates >>= \case
                Just (steps', why') -> do
                    (steps'', why'', _) <- wants steps' why' at
                    return (steps'', why'', True)
                Nothing -> wants steps why (at + 1)
        _ -> wants steps why (at + 1)
    firstFailing = \case
        [] -> return Nothing
        candidate : more ->
            runCaseTimed candidate >>= \case
                Left why -> return (Just (candidate, why))
                Right _ -> firstFailing more

-------------------------------------------------------------------------------
-- The property
-------------------------------------------------------------------------------

modelBased :: IO Bool
modelBased = do
    seed <- fromMaybe 20261202 . (>>= readMaybe) <$> lookupEnv "LATTI_TASK_SEED" :: IO Word64
    cases <- fromMaybe 400 . (>>= readMaybe) <$> lookupEnv "LATTI_TASK_CASES" :: IO Int
    let caseOf i = generate (seed + fromIntegral i * 0x2545f4914f6cdd1d) genCase
        loop i coverage
            | i >= cases = return (Right coverage)
            | otherwise =
                runCaseTimed (caseOf i) >>= \case
                    Right c -> loop (i + 1) (coverage <> c)
                    Left why -> return (Left (i, why))
    loop 0 mempty >>= \case
        Left (i, why) -> do
            (steps, why') <- shrink (caseOf i) why
            putStrLn $
                intercalate
                    "\n"
                    ( [ "FAIL: a kept session and an evaluation from nothing disagree"
                      , "  seed " ++ show seed ++ ", case " ++ show i ++ " of " ++ show cases ++ " (LATTI_TASK_SEED=" ++ show seed ++ " makes it again)"
                      , "  the case, shrunk from " ++ show (length (caseOf i)) ++ " steps to " ++ show (length steps) ++ ":"
                      ]
                        ++ ["    " ++ show at ++ ". " ++ show step | (at, step) <- zip [1 :: Int ..] steps]
                        ++ ["  " ++ why']
                    )
            return False
        Right coverage -> do
            -- The cases have to reach what they are for.
            let reached =
                    [ ("failed", "demands that fail", failures coverage)
                    , ("recovered", "demands that give a value after their key failed", recoveries coverage)
                    , ("interrupted", "demands interrupted while they ran", interrupted coverage)
                    , ("computed nothing", "demands that compute nothing", restoredOnly coverage)
                    , ("cut off", "demands where a task computed and one that fetched it stood", cutoffs coverage)
                    ]
                missed = [what | (_, what, 0) <- reached]
            unless (null missed) $
                putStrLn ("FAIL: the generated cases never reached: " ++ intercalate "; " missed)
            putStrLn
                ( "model: "
                    ++ show cases
                    ++ " cases, "
                    ++ show (demands coverage)
                    ++ " demands compared ("
                    ++ intercalate ", " [show n ++ " " ++ short | (short, _, n) <- reached]
                    ++ "), seed "
                    ++ show seed
                )
            return (null missed)
