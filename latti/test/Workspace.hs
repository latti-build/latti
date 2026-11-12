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
module Main (main) where

import Control.Exception (try)
import Control.Monad (unless)
import Data.Either (isLeft)
import Data.Foldable (for_)
import Data.List (sort)
import Data.Map.Strict qualified as Map
import Latti.Engine.Task
import Latti.ProjectFile (ProjectFile (..))
import Latti.Workspace
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory, removeDirectoryRecursive)
import System.Exit (exitFailure)
import System.FilePath (takeDirectory, (</>))

main :: IO ()
main = do
    tmp <- getTemporaryDirectory
    let top = tmp </> "latti-workspace-test"
    _ <- try (removeDirectoryRecursive top) :: IO (Either IOError ())
    results <- sequence [implicit top, explicit top, badLocations top, badProjectFile top, members top]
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
    createDirectoryIfMissing True root
    for_ files $ \(path, text) -> do
        createDirectoryIfMissing True (takeDirectory (root </> path))
        writeFile (root </> path) text
    newSession (workspaceTasks root (root </> "cabal.project"))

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
                    [ names ["project"]
                    , names ["location b", "location a/a.cabal"]
                    , names ["package-file " ++ "b" </> "b.cabal", "package-file a/a.cabal"]
                    ]
            )
        , ("a directory's location needs its entries", Map.lookup (KeyName "location b") rounds == Just [names ["directory b"]])
        , ("a file's location needs the file", Map.lookup (KeyName "location a/a.cabal") rounds == Just [names ["directory a/a.cabal"], names ["file a/a.cabal"]])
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
        , ("no location looked for", Map.lookup (KeyName "workspace") rounds == Just [[KeyName "project"]])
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
