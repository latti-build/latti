{-# LANGUAGE NamedFieldPuns #-}

-- | The rebuilder (*Build Systems à la Carte*; DESIGN.md §11): given what an
-- action's inputs are now, does it have to run? It answers from the traces
-- and the files on disk and never runs anything; the scheduler
-- ("Latti.Engine.Scheduler") brings the inputs up to date first and runs
-- the action when the answer is yes.
module Latti.Engine.Rebuilder (
    Reason (..),
    Verdict (..),
    verify,
    recordRun,
) where

import Control.Applicative ((<|>))
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe)

import Latti.Engine.Digest
import Latti.Engine.Path (Path)
import Latti.Engine.Trace

-- | Why an action has to run. The first difference found, for the report:
-- where several paths differ, the least of them in the order of 'Path's
-- ("Latti.Engine.Path"), which is the platform's. Any of them is a true
-- reason, and the engine names one; which one may differ between
-- platforms.
data Reason
    = -- | No trace at all.
      NeverBuilt
    | -- | Against the most recent trace: the command differs.
      CommandChanged
    | -- | Against the most recent trace: an input's digest differs.
      InputChanged Path
    | InputAdded Path
    | InputRemoved Path
    | -- | A trace matched the inputs, but a file the run discovered has
      -- changed or is gone.
      DiscoveredChanged Path
    | -- | A trace matched, but an output is gone.
      OutputMissing Path
    | -- | A trace matched, but an output on disk is not what it wrote.
      OutputChanged Path
    | -- | Only the dry run says this: a source file an action reads does not
      -- exist, so the build would fail there.
      InputMissing Path
    deriving (Eq, Show)

data Verdict
    = -- | Up to date: the digests of its outputs, for its dependents.
      UpToDate (Map Path Digest)
    | Rebuild Reason

-- | The two-step lookup of §11: the traces with this command and these
-- inputs, then among them one whose discovered files and outputs are
-- still what it recorded.
verify :: Ord k => FileDigests -> Traces k -> k -> Digest -> Map Path Digest -> IO Verdict
verify files traces k command inputs = case tracesFor k traces of
    [] -> return (Rebuild NeverBuilt)
    all'@(latest : _) -> case filter (\t -> traceCommand t == command && traceInputs t == inputs) all' of
        []
            | traceCommand latest /= command -> return (Rebuild CommandChanged)
            | otherwise -> return (Rebuild (inputsDiff (traceInputs latest) inputs))
        candidates -> firstValid Nothing candidates
  where
    -- The reason reported is the first candidate's, the most recent one.
    firstValid reason [] = return (Rebuild (fromMaybe NeverBuilt reason))
    firstValid reason (t : ts) = do
        r <- stillValid t
        case r of
            Right () -> return (UpToDate (traceOutputs t))
            Left why -> firstValid (reason <|> Just why) ts

    stillValid Trace{traceDiscovered, traceOutputs} = do
        d <- unchanged DiscoveredChanged DiscoveredChanged traceDiscovered
        case d of
            Left why -> return (Left why)
            Right () -> unchanged OutputMissing OutputChanged traceOutputs

    unchanged missing changed m = go (Map.toAscList m)
      where
        go [] = return (Right ())
        go ((path, d) : rest) = do
            now <- fileDigest files path
            case now of
                Nothing -> return (Left (missing path))
                Just d'
                    | d' == d -> go rest
                    | otherwise -> return (Left (changed path))

inputsDiff :: Map Path Digest -> Map Path Digest -> Reason
inputsDiff old new = case (added, removed, changed) of
    (p : _, _, _) -> InputAdded p
    (_, p : _, _) -> InputRemoved p
    (_, _, p : _) -> InputChanged p
    _ -> NeverBuilt -- unreachable: the maps differ
  where
    added = Map.keys (new `Map.difference` old)
    removed = Map.keys (old `Map.difference` new)
    changed = [p | (p, d) <- Map.toAscList new, Just d' <- [Map.lookup p old], d /= d']

-- | After an action ran: its trace, or the output it did not write. The
-- outputs are hashed afresh; a discovered file that does not exist is left
-- out, since the action read nothing from it.
recordRun :: FileDigests -> Digest -> Map Path Digest -> [Path] -> [Path] -> IO (Either Path Trace)
recordRun files command inputs outputs discovered = do
    outs <- mapM (\p -> fmap (p,) <$> fileDigestAfterWrite files p) outputs
    case [p | (p, Nothing) <- zip outputs outs] of
        missing : _ -> return (Left missing)
        [] -> do
            disc <- mapM (\p -> fmap (p,) <$> fileDigest files p) discovered
            return $
                Right
                    Trace
                        { traceCommand = command
                        , traceInputs = inputs
                        , traceDiscovered = Map.fromList [x | Just x <- disc]
                        , traceOutputs = Map.fromList [x | Just x <- outs]
                        }
