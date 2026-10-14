-- | Contravariant logging (@DESIGN.md@ §13).
--
-- A 'Logger' is co-log-core's 'LogAction' over 'Message'. Code that has
-- something to say takes a 'Logger' and emits; it never decides whether,
-- where or how the message is shown. That is the sink's business, and the
-- sink is built once, in @Main@, from the command line: 'terminalLogger'
-- drops messages below a 'Severity' and formats the rest. Sinks compose
-- with '<>', so a build log is @logger <> fileLogger@, and a sink that
-- renders JSON or holds a package's output until it fails changes nothing
-- in the code that emits.
--
-- The severities are co-log-core's four. There is no notice level: what
-- cabal calls @notice@ is 'Info' here, what it calls @info@ and @debug@ is
-- 'Debug', and 'Error' is emitted only by the handler at the top, which
-- renders the one exception that ends a run.
module Latti.Logger (
    -- * The logger
    Logger,
    Message (..),
    Severity (..),
    severity,

    -- * Emitting
    logDebug,
    logInfo,
    logWarn,
    logError,

    -- * Sinks
    terminalLogger,
    handleLogger,
    nullLogger,
    quieter,
    render,

    -- * Combinators, from co-log-core
    LogAction (..),
    cfilter,
    cmap,
    (<&),
) where

import Colog.Core (LogAction (..), Severity (..), cfilter, cmap, (<&))
import Control.Concurrent.MVar (newMVar, withMVar)
import Control.Monad (when)
import Data.List (dropWhileEnd)
import System.IO (BufferMode (..), Handle, hFlush, hGetBuffering, hPutStr, hSetBuffering)

type Logger = LogAction IO Message

-- | What is said. A sum type, so that Lattice's own code can report typed
-- events (a plan summary, a lock that changed, a build failure) that a sink
-- renders as it sees fit; 'Text' is the constructor for inherited code,
-- which has only a string to offer.
data Message
    = Text Severity String
    deriving (Eq, Show)

severity :: Message -> Severity
severity (Text s _) = s

logDebug, logInfo, logWarn, logError :: Logger -> String -> IO ()
logDebug logger = (logger <&) . Text Debug
logInfo logger = (logger <&) . Text Info
logWarn logger = (logger <&) . Text Warning
logError logger = (logger <&) . Text Error

-- | A message for a human, without its final newline. One line per message
-- where the message is one line; a multi-line message keeps its lines.
-- Warnings and errors say so; nothing else is prefixed.
render :: Message -> String
render (Text sev msg) = prefix sev ++ dropWhileEnd (== '\n') msg
  where
    prefix Warning = "Warning: "
    prefix Error = "Error: "
    prefix _ = ""

-- | Everything at or above the severity, rendered to the handle. Each
-- message is one write under a lock, so the lines of concurrent build
-- threads do not interleave, and the handle is flushed after each, so a
-- message is on screen before the process it announces starts.
terminalLogger :: Handle -> Severity -> IO Logger
terminalLogger h threshold = do
    -- A terminal's stderr is unbuffered, which writes a message character
    -- by character; each message is flushed as a whole below anyway.
    mode <- hGetBuffering h
    when (mode == NoBuffering) $ hSetBuffering h LineBuffering
    cfilter ((>= threshold) . severity) <$> handleLogger h

-- | Everything, rendered to the handle, with the same locking and flushing
-- as 'terminalLogger'. A build log is one of these on the log file.
handleLogger :: Handle -> IO Logger
handleLogger h = do
    lock <- newMVar ()
    pure $ LogAction $ \msg -> withMVar lock $ \() -> do
        hPutStr h (render msg ++ "\n")
        hFlush h

-- | Drops everything.
nullLogger :: Logger
nullLogger = mempty

-- | The same logger, one step less loud: a warning becomes information,
-- information becomes debugging detail. For a sub-step whose chatter is not
-- the user's concern at the default level, such as probing for optional
-- programs. cabal's @lessVerbose@, as a contravariant map.
quieter :: Logger -> Logger
quieter = cmap demote
  where
    demote (Text sev msg) = Text (lower sev) msg
    lower Warning = Info
    lower Info = Debug
    lower sev = sev
