{-# LANGUAGE NamedFieldPuns #-}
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
    PlanReport (..),
    PlanUnit (..),
    LockReport (..),
    LockOutcome (..),
    Severity (..),
    severity,

    -- * Emitting
    logDebug,
    logInfo,
    logWarn,
    logError,

    -- * Sinks
    terminalLogger,
    jsonLogger,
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
import Data.List (dropWhileEnd, intercalate)
import System.IO (BufferMode (..), Handle, hFlush, hGetBuffering, hPutStr, hSetBuffering)

import Distribution.Client.Utils.Json (Value (..), encodeToString, object, (.=))

type Logger = LogAction IO Message

-- | What is said. 'Text' is for inherited code, which has only a string to
-- offer; the other constructors are Lattice's own events, which a sink
-- renders as it sees fit: the terminal as the lines below, the JSON sink
-- as one object each, with their fields.
data Message
    = Text Severity String
    | -- | What a run will build, or would.
      PlanEvent PlanReport
    | -- | What happened to the lock file.
      LockEvent LockReport
    deriving (Eq, Show)

-- | The plan as the user sees it: the units to build, in order, each with
-- the reason it needs building. No units means everything is up to date.
data PlanReport = PlanReport
    { planDryRun :: Bool
    , planCompiler :: String
    -- ^ The compiler id, @ghc-9.12.2@.
    , planOptimisation :: String
    -- ^ The optimisation level, @0@, @1@ or @2@.
    , planVerbose :: Bool
    -- ^ Whether the units carry their stanzas and steps (@-v@); when not,
    -- the terminal says how to ask for them.
    , planUnits :: [PlanUnit]
    }
    deriving (Eq, Show)

data PlanUnit = PlanUnit
    { unitPackage :: String
    -- ^ The package id.
    , unitComponent :: Maybe String
    -- ^ The component, or @setup@, of a per-component unit; 'Nothing' for a
    -- per-package unit, which has 'unitTargets' instead.
    , unitTargets :: [String]
    , unitStanzas :: String
    -- ^ The enabled stanzas of a per-package unit, as rendered, or empty.
    , unitFlags :: String
    -- ^ The flags that differ from their defaults, as rendered, or empty.
    , unitReason :: String
    -- ^ Why it is built: @first run@, @file X changed@, ...
    , unitSteps :: [String]
    -- ^ What building it consists of, by step name, in order
    -- ('Latti.Analysis.unitSteps'): @unpack@, @configure@, @build@,
    -- @register@, @test@, ...
    }
    deriving (Eq, Show)

data LockReport = LockReport
    { lockReportFile :: FilePath
    , lockReportOutcome :: LockOutcome
    , lockReportPackages :: Int
    -- ^ How many packages the lock holds.
    , lockReportChanges :: [String]
    -- ^ For a lock that changed, one line per change, as rendered.
    }
    deriving (Eq, Show)

data LockOutcome = LockCreated | LockUpdated | LockWouldBeCreated | LockWouldChange
    deriving (Eq, Show)

severity :: Message -> Severity
severity (Text s _) = s
severity (PlanEvent _) = Info
severity (LockEvent _) = Info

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
render (PlanEvent PlanReport{planDryRun, planCompiler, planOptimisation, planVerbose, planUnits})
    | null planUnits = "Up to date"
    | otherwise =
        intercalate "\n" $
            ("Build profile: -w " ++ planCompiler ++ " -O" ++ planOptimisation)
                : ("In order, the following " ++ (if planDryRun then "would" else "will") ++ " be built" ++ hint ++ ":")
                : map unit planUnits
  where
    hint = if planVerbose then "" else " (use -v for more details)"
    unit PlanUnit{unitPackage, unitComponent, unitTargets, unitStanzas, unitFlags, unitReason, unitSteps} =
        unwords $
            filter
                (not . null)
                [ " -"
                , unitPackage
                , case unitComponent of
                    Just component -> "(" ++ component ++ ")"
                    Nothing -> targets ++ unitStanzas
                , unitFlags
                , "(" ++ unitReason ++ ")"
                , if planVerbose && not (null unitSteps) then "[" ++ intercalate ", " unitSteps ++ "]" else ""
                ]
      where
        targets
            | null unitTargets = ""
            | otherwise = "(" ++ intercalate ", " unitTargets ++ ")"
render (LockEvent LockReport{lockReportFile, lockReportOutcome, lockReportPackages, lockReportChanges}) =
    case lockReportOutcome of
        LockCreated -> created "created"
        LockWouldBeCreated -> created "would be created"
        LockUpdated -> changed "updated"
        LockWouldChange -> changed "would change"
  where
    created what = lockReportFile ++ " " ++ what ++ ", with " ++ show lockReportPackages ++ " packages."
    changed what = intercalate "\n" ((lockReportFile ++ " " ++ what ++ ":") : map ("  " ++) lockReportChanges)

-- | A message as one JSON object, for @--message-format json@: a
-- @"type"@ field says which, and the fields of a typed event are its own.
json :: Message -> Value
json (Text sev msg) =
    object ["type" .= String "message", "severity" .= String (level sev), "text" .= String (dropWhileEnd (== '\n') msg)]
  where
    level Debug = "debug"
    level Info = "info"
    level Warning = "warning"
    level Error = "error"
json (PlanEvent PlanReport{planDryRun, planCompiler, planOptimisation, planUnits}) =
    object
        [ "type" .= String "plan"
        , "dry-run" .= planDryRun
        , "compiler" .= String planCompiler
        , "optimisation" .= String planOptimisation
        , "units" .= map unit planUnits
        ]
  where
    unit PlanUnit{unitPackage, unitComponent, unitTargets, unitStanzas, unitFlags, unitReason, unitSteps} =
        object
            [ "package" .= String unitPackage
            , "component" .= maybe Null String unitComponent
            , "targets" .= map String unitTargets
            , "stanzas" .= String unitStanzas
            , "flags" .= String unitFlags
            , "reason" .= String unitReason
            , "steps" .= map String unitSteps
            ]
json (LockEvent LockReport{lockReportFile, lockReportOutcome, lockReportPackages, lockReportChanges}) =
    object
        [ "type" .= String "lock"
        , "file" .= String lockReportFile
        , "outcome" .= String outcome
        , "packages" .= lockReportPackages
        , "changes" .= map String lockReportChanges
        ]
  where
    outcome = case lockReportOutcome of
        LockCreated -> "created"
        LockUpdated -> "updated"
        LockWouldBeCreated -> "would-create"
        LockWouldChange -> "would-change"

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

-- | Everything at or above the severity, one JSON object per line
-- (@--message-format json@). Locked and flushed like 'terminalLogger'.
jsonLogger :: Handle -> Severity -> IO Logger
jsonLogger h threshold = cfilter ((>= threshold) . severity) <$> lineLogger (encodeToString . json) h

-- | Everything, rendered to the handle, with the same locking and flushing
-- as 'terminalLogger'. A build log is one of these on the log file.
handleLogger :: Handle -> IO Logger
handleLogger = lineLogger render

lineLogger :: (Message -> String) -> Handle -> IO Logger
lineLogger shown h = do
    lock <- newMVar ()
    pure $ LogAction $ \msg -> withMVar lock $ \() -> do
        hPutStr h (shown msg ++ "\n")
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
    demote msg = msg
    lower Warning = Info
    lower Info = Debug
    lower sev = sev
