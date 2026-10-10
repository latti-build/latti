-- | End-to-end check of the @latti@ executable on the projects under
-- @test/projects@. Each project is copied to a scratch directory and built
-- against an empty store; the steps a project promises are checked, and so
-- is that a second run is "Up to date". The scratch cache keeps its package
-- cache between runs: the first run downloads the Hackage index with
-- @latti update@, later runs only update it.
--
-- Usage: @latti-projects [LATTI]@, from the repository root or from
-- @latti/@. Without an argument the executable is found with
-- @cabal list-bin latti:exe:latti@.
module Main (main) where

import Control.Monad (filterM, forM, unless)
import Data.Char (isSpace)
import Data.List (dropWhileEnd, isSuffixOf)
import Data.Maybe (listToMaybe)
import System.Directory
import System.Environment (getArgs, getEnvironment)
import System.Exit (ExitCode (..), exitFailure, exitSuccess)
import System.FilePath (takeFileName, (</>))
import System.IO (hFlush, hPutStrLn, stderr, stdout)
import System.Process

-- | One step of a project's check.
data Step
    = -- | Run @latti@ with these arguments; it must exit successfully.
      Latti [String]
    | -- | Run @latti@ with these arguments; its last line must be @Up to date@.
      UpToDate [String]
    | -- | Run the executable of this name that the build produced under
      -- @dist-latti@; its output must be this.
      RunsAndPrints String String

data Project = Project
    { projectName :: String
    , projectSteps :: [Step]
    }

projects :: [Project]
projects =
    [ Project
        "with-split"
        [ Latti ["build"]
        , UpToDate ["build"]
        , RunsAndPrints "with-split" "a b\n"
        , Latti ["test"]
        ]
    , Project
        "backpack"
        [ Latti ["build"]
        , RunsAndPrints "backpack" "instantiated\n"
        , UpToDate ["build"]
        ]
    , Project
        "custom"
        [ Latti ["build"]
        , UpToDate ["build"]
        ]
    , Project
        "hooks"
        [ Latti ["build"]
        , UpToDate ["build"]
        ]
    ]

main :: IO ()
main = do
    latti <- lattiExecutable =<< getArgs
    fixtures <- fixturesDirectory
    tmp <- getTemporaryDirectory
    let work = tmp </> "latti-projects"
        cache = work </> "cache"
    createDirectoryIfMissing True cache
    removeAllBut work "cache"
    removeAllBut cache "packages"
    putStrLn ("latti: " ++ latti)
    putStrLn ("projects: " ++ fixtures)
    putStrLn ("scratch: " ++ work)
    updated <- runStep latti cache work (Latti ["update"])
    unless updated exitFailure
    results <- forM projects $ \project -> do
        let src = fixtures </> projectName project
            dir = work </> projectName project
        copyTree src dir
        ok <- runSteps latti cache dir (projectSteps project)
        putStrLn ((if ok then "ok   " else "FAIL ") ++ projectName project)
        hFlush stdout
        return ok
    if and results then exitSuccess else exitFailure

-- | Remove every entry of the directory except the one named.
removeAllBut :: FilePath -> FilePath -> IO ()
removeAllBut dir keep = do
    entries <- listDirectory dir
    mapM_ (removePathForcibly . (dir </>)) (filter (/= keep) entries)

-- | The @latti@ executable: the argument, or what @cabal list-bin@ says.
lattiExecutable :: [String] -> IO FilePath
lattiExecutable [path] = return path
lattiExecutable [] = trim <$> readProcess "cabal" ["list-bin", "latti:exe:latti"] ""
lattiExecutable _ = do
    hPutStrLn stderr "usage: latti-projects [LATTI]"
    exitFailure

-- | @test/projects@, from the repository root or from @latti/@.
fixturesDirectory :: IO FilePath
fixturesDirectory = do
    candidates <- filterM doesDirectoryExist ["latti/test/projects", "test/projects"]
    case candidates of
        dir : _ -> makeAbsolute dir
        [] -> do
            hPutStrLn stderr "latti-projects: test/projects not found; run from the repository root"
            exitFailure

runSteps :: FilePath -> FilePath -> FilePath -> [Step] -> IO Bool
runSteps _ _ _ [] = return True
runSteps latti cache dir (step : steps) = do
    ok <- runStep latti cache dir step
    if ok then runSteps latti cache dir steps else return False

runStep :: FilePath -> FilePath -> FilePath -> Step -> IO Bool
runStep latti cache dir step = case step of
    Latti args -> do
        (code, out) <- runLatti args
        report ("latti " ++ unwords args) (code == ExitSuccess) out
    UpToDate args -> do
        (code, out) <- runLatti args
        let lastLine = listToMaybe (reverse (filter (not . null) (lines out)))
            ok = code == ExitSuccess && lastLine == Just "Up to date"
        report ("latti " ++ unwords args ++ " (up to date)") ok out
    RunsAndPrints exe expected -> do
        found <- findBuilt dir exe
        case found of
            Nothing -> report ("run " ++ exe) False "executable not found under dist-latti"
            Just path -> do
                (code, out, err) <- readProcessWithExitCode path [] ""
                report ("run " ++ exe) (code == ExitSuccess && out == expected) (out ++ err)
  where
    runLatti args = do
        env <- getEnvironment
        (code, out, err) <-
            readCreateProcessWithExitCode
                (proc latti args)
                    { cwd = Just dir
                    , env = Just (("LATTI_CACHE_DIR", cache) : filter ((/= "LATTI_CACHE_DIR") . fst) env)
                    }
                ""
        return (code, out ++ err)

    report what ok out = do
        unless ok $ do
            hPutStrLn stderr ("--- " ++ takeFileName dir ++ ": " ++ what ++ " failed")
            hPutStrLn stderr out
        return ok

-- | The executable of this name that a build left under @dist-latti@.
findBuilt :: FilePath -> String -> IO (Maybe FilePath)
findBuilt dir exe = listToMaybe <$> go (dir </> "dist-latti")
  where
    go path = do
        isDir <- doesDirectoryExist path
        if isDir
            then do
                entries <- listDirectory path
                concat <$> mapM (go . (path </>)) entries
            else do
                let name = takeFileName path
                perms <- getPermissions path
                return
                    [ path
                    | name == exe || name == exe ++ ".exe"
                    , executable perms
                    , not (".o" `isSuffixOf` name)
                    ]

copyTree :: FilePath -> FilePath -> IO ()
copyTree src dst = do
    createDirectoryIfMissing True dst
    entries <- listDirectory src
    mapM_ copyEntry entries
  where
    copyEntry entry = do
        let from = src </> entry
            to = dst </> entry
        isDir <- doesDirectoryExist from
        if isDir then copyTree from to else copyFile from to

trim :: String -> String
trim = dropWhileEnd isSpace . dropWhile isSpace
