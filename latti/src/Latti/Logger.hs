{-# LANGUAGE NamedFieldPuns #-}
-- | Contravariant logging (@DESIGN.md@ §13).
--
-- A 'Logger' is co-log-core's 'LogAction' over 'Message'. Code that has
-- something to say takes a 'Logger' and emits; it never decides whether,
-- where or how the message is shown. That is the sink's business, and the
-- sink is built once, in @Main@, from the command line: 'terminalLogger'
-- drops messages below a 'Severity' and styles the rest for the terminal
-- (@DESIGN.md@ §13, "Terminal output"). Sinks compose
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
    Status (..),
    PlanReport (..),
    PlanUnit (..),
    FinishedReport (..),
    LockReport (..),
    LockOutcome (..),
    Severity (..),
    severity,

    -- * Emitting
    logDebug,
    logInfo,
    logWarn,
    logError,
    logStatus,
    logStatusBecause,

    -- * Sinks
    terminalLogger,
    consoleLogger,
    ColorChoice (..),
    renderEnv,
    Line,
    styledLines,
    toTerminal,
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
import Data.Char (toLower)
import Data.List (dropWhileEnd, intercalate, isPrefixOf)
import qualified Data.Text as T
import Lipstick (ColorProfile (..), Inline, Mod, RenderEnv, bold, defaultRenderEnv, envProfile, envWidth, faint, fg, fromInline, green, red, toAnsiLines, yellow)
import qualified Lipstick
import Lipstick.Terminal (detectProfile, profileFromEnv)

import Latti.Console (Console, consoleEnv, printAbove)
import System.Environment (getEnvironment)
import System.IO (BufferMode (..), Handle, hFlush, hGetBuffering, hPutStr, hSetBuffering)

import Distribution.Client.Utils.Json (Value (..), encodeToString, object, (.=))

type Logger = LogAction IO Message

-- | What is said. 'Text' is for inherited code, which has only a string to
-- offer; the other constructors are Lattice's own events, which a sink
-- renders as it sees fit: the terminal as the lines below, the JSON sink
-- as one object each, with their fields.
data Message
    = Text Severity String
    | -- | Something latti has started or finished doing to a package, such
      -- as downloading or building it: the status, the package id and,
      -- for a unit it builds, why.
      StatusEvent Status String (Maybe String)
    | -- | What a run will build, or would.
      PlanEvent PlanReport
    | -- | A build that built something, done.
      FinishedEvent FinishedReport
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

-- | How a build that built something went: how many units, in how long,
-- with which compiler and optimisation, the profile 'PlanReport' names.
data FinishedReport = FinishedReport
    { finishedUnits :: Int
    , finishedSeconds :: Double
    , finishedCompiler :: String
    , finishedOptimisation :: String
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

-- | The statuses of 'StatusEvent', rendered as their verbs.
data Status = Downloading | Downloaded | Building
    deriving (Eq, Show, Enum, Bounded)

data LockOutcome = LockCreated | LockUpdated | LockWouldBeCreated | LockWouldChange
    deriving (Eq, Show)

severity :: Message -> Severity
severity (Text s _) = s
severity (StatusEvent{}) = Info
severity (PlanEvent _) = Info
severity (FinishedEvent _) = Info
severity (LockEvent _) = Info

logDebug, logInfo, logWarn, logError :: Logger -> String -> IO ()
logDebug logger = (logger <&) . Text Debug
logInfo logger = (logger <&) . Text Info
logWarn logger = (logger <&) . Text Warning
logError logger = (logger <&) . Text Error

logStatus :: Logger -> Status -> String -> IO ()
logStatus logger status subject = logger <& StatusEvent status subject Nothing

-- | A status with the reason for it: why a unit builds.
logStatusBecause :: Logger -> Status -> String -> String -> IO ()
logStatusBecause logger status subject reason = logger <& StatusEvent status subject (Just reason)

-- | A message for a human, without its final newline: 'styledLines'
-- without the styles. This is what a build log and a terminal without
-- colour show.
render :: Message -> String
render = plainLines . styledLines

-- | A line of text as spans, each with its style. The text is kept as
-- it is, so the plain rendering is exact; only a styled terminal shows
-- it through lipstick.
type Line = [(Mod Inline, String)]

plainLines :: [Line] -> String
plainLines = intercalate "\n" . map (concatMap snd)

-- | A message for a human, one 'Line' per line (@DESIGN.md@ §13,
-- "Terminal output"). One line per message where the message is one line;
-- a multi-line message keeps its lines, and the plan of a build has none:
-- its units are announced as they build. Warnings and errors say so;
-- nothing else is prefixed. The styles use only the sixteen named
-- colours, which the terminal's theme maps, so they read on light and
-- dark backgrounds alike.
styledLines :: Message -> [Line]
styledLines (Text sev msg) = case lines (dropWhileEnd (== '\n') msg) of
    [] -> [label sev]
    l : ls -> (label sev <> str l) : map str ls
  where
    label Warning = styled (bold <> fg yellow) "warning" <> str ": "
    label Error = styled (bold <> fg red) "error" <> str ": "
    label _ = mempty
styledLines (StatusEvent status subject reason) =
    [statusVerb (show status) <> str (" " ++ subject) <> foldMap (\r -> styled faint (" (" ++ r ++ ")")) reason]
styledLines (FinishedEvent FinishedReport{finishedUnits, finishedSeconds, finishedCompiler, finishedOptimisation}) =
    [ statusVerb "Finished"
        <> str (" " ++ show finishedUnits ++ (if finishedUnits == 1 then " unit" else " units") ++ " in " ++ duration finishedSeconds)
        <> str (" (" ++ finishedCompiler ++ ", -O" ++ finishedOptimisation ++ ")")
    ]
styledLines (PlanEvent PlanReport{planDryRun, planCompiler, planOptimisation, planVerbose, planUnits})
    | null planUnits = [styled (bold <> fg green) "Up to date"]
    -- A build announces each unit as it starts and closes with the
    -- profile; the list ahead of it would only repeat them.
    | not planDryRun && not planVerbose = []
    | otherwise =
        (styled bold "Build profile:" <> str (" -w " ++ planCompiler ++ " -O" ++ planOptimisation))
            : (str ("In order, the following " ++ (if planDryRun then "would" else "will") ++ " be built") <> hint <> str ":")
            : map unit planUnits
  where
    hint = if planVerbose then mempty else styled faint " (use -v for more details)"
    unit PlanUnit{unitPackage, unitComponent, unitTargets, unitStanzas, unitFlags, unitReason, unitSteps} =
        joinWords
            [ Just (str " -")
            , Just (styled bold unitPackage)
            , nonEmpty str $ case unitComponent of
                Just component -> "(" ++ component ++ ")"
                Nothing -> targets ++ unitStanzas
            , nonEmpty str unitFlags
            , Just (styled faint ("(" ++ unitReason ++ ")"))
            , if planVerbose && not (null unitSteps) then Just (styled faint ("[" ++ intercalate ", " unitSteps ++ "]")) else Nothing
            ]
      where
        targets
            | null unitTargets = ""
            | otherwise = "(" ++ intercalate ", " unitTargets ++ ")"
    nonEmpty f s = if null s then Nothing else Just (f s)
    joinWords ws = foldr1 (\a b -> a <> str " " <> b) [w | Just w <- ws]
styledLines (LockEvent LockReport{lockReportFile, lockReportOutcome, lockReportPackages, lockReportChanges}) =
    case lockReportOutcome of
        LockCreated -> created "created"
        LockWouldBeCreated -> created "would be created"
        LockUpdated -> changed "updated"
        LockWouldChange -> changed "would change"
  where
    file = styled bold lockReportFile
    created what = [file <> str (" " ++ what ++ ", with " ++ show lockReportPackages ++ " packages.")]
    changed what = (file <> str (" " ++ what ++ ":")) : map ((str "  " <>) . change) lockReportChanges
    -- The marker 'Latti.Locking.lockChanges' starts each line with.
    change l
        | "+ " `isPrefixOf` l = styled (fg green) l
        | "- " `isPrefixOf` l = styled (fg red) l
        | "~ " `isPrefixOf` l = styled (fg yellow) l
        | otherwise = str l

-- | A status verb, right-aligned in a column of its own, as cargo aligns
-- @Compiling@ and @Finished@.
statusVerb :: String -> Line
statusVerb v = styled (bold <> fg green) (replicate (12 - length v) ' ' ++ v)

-- | Seconds as cargo shows them: @4.21s@, or @2m 03s@ from a minute on.
duration :: Double -> String
duration secs
    | whole < 60 = show whole ++ "." ++ pad (centis `mod` 100) ++ "s"
    | otherwise = show (whole `div` 60) ++ "m " ++ pad (whole `mod` 60) ++ "s"
  where
    centis = floor (secs * 100) :: Int
    whole = centis `div` 100
    pad n = (if n < 10 then "0" else "") ++ show n

str :: String -> Line
str s = [(mempty, s)]

styled :: Mod Inline -> String -> Line
styled m s = [(m, s)]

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
json (StatusEvent status subject reason) =
    object
        [ "type" .= String "status"
        , "status" .= String (map toLower (show status))
        , "package" .= String subject
        , "reason" .= maybe Null String reason
        ]
json (FinishedEvent FinishedReport{finishedUnits, finishedSeconds, finishedCompiler, finishedOptimisation}) =
    object
        [ "type" .= String "finished"
        , "units" .= finishedUnits
        , "seconds" .= Number finishedSeconds
        , "compiler" .= String finishedCompiler
        , "optimisation" .= String finishedOptimisation
        ]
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

-- | Everything at or above the severity, styled for the handle under the
-- colour choice ('renderEnv'). Each message is one write under a lock, so
-- the lines of concurrent build threads do not interleave, and the handle
-- is flushed after each, so a message is on screen before the process it
-- announces starts.
terminalLogger :: Handle -> ColorChoice -> Severity -> IO Logger
terminalLogger h choice threshold = do
    -- A terminal's stderr is unbuffered, which writes a message character
    -- by character; each message is flushed as a whole below anyway.
    mode <- hGetBuffering h
    when (mode == NoBuffering) $ hSetBuffering h LineBuffering
    env <- renderEnv choice h
    cfilter (\m -> severity m >= threshold && shown m) <$> lineLogger (toTerminal env . styledLines) h

-- | Everything at or above the severity, styled as 'terminalLogger' does
-- and printed above the console's live area (@DESIGN.md@ §13, "Terminal
-- output"), which keeps one message from interleaving with another.
consoleLogger :: Console -> Severity -> Logger
consoleLogger con threshold =
    cfilter (\m -> severity m >= threshold && shown m) $
        LogAction (printAbove con . toTerminal (consoleEnv con) . styledLines)

-- | @--color@: whether the terminal output is styled.
data ColorChoice
    = -- | When the handle is a terminal, unless @NO_COLOR@ is set or
      -- @TERM@ is @dumb@ (or with @CLICOLOR_FORCE@).
      ColorAuto
    | -- | Always, even under @NO_COLOR@: the flag is the more specific.
      ColorAlways
    | -- | Never: no escape sequences at all.
      ColorNever
    deriving (Eq, Show)

-- | What a handle shows under a colour choice, detected once. Never asks
-- the terminal anything: that reads stdin, which belongs to the program
-- under @latti run@, and takes a round trip. Lines keep their natural
-- width, so messages are never wrapped.
renderEnv :: ColorChoice -> Handle -> IO RenderEnv
renderEnv choice h = do
    -- Detecting also switches on the Windows console's escape sequences.
    detected <- detectProfile h
    profile <- case choice of
        ColorAuto -> pure detected
        ColorNever -> pure NoTTY
        ColorAlways -> profileFromEnv True . filter ((/= "NO_COLOR") . fst) <$> getEnvironment
    pure defaultRenderEnv{envProfile = profile, envWidth = Nothing}

-- | Styled lines as text for an environment, without the final newline.
-- Without escape sequences, the plain text, unchanged.
toTerminal :: RenderEnv -> [Line] -> String
toTerminal env
    | envProfile env == NoTTY = plainLines
    | otherwise = intercalate "\n" . map (T.unpack . T.concat . toAnsiLines env . fromInline . foldMap spanOf)
  where
    spanOf (m, s) = Lipstick.styled m (T.pack s)

-- | Everything at or above the severity, one JSON object per line
-- (@--message-format json@). Locked and flushed like 'terminalLogger'.
jsonLogger :: Handle -> Severity -> IO Logger
jsonLogger h threshold = cfilter ((>= threshold) . severity) <$> lineLogger (encodeToString . json) h

-- | Everything, rendered to the handle, with the same locking and flushing
-- as 'terminalLogger'. A build log is one of these on the log file.
handleLogger :: Handle -> IO Logger
handleLogger h = cfilter shown <$> lineLogger render h

-- | Whether a message has anything to show a human: a build's plan has
-- not ('styledLines'), and printing it would print an empty line.
shown :: Message -> Bool
shown = not . null . styledLines

lineLogger :: (Message -> String) -> Handle -> IO Logger
lineLogger format h = do
    lock <- newMVar ()
    pure $ LogAction $ \msg -> withMVar lock $ \() -> do
        hPutStr h (format msg ++ "\n")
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
