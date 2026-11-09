{-# LANGUAGE CPP #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | Child processes (@DESIGN.md@ §13).
--
-- Every process latti starts goes through 'runProcess' or
-- 'runProcessWith'. Where the process's streams go is a 'Stdio', a value
-- passed beside the 'Logger' and never kept inside it: the logger says what
-- latti has to say, the 'Stdio' says where the child's output lands. A
-- process started during a build is 'detached': it never inherits stdin,
-- and its stdout and stderr go to one handle, so a log keeps the order the
-- process wrote in. A test run is the exception: it writes to the
-- terminal ('terminal'), one at a time. Only @latti run@ also hands a
-- process stdin.
--
-- The spawn site never closes a handle it was given. The caller that
-- opened the handle closes it, which is what lets one build log receive
-- every process of a package's build.
module Latti.Process (
    -- * Where a child's streams go
    Stdio (..),
    detached,
    terminal,
    inherit,
    Lines (..),
    piped,

    -- * Running
    runProcess,
    runProcessWith,

    -- * Build logs
    withBuildLog,
    withLogFile,
) where

import Control.Concurrent.Async (concurrently_)
import Control.Concurrent.MVar (newMVar, withMVar)
import Control.Exception (bracket)
import qualified Data.ByteString.Char8 as BS8
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import System.Exit (ExitCode (..))
import System.IO (Handle, IOMode (WriteMode), hFlush, hIsEOF, hPutStr, withFile)
import System.Process (
    CmdSpec (..),
    CreateProcess (..),
    StdStream (..),
    cleanupProcess,
    createProcess_,
    showCommandForUser,
    waitForProcess,
 )

import Latti.Logger

-- | The three streams of a child process.
data Stdio = Stdio
    { stdioIn :: StdStream
    , stdioOut :: StdStream
    , stdioErr :: StdStream
    , stdioLines :: Maybe Lines
    -- ^ Read stdout and stderr through pipes, a line at a time, instead.
    }

-- | What to do with each line a process writes, without its newline:
-- for the live area of the terminal (@DESIGN.md@ §13, "Terminal output").
-- GHC writes its progress to stdout and its diagnostics to stderr, so the
-- two are told apart by the stream. Each stream is read by a thread of its
-- own, so the order of two lines from different streams is the order they
-- were read in.
data Lines = Lines
    { linesOut :: String -> IO ()
    , linesErr :: String -> IO ()
    }

-- | No stdin; stdout and stderr read a line at a time.
piped :: Lines -> Stdio
piped ls = Stdio{stdioIn = NoStream, stdioOut = CreatePipe, stdioErr = CreatePipe, stdioLines = Just ls}

-- | No stdin; stdout and stderr both to the handle, in the order the
-- process writes them. For every process a build starts.
detached :: Handle -> Stdio
detached h = Stdio{stdioIn = NoStream, stdioOut = UseHandle h, stdioErr = UseHandle h, stdioLines = Nothing}

-- | No stdin; stdout and stderr as latti has them. For a process whose
-- output is the user's to read, such as a test suite.
terminal :: Stdio
terminal = Stdio{stdioIn = NoStream, stdioOut = Inherit, stdioErr = Inherit, stdioLines = Nothing}

-- | The terminal, as latti has it. For @latti run@ and nothing else.
inherit :: Stdio
inherit = Stdio{stdioIn = Inherit, stdioOut = Inherit, stdioErr = Inherit, stdioLines = Nothing}

-- | Run a process with its streams as the 'Stdio' says, and wait for it.
-- The command is logged at 'Debug', and so is a failing exit code; the
-- caller decides what a failure means.
runProcess :: Logger -> Stdio -> CreateProcess -> IO ExitCode
runProcess logger Stdio{stdioIn, stdioOut, stdioErr, stdioLines} cp = case stdioLines of
    Nothing -> fst <$> runProcessWith logger cp{std_in = stdioIn, std_out = stdioOut, std_err = stdioErr} (\_ _ _ -> pure ())
    Just Lines{linesOut, linesErr} ->
        fst <$> runProcessWith logger cp{std_in = stdioIn, std_out = CreatePipe, std_err = CreatePipe} (\_ mOut mErr -> concurrently_ (each linesOut mOut) (each linesErr mErr))
  where
    each f = maybe (pure ()) (readLines f)

-- | Every line of the handle, to its end: decoded as UTF-8, replacing what
-- is not, since a compiler's output is not always text, and without the
-- carriage return a Windows program ends its lines with.
readLines :: (String -> IO ()) -> Handle -> IO ()
readLines f h = go
  where
    go = do
        eof <- hIsEOF h
        if eof
            then pure ()
            else do
                l <- BS8.hGetLine h
                f (T.unpack (T.dropWhileEnd (== '\r') (decodeUtf8With lenientDecode l)))
                go

-- | Run a process with the streams the 'CreateProcess' asks for, and run
-- the body while it runs, with whatever pipes were asked for; then wait.
-- For the callers that talk to the process, such as capturing its output.
runProcessWith ::
    Logger ->
    CreateProcess ->
    (Maybe Handle -> Maybe Handle -> Maybe Handle -> IO a) ->
    IO (ExitCode, a)
runProcessWith logger cp body = do
    logDebug logger (describe cp)
    -- What latti wrote to a handle must be in the file before the child
    -- writes to the same file through its own descriptor.
    flushGiven (std_out cp)
    flushGiven (std_err cp)
    -- 'createProcess_', not 'createProcess': the latter closes the handles
    -- it was given, and they are the caller's.
    (code, a) <- bracket (createProcess_ "latti" (withJob cp)) cleanupProcess $ \(mIn, mOut, mErr, ph) -> do
        a <- body mIn mOut mErr
        code <- waitForProcess ph
        pure (code, a)
    case code of
        ExitFailure n -> logDebug logger (command cp ++ " exited with " ++ show n)
        ExitSuccess -> pure ()
    pure (code, a)
  where
    flushGiven (UseHandle h) = hFlush h
    flushGiven _ = pure ()

describe :: CreateProcess -> String
describe cp =
    "Running: " ++ shown ++ maybe "" (\d -> " (in " ++ d ++ ")") (cwd cp)
  where
    shown = case cmdspec cp of
        ShellCommand sh -> sh
        RawCommand path args -> showCommandForUser path args

command :: CreateProcess -> String
command cp = case cmdspec cp of
    ShellCommand sh -> sh
    RawCommand path _ -> path

-- | On Windows, put the child in a job, so that ending it ends what it
-- started too (GHC starts the linker, Setup starts GHC). Elsewhere a
-- process group does this already.
withJob :: CreateProcess -> CreateProcess
#if defined(mingw32_HOST_OS)
withJob cp = cp{use_process_jobs = True}
#else
withJob = id
#endif

-- | Run the body with the logger fanned out to the file as well, and a
-- 'Stdio' that sends child processes to the same file. The file is
-- written anew and closed when the body ends. One body writes a file at a
-- time: GHC's runtime refuses a second writer.
withBuildLog :: Logger -> FilePath -> (Logger -> Stdio -> IO a) -> IO a
withBuildLog logger path body = withLogFile logger path (\logger' h _ -> body logger' (detached h))

-- | Run the body with the logger fanned out to the file as well, the
-- file's handle, and a function that writes a line to it under the same
-- lock as the logger, for a process read a line at a time ('Lines'). The
-- file is written anew and closed when the body ends.
withLogFile :: Logger -> FilePath -> (Logger -> Handle -> (String -> IO ()) -> IO a) -> IO a
withLogFile logger path body =
    withFile path WriteMode $ \h -> do
        lock <- newMVar ()
        let line s = withMVar lock $ \() -> hPutStr h (s ++ "\n") >> hFlush h
        body (logger <> LogAction (line . render)) h line
