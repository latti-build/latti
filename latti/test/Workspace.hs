{-# LANGUAGE LambdaCase #-}

-- | Tests for "Latti.Workspace", planning's first stage as tasks, over
-- projects written to a temporary directory.
--
-- The properties: a project with no project file is the package in its
-- root; an entry is a directory with one @.cabal@ file or a @.cabal@
-- file, in the field's order; every entry that names no package is said,
-- in order; a project file that does not read stops the stage; a
-- package's errors and unknown fields are its member's, and stop no
-- other; and the workspace's task fetched, round by round, what the
-- project file and then the locations named, and nothing else was read.
--
-- Then what a session keeps for the next ('kept'), each session started
-- from the database the one before wrote to a file: over an unchanged
-- project no task is computed, and the workspace read back is the one
-- computed; an edit to one @.cabal@ file computes that package and the
-- workspace, and no other package; an edit to the project file computes
-- the project and the workspace; a project copied with what it kept
-- reads its own project file; another @latti@ computes every task; and
-- a package that leaves the project leaves no key in the database.
module Main (main) where

import Control.Exception (try)
import Control.Monad (unless)
import Data.Either (isLeft)
import Data.Foldable (for_)
import Data.List (isPrefixOf, sort)
import Data.List.NonEmpty (NonEmpty)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Latti.Engine.Digest (hashString)
import Latti.Engine.Task
import Latti.Fields.Field (Name)
import Latti.Fields.Position (Position)
import Latti.Package (Package (..), Version (..))
import Latti.ProjectFile (ProjectFile (..))
import Latti.Workspace
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory, removeDirectoryRecursive)
import System.Exit (exitFailure)
import System.FilePath (takeDirectory, (</>))
import System.OsPath (encodeFS)

main :: IO ()
main = do
    tmp <- getTemporaryDirectory
    let top = tmp </> "latti-workspace-test"
    _ <- try (removeDirectoryRecursive top) :: IO (Either IOError ())
    results <- sequence [implicit top, explicit top, badLocations top, badProjectFile top, members top, kept top]
    removeDirectoryRecursive top
    let failed = length (filter not results)
    unless (failed == 0) $ do
        putStrLn (show failed ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

checkAll :: String -> [(String, Bool)] -> IO Bool
checkAll label cs = and <$> mapM (\(what, ok) -> ok <$ unless ok (putStrLn ("FAIL: " ++ label ++ ": " ++ what))) cs

-- | Write a project: its files, by path under its root.
project :: FilePath -> [(FilePath, String)] -> IO (Session Key)
project root files = do
    write root files
    newSession (tasksOf "this" root)

write :: FilePath -> [(FilePath, String)] -> IO ()
write root files = do
    createDirectoryIfMissing True root
    for_ files $ \(path, text) -> do
        createDirectoryIfMissing True (takeDirectory (root </> path))
        writeFile (root </> path) text

-- | The stage's tasks for a project root, as the @latti@ of this name
-- runs them: two names are two @latti@s.
tasksOf :: String -> FilePath -> Tasks Key
tasksOf latti root = workspaceTasks (valueSource (const (hashString latti)) (return ())) root (root </> "cabal.project")

package :: String -> String
package name = "cabal-version: 3.0\nname: " ++ name ++ "\nversion: 1\nlibrary\n  build-depends: base\n"

-- | Where the members are, or what went wrong, without the models.
shape :: Either WorkspaceError Workspace -> Either [String] [(FilePath, FilePath)]
shape = \case
    Left (BadProjectFile errors) -> Left (map (const "project file") errors)
    Left (BadLocations problems) -> Left problems
    Right w -> Right [(memberDirectory m, memberCabalFile m) | m <- workspaceMembers w]

implicit :: FilePath -> IO Bool
implicit top = do
    session <- project (top </> "implicit") [("only.cabal", package "only")]
    w <- fetch session Packages
    empty <- project (top </> "implicit-empty") [] >>= \s -> fetch s Packages
    checkAll
        "no project file"
        [ ("the package in the root", shape w == Right [(".", "." </> "only.cabal")])
        , ("no project file in the value", either (const False) (\x -> null (workspaceProject x)) w)
        , ("a root with no package", shape empty == Left ["The package directory '.' does not contain a .cabal file."])
        ]

explicit :: FilePath -> IO Bool
explicit top = do
    session <-
        project
            (top </> "explicit")
            [ ("cabal.project", "packages: b a/a.cabal hackage:zlib\nwith-compiler: ghc-9.12\n")
            , ("a/a.cabal", package "a")
            , ("b/b.cabal", package "b")
            , ("b/README", "not a package file")
            ]
    w <- fetch session Packages
    rounds <- fetched session
    let names = map KeyName
    checkAll
        "a project file"
        [ ("a directory and a file, in order", shape w == Right [("b", "b" </> "b.cabal"), ("a", "a" </> "a.cabal")])
        , ("the project file in the value", either (const False) (\x -> (pfWithCompiler <$> workspaceProject x) == Just (Just "ghc-9.12")) w)
        ,
            ( "the workspace's rounds"
            , Map.lookup (KeyName "workspace") rounds
                == Just
                    [ names ["latti", "project"]
                    , names ["location b", "location a/a.cabal"]
                    , names ["package-file " ++ "b" </> "b.cabal", "package-file a/a.cabal"]
                    ]
            )
        , ("a directory's location needs its .cabal files", Map.lookup (KeyName "location b") rounds == Just [names ["latti", "cabal-files b"]])
        , ("a file's location needs the file", Map.lookup (KeyName "location a/a.cabal") rounds == Just [names ["latti", "cabal-files a/a.cabal"], names ["file a/a.cabal"]])
        , ("the project needs the project file", Map.lookup (KeyName "project") rounds == Just [names ["latti", "project-file"]])
        , -- Every task there is, by its first round: one that did not
          -- need the running latti would stand under another.
          ("every task needs the running latti first", all ((== [KeyName "latti"]) . take 1 . concat . take 1) (Map.elems rounds))
        ,
            ( "nothing else was fetched"
            , sort (Map.keys rounds)
                == sort (names ["workspace", "project", "location b", "location a/a.cabal", "package-file " ++ "b" </> "b.cabal", "package-file a/a.cabal"])
            )
        ]

badLocations :: FilePath -> IO Bool
badLocations top = do
    session <-
        project
            (top </> "locations")
            [ ("cabal.project", "packages: good empty two notes.txt nowhere nowhere.cabal\n")
            , ("good/good.cabal", package "good")
            , ("empty/README", "")
            , ("two/x.cabal", package "x")
            , ("two/y.cabal", package "y")
            , ("notes.txt", "")
            ]
    w <- fetch session Packages
    checkAll
        "bad locations"
        [
            ( "every one, in order"
            , shape w
                == Left
                    [ "The package directory 'empty' does not contain a .cabal file."
                    , "The package directory 'two' contains more than one .cabal file."
                    , "The package location 'notes.txt' is a file but not a .cabal file."
                    , "The package location 'nowhere' does not exist."
                    , "The package location 'nowhere.cabal' does not exist."
                    ]
            )
        ]

badProjectFile :: FilePath -> IO Bool
badProjectFile top = do
    session <- project (top </> "project-file") [("cabal.project", "packages: nowhere\nno-such-field: 1\n")]
    w <- fetch session Packages
    rounds <- fetched session
    checkAll
        "a bad project file"
        [ ("its errors", shape w == Left ["project file"])
        , ("no location looked for", Map.lookup (KeyName "workspace") rounds == Just [[KeyName "latti", KeyName "project"]])
        ]

members :: FilePath -> IO Bool
members top = do
    session <-
        project
            (top </> "members")
            [ ("cabal.project", "packages: warn bad good\n")
            , ("warn/warn.cabal", "cabal-version: 3.0\nname: warn\nversion: 1\nbuild-depend: x\nlibrary\n  build-depends: base\n")
            , ("bad/bad.cabal", "cabal-version: 3.0\nname: bad\nlibrary\n  build-depends: base >\n")
            , ("good/good.cabal", package "good")
            ]
    w <- fetch session Packages
    let models = either (const []) (map memberPackage . workspaceMembers) w
    checkAll
        "members"
        [ ("three members", length models == 3)
        , ("unknown fields of the first", case models of Right (_, [_]) : _ -> True; _ -> False)
        , ("errors of the second", case drop 1 models of m : _ -> isLeft m; _ -> False)
        , ("the third reads, with nothing unknown", case drop 2 models of Right (_, []) : _ -> True; _ -> False)
        ]

-- | A workspace as far as it can be compared: the project file, and each
-- member with its model.
type Seen = Either [String] (Maybe ProjectFile, [(FilePath, FilePath, Either (NonEmpty String) (Package, [Name Position]))])

seen :: Either WorkspaceError Workspace -> Seen
seen w = case w of
    Left _ -> Left (either id (const []) (shape w))
    Right x -> Right (workspaceProject x, [(memberDirectory m, memberCabalFile m, memberPackage m) | m <- workspaceMembers x])

-- | The version of the member in this directory.
versionOf :: FilePath -> Seen -> Maybe [Int]
versionOf dir w = case w of
    Right (_, ms) -> case [model | (d, _, Right (model, _)) <- ms, d == dir] of
        [model] -> case packageVersion model of Version v -> Just v
        _ -> Nothing
    Left _ -> Nothing

-- | What a session keeps for the next. The project is edited between
-- sessions, and each starts from the database the one before wrote.
kept :: FilePath -> IO Bool
kept top = do
    let root = top </> "kept"
        copy = top </> "kept-copy"
        names = Set.fromList . map KeyName
        packageAt version name = "cabal-version: 3.0\nname: " ++ name ++ "\nversion: " ++ version ++ "\nlibrary\n  build-depends: base\n"
        files =
            [ ("cabal.project", "packages: a b c/c.cabal\n")
            , ("a/a.cabal", package "a")
            , -- With a field cabal does not know, which the value carries.
              ("b/b.cabal", "cabal-version: 3.0\nname: b\nversion: 1\nbuild-depend: x\nlibrary\n  build-depends: base\n")
            , ("c/c.cabal", package "c")
            ]
        every = ["location a", "location b", "location c/c.cabal", "package-file a/a.cabal", "package-file b/b.cabal", "package-file c/c.cabal", "project", "workspace"]
    -- The database, outside the project: nothing lists it.
    database <- encodeFS (top </> "kept.planning")
    let -- A session of this latti over this root, from the database on
        -- disk, which it writes back: the workspace, the tasks it
        -- computed and those whose value it read back.
        session :: String -> FilePath -> IO (Seen, Set KeyName, Set KeyName)
        session latti dir = do
            before <- either error id <$> loadTaskDatabase database
            s <- resumeSession (tasksOf latti dir) before
            w <- seen <$> fetch s Packages
            saveTaskDatabase database =<< sessionDatabase s
            (,,) w <$> computed s <*> restored s
    write root files

    -- From nothing: every task is computed.
    (first, computed1, restored1) <- session "one" root

    -- An unchanged project: nothing is computed, and the workspace is
    -- read back.
    (again, computed2, restored2) <- session "one" root

    -- A file that appears beside a package's: no input of the stage.
    write root [("a/NOTES", "beside the package file")]
    (_, computedBeside, _) <- session "one" root

    -- An edit to one package's file, in a directory entry.
    write root [("a/a.cabal", packageAt "2" "a" ++ "  -- edited\n")]
    (edited, computed3, _) <- session "one" root

    -- The same for a package named by its file: its location is computed
    -- too, since the file says whether it exists, and has the value it
    -- had.
    write root [("c/c.cabal", packageAt "3" "c" ++ "  -- edited\n")]
    (editedFile, computed4, _) <- session "one" root

    -- An edit to the project file that names the same packages.
    write root [("cabal.project", "packages: a b c/c.cabal\nwith-compiler: ghc-9.12\n")]
    (configured, computed5, _) <- session "one" root

    -- A copy of the project, with what it kept and another project file:
    -- the copy's own is read.
    write copy (files ++ [("cabal.project", "packages: b\n")])
    (copied, _, _) <- session "one" copy
    (_, computed6, _) <- session "one" root

    -- Another latti: every task is computed, to the same workspace.
    (other, computed7, _) <- session "two" root

    -- A second package file in a directory that had one.
    write root [("b/second.cabal", package "second")]
    (two, computed8, _) <- session "two" root

    -- A package leaves the project: planned once without it, the
    -- database holds nothing under a key of that package, and still
    -- holds the others'.
    keysBefore <- taskDatabaseKeys . either error id <$> loadTaskDatabase database
    write root [("cabal.project", "packages: a c/c.cabal\n")]
    (without, _, _) <- session "two" root
    keysAfter <- taskDatabaseKeys . either error id <$> loadTaskDatabase database
    let ofB keys = [name | KeyName name <- Set.toList keys, let subject = last (words name), subject == "b" || "b/" `isPrefixOf` subject]

    checkAll
        "kept"
        [ ("from nothing, every task is computed: " ++ show computed1, computed1 == names every && Set.null restored1)
        , ("the workspace", fmap (map (\(dir, file, _) -> (dir, file)) . snd) first == Right [("a", "a" </> "a.cabal"), ("b", "b" </> "b.cabal"), ("c", "c" </> "c.cabal")])
        , ("unchanged, no task is computed: " ++ show computed2, Set.null computed2)
        , ("unchanged, the workspace is read back: " ++ show restored2, restored2 == names ["workspace"])
        , ("unchanged, the workspace read back is the one computed", again == first)
        , ("a file beside a package's is no change: " ++ show computedBeside, Set.null computedBeside)
        , ("an edit reaches its package and the workspace, and no other: " ++ show computed3, computed3 == names ["package-file a/a.cabal", "workspace"])
        , ("the edited package", versionOf "a" edited == Just [2] && versionOf "c" edited == Just [1])
        , ("an edit to a package named by its file: " ++ show computed4, computed4 == names ["location c/c.cabal", "package-file c/c.cabal", "workspace"])
        , ("that edited package", versionOf "c" editedFile == Just [3] && versionOf "a" editedFile == Just [2])
        , ("an edit to the project file reaches the project and the workspace: " ++ show computed5, computed5 == names ["project", "workspace"])
        , ("the edited project file", fmap (fmap pfWithCompiler . fst) configured == Right (Just (Just "ghc-9.12")))
        , ("a copy reads its own project file", fmap (map (\(dir, _, _) -> dir) . snd) copied == Right ["b"])
        , ("and the project its own again: " ++ show computed6, Set.member (KeyName "project") computed6)
        , ("another latti computes every task: " ++ show computed7, computed7 == names every)
        , ("to the same workspace", other == configured)
        , ("a second package file is seen: " ++ show computed8, computed8 == names ["location b", "workspace"])
        , ("and said", two == Left ["The package directory 'b' contains more than one .cabal file."])
        , ("the database has a key of a package of the project: " ++ show (ofB keysBefore), "location b" `elem` ofB keysBefore)
        , ("without it, the workspace is the others'", fmap (map (\(dir, _, _) -> dir) . snd) without == Right ["a", "c"])
        , ("and the database has none of its keys: " ++ show (ofB keysAfter), null (ofB keysAfter))
        , ("and has the others': " ++ show (Set.toList keysAfter), all (`Set.member` keysAfter) (map KeyName ["location a", "package-file a/a.cabal", "package-file c/c.cabal", "project", "workspace"]))
        ]
