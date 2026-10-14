{-# LANGUAGE PatternSynonyms #-}

-- | The @latti@ command line.
--
-- Deliberately small, and written from scratch with "System.Console.GetOpt":
-- cabal-install's command-line machinery is not carried over. Every command
-- takes the same options, and options may appear anywhere after the command.
module Main (main) where

import Control.Monad (unless, when)
import Data.List (intercalate)
import System.Console.GetOpt
import System.Environment (getArgs)
import System.Exit (exitFailure, exitSuccess)
import System.IO (hPutStr, hPutStrLn, stderr)
import Text.Read (readMaybe)

import Distribution.Client.DistDirLayout (defaultDistDirLayout)
import Distribution.Client.ProjectConfig (
    ProjectConfig (..),
    ProjectConfigBuildOnly (..),
    ProjectConfigShared (..),
    defaultProjectConfig,
    findProjectRoot,
    projectConfigWithSolverRepoContext,
 )
import Distribution.Client.ProjectPlanning (rebuildProjectConfig)
import Distribution.Client.Version (cabalInstallVersion)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Flag (pattern Flag)
import Distribution.Simple.Utils (topHandler)
import Distribution.Verbosity (
    VerbosityFlags,
    deafening,
    defaultVerbosityHandles,
    mkVerbosity,
    normal,
    silent,
    verbose,
 )

import Latti.Orchestration
import Latti.Update (updateIndex)

------------------------------------------------------------------------------
-- Options

data Flags = Flags
    { flagQuiet :: Bool
    , flagVerbose :: Int
    -- ^ How many times @-v@ was given.
    , flagJobs :: Maybe (Maybe Int)
    -- ^ @Nothing@: not given (one job). @Just Nothing@: @-j@ alone, one job
    -- per CPU.
    , flagCompiler :: Maybe FilePath
    , flagDryRun :: Bool
    , flagLocked :: Bool
    , flagKeepGoing :: Bool
    , flagOffline :: Bool
    , flagHelp :: Bool
    , flagVersion :: Bool
    }

defaultFlags :: Flags
defaultFlags =
    Flags
        { flagQuiet = False
        , flagVerbose = 0
        , flagJobs = Nothing
        , flagCompiler = Nothing
        , flagDryRun = False
        , flagLocked = False
        , flagKeepGoing = False
        , flagOffline = False
        , flagHelp = False
        , flagVersion = False
        }

type Update = Flags -> Either String Flags

options :: [OptDescr Update]
options =
    [ Option
        "v"
        ["verbose"]
        (NoArg (\f -> Right f{flagVerbose = flagVerbose f + 1}))
        "Say what latti is doing. -vv also makes the tools it runs verbose."
    , Option
        "q"
        ["quiet"]
        (NoArg (\f -> Right f{flagQuiet = True}))
        "Say nothing but warnings and errors."
    , Option
        "j"
        ["jobs"]
        (OptArg setJobs "N")
        "Build up to N packages in parallel. -j alone uses one job per CPU; the default is 1."
    , Option
        "w"
        ["with-compiler"]
        (ReqArg (\p f -> Right f{flagCompiler = Just p}) "PATH")
        "Use this GHC, overriding with-compiler: in cabal.project."
    , Option
        ""
        ["dry-run"]
        (NoArg (\f -> Right f{flagDryRun = True}))
        "Show what would be built, and stop."
    , Option
        ""
        ["locked"]
        (NoArg (\f -> Right f{flagLocked = True}))
        "Fail if latti.lock is missing or would change, instead of writing it."
    , Option
        ""
        ["keep-going"]
        (NoArg (\f -> Right f{flagKeepGoing = True}))
        "Keep building other packages after one fails."
    , Option
        ""
        ["offline"]
        (NoArg (\f -> Right f{flagOffline = True}))
        "Never download; fail if a package is not in the cache."
    , Option
        "h"
        ["help"]
        (NoArg (\f -> Right f{flagHelp = True}))
        "Show this help."
    , Option
        ""
        ["version"]
        (NoArg (\f -> Right f{flagVersion = True}))
        "Show the version."
    ]
  where
    setJobs Nothing f = Right f{flagJobs = Just Nothing}
    setJobs (Just s) f = case readMaybe s of
        Just n | n >= 1 -> Right f{flagJobs = Just (Just n)}
        _ -> Left ("bad number of jobs '" ++ s ++ "': expected a positive number")

data Cmd = CmdBuild | CmdTest | CmdLock | CmdUpdate

commands :: [(String, Cmd, String)]
commands =
    [ ("build", CmdBuild, "Build targets; with none, every component of every project package")
    , ("test", CmdTest, "Build and run test suites; with no targets, all of the project's")
    , ("lock", CmdLock, "Write latti.lock for the project, solving only if there is none")
    , ("update", CmdUpdate, "Download the latest package index from Hackage")
    ]

usage :: String
usage =
    unlines
        ( [ "Usage: latti COMMAND [OPTIONS] [TARGET...]"
          , ""
          , "Commands:"
          ]
            ++ ["  " ++ pad 8 name ++ desc | (name, _, desc) <- commands]
            ++ [ ""
               , "Targets:"
               , "  PKG              every component of the project package PKG"
               , "  PKG:lib          the main library of PKG"
               , "  PKG:NAME         the component of PKG called NAME"
               , "  PKG:KIND:NAME    with KIND one of lib, flib, exe, test, bench"
               , ""
               ]
        )
        ++ usageInfo "Options:" options
  where
    pad n s = s ++ replicate (n - length s) ' '

------------------------------------------------------------------------------
-- Main

main :: IO ()
-- Every exception is shown as a plain message; none gets a call stack.
main = topHandler (const True) $ do
    args <- getArgs
    case args of
        [] -> hPutStr stderr usage >> exitFailure
        (cmdName : rest)
            | cmdName `elem` ["-h", "--help", "help"] -> putStr usage
            | cmdName == "--version" -> putStrLn ("latti " ++ prettyShow cabalInstallVersion)
            | otherwise -> case [c | (n, c, _) <- commands, n == cmdName] of
                [cmd] -> runCmd cmd rest
                _ -> failWith ("unknown command '" ++ cmdName ++ "'. Commands: " ++ intercalate ", " [n | (n, _, _) <- commands])

failWith :: String -> IO a
failWith msg = do
    hPutStrLn stderr ("latti: " ++ msg)
    hPutStrLn stderr "Run 'latti --help' for usage."
    exitFailure

runCmd :: Cmd -> [String] -> IO ()
runCmd cmd args = do
    let (updates, positional, errs) = getOpt Permute options args
    unless (null errs) $ failWith (concatMap (filter (/= '\n')) errs)
    flags <- either failWith pure (foldl (>>=) (Right defaultFlags) updates)
    when (flagHelp flags) $ putStr usage >> exitSuccess
    when (flagVersion flags) $ putStrLn ("latti " ++ prettyShow cabalInstallVersion) >> exitSuccess

    let verbosity = mkVerbosity defaultVerbosityHandles (verbosityOf flags)
    defaults <- defaultProjectConfig
    let cliConfig = defaults <> flagsToConfig flags

    case cmd of
        CmdUpdate -> do
            unless (null positional) $ failWith "update takes no arguments"
            projectConfigWithSolverRepoContext
                verbosity
                (projectConfigShared cliConfig)
                (projectConfigBuildOnly cliConfig)
                (updateIndex verbosity)
        _ -> do
            case cmd of
                CmdLock | not (null positional) -> failWith "lock takes no targets"
                _ -> pure ()
            targets <- either failWith pure (traverse parseTarget positional)
            root <- findProjectRoot
            let distDirLayout = defaultDistDirLayout root Nothing Nothing
            (projectConfig, localPackages) <- rebuildProjectConfig verbosity distDirLayout cliConfig
            ctx <- mkBaseContext verbosity distDirLayout projectConfig localPackages
            let command = case cmd of
                    CmdTest -> Test
                    CmdLock -> Lock
                    _ -> Build
            runCommand verbosity ctx command Options{optDryRun = flagDryRun flags, optLocked = flagLocked flags, optTargets = targets}

-- | Until the inherited code takes a logger (PLAN.md, "Before M0: logging"),
-- the flags are mapped onto cabal's levels.
verbosityOf :: Flags -> VerbosityFlags
verbosityOf flags
    | flagQuiet flags = silent
    | flagVerbose flags == 0 = normal
    | flagVerbose flags == 1 = verbose
    | otherwise = deafening

-- | The command-line layer of the configuration. It goes on top of the
-- project file, which goes on top of 'defaultProjectConfig'.
flagsToConfig :: Flags -> ProjectConfig
flagsToConfig flags =
    mempty
        { projectConfigShared =
            mempty
                { projectConfigHcPath = maybe mempty Flag (flagCompiler flags)
                }
        , projectConfigBuildOnly =
            mempty
                { projectConfigVerbosity = Flag (verbosityOf flags)
                , projectConfigNumJobs = maybe mempty Flag (flagJobs flags)
                , projectConfigKeepGoing = if flagKeepGoing flags then Flag True else mempty
                , projectConfigOfflineMode = if flagOffline flags then Flag True else mempty
                }
        }
