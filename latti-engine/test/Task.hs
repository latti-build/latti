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
-- one name are refused.
module Main (main) where

import Control.Concurrent.Async (concurrently)
import Control.Exception (try)
import Control.Monad (unless)
import Data.ByteString.Char8 qualified as B8
import Data.IORef
import Data.List (isSuffixOf)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Traversable (for)
import Latti.Engine.Task
import System.Directory.OsPath (createDirectory, getTemporaryDirectory, removeDirectoryRecursive)
import System.Exit (exitFailure)
import System.File.OsPath qualified as File
import System.OsPath (OsPath, decodeUtf, unsafeEncodeUtf, (</>))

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

-- | How often each input was read.
type Reads = IORef (Map String Int)

tasks :: OsPath -> Reads -> Tasks Key
tasks root readCounts = Tasks{keyName = KeyName . name, keyDefinition = definition}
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

    definition :: Key a -> Definition Key a
    definition k = case k of
        File path -> Input (counted k >> readFileIfExists (root </> unsafeEncodeUtf path))
        Listing path -> Input (counted k >> (listDirectoryIfExists (root </> unsafeEncodeUtf path) >>= traverse (traverse decodeUtf)))
        Project -> Computed $ compute (need (File "project")) (maybe [] (lines . B8.unpack))
        -- Two rounds: the listing names the file.
        Package dir -> Computed $
            needing (need (Listing dir)) $ \case
                Nothing -> done (Left "no such directory")
                Just entries -> case filter (".pkg" `isSuffixOf`) entries of
                    [file] -> compute (need (File (dir ++ "/" ++ file))) (maybe (Left "gone") (Right . B8.unpack))
                    _ -> done (Left "not one package file")
        -- Two rounds: the project names the packages.
        Workspace -> Computed $
            needing (need Project) $ \dirs ->
                compute (for dirs (need . Package)) (Map.fromList . zip dirs)
        Knot -> Computed (compute (need Loop) (+ 1))
        Loop -> Computed (compute (need Knot) (+ 1))
        Broken -> Input (counted k >> ioError (userError "broken on purpose"))
        ClashInt -> Input (return 1)
        ClashString -> Input (return "one")

    counted :: Key a -> IO ()
    counted k = atomicModifyIORef' readCounts (\m -> (Map.insertWith (+) (name k) 1 m, ()))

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
    results <- sequence [values root, shared root, failures root]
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
