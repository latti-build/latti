{-# LANGUAGE PatternSynonyms #-}

-- | The @latti@ command line.
--
-- Deliberately small, and written from scratch with "System.Console.GetOpt":
-- cabal-install's command-line machinery is not carried over. Every command
-- takes the same options. They may appear anywhere after the command,
-- except in @run@, where they end at the program.
module Main (main) where

import Distribution.Verbosity (VerbosityLevel (..))
import Latti.Console (Console, withConsole)
import Latti.Logger (ColorChoice (..), Line, Logger, Message (..), Severity (..), consoleLogger, jsonLogger, logError, renderEnv, styledLines, terminalLogger, toTerminal)
import Lipstick (bold)
import Control.Exception (Exception (..), Handler (..), SomeAsyncException, SomeException, catches, throwIO)
import Control.Monad (unless, when)
import Data.List (intercalate)
import System.Console.GetOpt
import System.Environment (getArgs, lookupEnv)
import System.Exit (ExitCode (..), exitFailure, exitSuccess, exitWith)
import System.IO (Handle, hIsTerminalDevice, hPutStrLn, stderr, stdout)
import System.IO.Error (ioeGetErrorString, isUserError)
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
import Latti.Planning (openPlanning)
import Latti.Version (versionLine)
import Distribution.Simple.Flag (pattern Flag)

import Latti.Orchestration
import Latti.Plan (PlanFormat (..), runPlan)
import Latti.Run (runRun)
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
    , flagMessageFormat :: MessageFormat
    , flagColor :: ColorChoice
    , flagFormat :: PlanFormat
    -- ^ What @plan@ writes.
    , flagOutput :: Maybe FilePath
    -- ^ Where @plan@ writes it.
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
        , flagMessageFormat = Human
        , flagColor = ColorAuto
        , flagFormat = PlanJson
        , flagOutput = Nothing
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
        "Run up to N build actions in parallel. -j alone runs one per CPU; the default is 1."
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
        "Keep building what does not depend on a failure, instead of stopping at the first one."
    , Option
        ""
        ["offline"]
        (NoArg (\f -> Right f{flagOffline = True}))
        "Never download; fail if a package is not in the cache."
    , Option
        ""
        ["message-format"]
        (ReqArg setMessageFormat "FORMAT")
        "How messages are written: human (the default) or json, one object per line on stdout."
    , Option
        ""
        ["color"]
        (ReqArg setColor "WHEN")
        "Whether messages and help are styled: auto (the default: on a terminal, unless NO_COLOR is set), always or never."
    , Option
        ""
        ["format"]
        (ReqArg setFormat "FORMAT")
        "What plan writes: json (the default), or ninja, a build for ninja."
    , Option
        "o"
        ["output"]
        (ReqArg (\p f -> Right f{flagOutput = Just p}) "PATH")
        "Where plan writes: a file for json (the default is standard output), a directory for ninja (the default is .latti/ninja)."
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
    setMessageFormat "human" f = Right f{flagMessageFormat = Human}
    setMessageFormat "json" f = Right f{flagMessageFormat = Json}
    setMessageFormat s _ = Left ("bad message format '" ++ s ++ "': expected human or json")
    setColor "auto" f = Right f{flagColor = ColorAuto}
    setColor "always" f = Right f{flagColor = ColorAlways}
    setColor "never" f = Right f{flagColor = ColorNever}
    setColor s _ = Left ("bad color '" ++ s ++ "': expected auto, always or never")
    setFormat "json" f = Right f{flagFormat = PlanJson}
    setFormat "ninja" f = Right f{flagFormat = PlanNinja}
    setFormat s _ = Left ("bad format '" ++ s ++ "': expected json or ninja")
    setJobs Nothing f = Right f{flagJobs = Just Nothing}
    setJobs (Just s) f = case readMaybe s of
        Just n | n >= 1 -> Right f{flagJobs = Just (Just n)}
        _ -> Left ("bad number of jobs '" ++ s ++ "': expected a positive number")

-- | How messages are written (DESIGN.md §13): for a person, on stderr, or
-- as JSON for a program, on stdout, where machine-readable output belongs.
data MessageFormat = Human | Json

data Cmd = CmdBuild | CmdTest | CmdRun | CmdPlan | CmdLock | CmdUpdate

commands :: [(String, Cmd, String)]
commands =
    [ ("build", CmdBuild, "Build targets; with none, every component of every workspace package")
    , ("test", CmdTest, "Build and run test suites; with no targets, all of the project's")
    , ("run", CmdRun, "Build what a command needs, then run it in the project's environment")
    , ("plan", CmdPlan, "Write what build would run for the targets, as JSON or as a ninja build")
    , ("lock", CmdLock, "Write latti.lock for the project, solving only if there is none or it does not fit")
    , ("update", CmdUpdate, "Download the latest package index from Hackage")
    ]

-- | The help, with its headings in bold, under what latti is, as cargo
-- and uv open theirs.
usage :: [Line]
usage =
    [ plain "A build system for Haskell."
    , []
    , heading "Usage:" ++ plain " latti COMMAND [OPTIONS] [TARGET...]"
    , plain "       latti run [OPTIONS] [PROGRAM [ARGS...]]"
    , []
    , heading "Commands:"
    ]
        ++ [plain ("  " ++ pad 8 name ++ desc) | (name, _, desc) <- commands]
        ++ [ []
           , heading "Targets:"
           , plain "  PKG              every component of the workspace package PKG"
           , plain "  PKG:lib          the main library of PKG"
           , plain "  PKG:NAME         the component of PKG called NAME"
           , plain "  PKG:KIND:NAME    with KIND one of lib, flib, exe, test, bench"
           , []
           , heading "Programs, for run" ++ plain " (options go before the program; everything after it is its own):"
           , plain "  NAME             an executable of the project, else a program on the PATH"
           , plain "  PKG:KIND:NAME    an executable or test suite of the project"
           , plain "  PATH             a program named by a path, as it is"
           , plain "  (none)           the only executable of the current package or project"
           , []
           , heading "Options:"
           ]
        -- usageInfo's first line is the heading it is given.
        ++ map plain (drop 1 (lines (usageInfo "" options)))
  where
    pad n s = s ++ replicate (n - length s) ' '
    heading s = [(bold, s)]
    plain s = [(mempty, s)]

printUsage :: ColorChoice -> Handle -> IO ()
printUsage choice h = do
    env <- renderEnv choice h
    hPutStrLn h (toTerminal env usage)

------------------------------------------------------------------------------
-- Main

main :: IO ()
main = do
    args <- getArgs
    case args of
        [] -> printUsage ColorAuto stderr >> exitFailure
        (cmdName : rest)
            | cmdName `elem` ["-h", "--help", "help"] -> printUsage ColorAuto stdout
            | cmdName == "--version" -> putStrLn versionLine
            | otherwise -> case [c | (n, c, _) <- commands, n == cmdName] of
                [cmd] -> runCmd cmd rest
                _ -> failWith ColorAuto ("unknown command '" ++ cmdName ++ "'. Commands: " ++ intercalate ", " [n | (n, _, _) <- commands])

failWith :: ColorChoice -> String -> IO a
failWith choice msg = failWithAll choice [msg]

-- | Several errors, one line each, rendered as the logger renders an
-- error, then the usage hint once.
failWithAll :: ColorChoice -> [String] -> IO a
failWithAll choice msgs = do
    env <- renderEnv choice stderr
    mapM_ (hPutStrLn stderr . toTerminal env . styledLines . Text Error) msgs
    hPutStrLn stderr "Run 'latti --help' for usage."
    exitFailure

runCmd :: Cmd -> [String] -> IO ()
runCmd cmd args = do
    -- run's options end at the program, whose arguments are its own.
    let ordering = case cmd of
            CmdRun -> RequireOrder
            _ -> Permute
        (updates, positional, errs) = getOpt ordering options args
        parsed = foldl (>>=) (Right defaultFlags) updates
        -- The errors honour --color when it was given right.
        choice = either (const ColorAuto) flagColor parsed
    -- getOpt ends each message with a newline.
    unless (null errs) $ failWithAll choice (map (filter (/= '\n')) errs)
    flags <- either (failWith choice) pure parsed
    when (flagHelp flags) $ printUsage (flagColor flags) stdout >> exitSuccess
    when (flagVersion flags) $ putStrLn versionLine >> exitSuccess

    live <- hasLiveArea flags cmd
    let withLogger body = case flagMessageFormat flags of
            Json -> jsonLogger stdout (threshold flags) >>= \logger -> body logger Nothing
            Human
                | live -> do
                    env <- renderEnv (flagColor flags) stderr
                    withConsole stderr env $ \con -> body (consoleLogger con (threshold flags)) (Just con)
                | otherwise -> terminalLogger stderr (flagColor flags) (threshold flags) >>= \logger -> body logger Nothing
    withLogger $ \logger console -> withTopHandler logger $ runWith logger console flags cmd positional

-- | Whether a build shows its progress in a live area at the bottom of
-- the terminal (DESIGN.md §13, "Terminal output"): for build and test,
-- when stderr is a terminal that moves its cursor, the messages are for a
-- person, and neither -q, which wants only what matters, nor -v, which
-- wants everything as it comes, is given.
hasLiveArea :: Flags -> Cmd -> IO Bool
hasLiveArea flags cmd = do
    tty <- hIsTerminalDevice stderr
    term <- lookupEnv "TERM"
    let human = case flagMessageFormat flags of
            Human -> True
            Json -> False
        building = case cmd of
            CmdBuild -> True
            CmdTest -> True
            _ -> False
    pure (tty && term /= Just "dumb" && human && building && not (flagQuiet flags) && flagVerbose flags == 0)

-- | Every exception that ends a run is shown once, through the logger, at
-- 'Error', and the exit code is 1 (DESIGN.md §13). An exit code thrown as
-- an exception, and an interrupt, pass through.
withTopHandler :: Logger -> IO a -> IO a
withTopHandler logger act =
    act
        `catches` [ Handler (\e -> throwIO (e :: ExitCode))
                  , Handler (\e -> throwIO (e :: SomeAsyncException))
                  , Handler $ \e -> do
                        logError logger (message e)
                        exitWith (ExitFailure 1)
                  ]
  where
    message :: SomeException -> String
    message e = case fromException e of
        Just ioe | isUserError ioe -> ioeGetErrorString ioe
        _ -> displayException e

-- | What the terminal shows: warnings and errors with -q, what latti is
-- doing with -v, the status messages in between by default.
threshold :: Flags -> Severity
threshold flags
    | flagQuiet flags = Warning
    | flagVerbose flags > 0 = Debug
    | otherwise = Info

runWith :: Logger -> Maybe Console -> Flags -> Cmd -> [String] -> IO ()
runWith logger console flags cmd positional = do
    let failWith' = failWith (flagColor flags)
    defaults <- defaultProjectConfig
    let cliConfig = defaults <> flagsToConfig flags

    case cmd of
        CmdUpdate -> do
            unless (null positional) $ failWith' "update takes no arguments"
            projectConfigWithSolverRepoContext
                logger
                (projectConfigShared cliConfig)
                (projectConfigBuildOnly cliConfig)
                (updateIndex logger)
        _ -> do
            case cmd of
                CmdLock | not (null positional) -> failWith' "lock takes no targets"
                _ -> pure ()
            targets <- case cmd of
                CmdRun -> pure []
                _ -> either failWith' pure (traverse parseTarget positional)
            root <- findProjectRoot
            let distDirLayout = defaultDistDirLayout root Nothing Nothing
            planning <- openPlanning logger distDirLayout
            (projectConfig, localPackages) <- rebuildProjectConfig logger distDirLayout planning cliConfig
            ctx <- mkBaseContext logger distDirLayout projectConfig localPackages planning
            let opts =
                    Options
                        { optDryRun = flagDryRun flags
                        , optLocked = flagLocked flags
                        , optVerbose = flagVerbose flags > 0
                        , optTargets = targets
                        , optConsole = console
                        }
            case cmd of
                CmdRun -> runRun logger ctx opts $ case positional of
                    [] -> Nothing
                    program : programArgs -> Just (program, programArgs)
                CmdTest -> runCommand logger ctx Test opts
                CmdPlan -> runPlan logger ctx opts (flagFormat flags) (flagOutput flags)
                CmdLock -> runCommand logger ctx Lock opts
                _ -> runCommand logger ctx Build opts

-- | How chatty the tools latti runs are (DESIGN.md §13): -vv makes them
-- verbose, -q makes them quiet (@ghc -v0@, which keeps the warnings), and
-- nothing else changes them.
toolVerbosity :: Flags -> VerbosityLevel
toolVerbosity flags
    | flagQuiet flags = Silent
    | flagVerbose flags >= 2 = Deafening
    | otherwise = Normal

-- | The command-line layer of the configuration. With
-- 'defaultProjectConfig' under it, it goes on top of the project file.
flagsToConfig :: Flags -> ProjectConfig
flagsToConfig flags =
    mempty
        { projectConfigShared =
            mempty
                { projectConfigHcPath = maybe mempty Flag (flagCompiler flags)
                }
        , projectConfigBuildOnly =
            mempty
                { projectConfigVerbosity = Flag (toolVerbosity flags)
                , projectConfigNumJobs = maybe mempty Flag (flagJobs flags)
                , projectConfigKeepGoing = if flagKeepGoing flags then Flag True else mempty
                , projectConfigOfflineMode = if flagOffline flags then Flag True else mempty
                }
        }
