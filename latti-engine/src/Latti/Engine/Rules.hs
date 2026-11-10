{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | What the engine knows about an action, and the graph of actions
-- (DESIGN.md §8: a unit's actions are first-order data; §11: the engine).
--
-- The engine is generic in the action type @a@ and its key @k@. It never
-- looks inside an action; everything it needs is a function in 'Rules':
-- a digest of its command, the paths an action reads and writes, the edge
-- file it reads before it runs, how to run it, and what it discovered it
-- read while running. The
-- graph is the actions and the producer of every output path; edges are
-- paths, so a dependent names what it reads and the graph says who writes
-- it (§8).
module Latti.Engine.Rules (
    -- * Rules
    Rules (..),

    -- * The graph
    Graph,
    GraphError (..),
    Paths (..),
    graph,
    graphActions,
    lookupAction,
    lookupNode,
    producer,
    producerOf,
) where

import Control.Monad (foldM)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe, maybeToList)
import Data.Set (Set)
import qualified Data.Set as Set

import Latti.Engine.Digest (Digest)
import Latti.Engine.Path

-- | How the engine handles one kind of action. @k@ is the stable key of
-- DESIGN.md §8; @a@ the action.
data Rules k a = Rules
    { ruleKey :: a -> k
    , ruleCommand :: a -> Digest
    -- ^ A digest of what it does: its command, and anything else of the
    -- action that decides what it writes but is not a file it reads. A
    -- trace of another command does not match, so a change to the
    -- command alone runs the action again.
    , ruleInputs :: a -> [FilePath]
    -- ^ The paths it reads, known before it runs. Each is an output of
    -- another action or a source file; its digest goes into the trace.
    , ruleOrderOnly :: a -> [FilePath]
    -- ^ Paths whose producers must have run first, but which it does not
    -- read: an ordering that is not a data dependency (§8). Not traced.
    , ruleOutputs :: a -> [FilePath]
    -- ^ The paths it writes. Every one must exist after it ran.
    , ruleDiscovery :: a -> Maybe FilePath
    -- ^ The edge file it reads before running, written by a discovery
    -- action (§8): a dynamic output that adds inputs. The file is an input
    -- itself, and the paths it names are fetched like static inputs.
    , ruleReadEdges :: a -> IO [FilePath]
    -- ^ Read the edge file, once it is up to date.
    , ruleRun :: a -> IO ()
    -- ^ Run it. Throws on failure.
    , ruleDiscovered :: a -> IO [FilePath]
    -- ^ After it ran: the files it discovered it read, which it could not
    -- know before (Template Haskell's @addDependentFile@, §11). Their
    -- digests complete its trace.
    }

-- | The actions, by key, each with its paths, and the producer of every
-- output path. Every path becomes a 'Path' once, here, so that the build
-- and the dry run, which look each one up several times, never convert
-- or normalise a path the graph names.
data Graph k a = Graph
    { graphNodes :: Map k (a, Paths)
    , graphProducers :: Map Path k
    }

-- | An action's paths, as its 'Rules' give them.
data Paths = Paths
    { pathsInputs :: [Path]
    , pathsOrderOnly :: [Path]
    , pathsOutputs :: [Path]
    , pathsDiscovery :: Maybe Path
    }

data GraphError k
    = -- | Two actions with one key.
      DuplicateKey k
    | -- | Two actions writing one path, which no action graph can express
      -- (§9: one writer per output).
      DuplicateProducer Path k k
    | -- | A cycle through static inputs, order-only inputs or edge files.
      StaticCycle [k]
    deriving (Eq, Show)

-- | Build the graph, refusing duplicate keys, two producers of one path and
-- static cycles. A cycle through the edges a discovery file adds cannot be
-- seen here; the build reports it when it meets one.
graph :: forall k a. Ord k => Rules k a -> [a] -> Either (GraphError k) (Graph k a)
graph rules actions = do
    byKey <- foldM addAction Map.empty actions
    producers <- foldM addOutputs Map.empty (Map.toList byKey)
    let g = Graph{graphNodes = byKey, graphProducers = producers}
    case staticCycle g of
        Just cycle' -> Left (StaticCycle cycle')
        Nothing -> Right g
  where
    addAction m a =
        let k = ruleKey rules a
         in if Map.member k m then Left (DuplicateKey k) else Right (Map.insert k (a, pathsOf a) m)
    pathsOf a =
        Paths
            { pathsInputs = map fromFilePath (ruleInputs rules a)
            , pathsOrderOnly = map fromFilePath (ruleOrderOnly rules a)
            , pathsOutputs = map fromFilePath (ruleOutputs rules a)
            , pathsDiscovery = fromFilePath <$> ruleDiscovery rules a
            }
    addOutputs m (k, (_, paths)) = foldM (addOutput k) m (pathsOutputs paths)
    addOutput k m p = case Map.lookup p m of
        Just k' -> Left (DuplicateProducer p k' k)
        Nothing -> Right (Map.insert p k m)

-- | The actions, by key.
graphActions :: Graph k a -> Map k a
graphActions Graph{graphNodes} = Map.map fst graphNodes

lookupAction :: Ord k => Graph k a -> k -> Maybe a
lookupAction g k = fst <$> lookupNode g k

-- | An action and its paths.
lookupNode :: Ord k => Graph k a -> k -> Maybe (a, Paths)
lookupNode Graph{graphNodes} k = Map.lookup k graphNodes

-- | The action that writes a path, if any; otherwise the path is a source.
producer :: Ord k => Graph k a -> FilePath -> Maybe k
producer g = producerOf g . fromFilePath

-- | 'producer' of a 'Path'.
producerOf :: Ord k => Graph k a -> Path -> Maybe k
producerOf Graph{graphProducers} p = Map.lookup p graphProducers

-- | A depth-first search over the static edges. The result is the cycle,
-- closed: the first key appears at both ends.
staticCycle :: forall k a. Ord k => Graph k a -> Maybe [k]
staticCycle g@Graph{graphNodes} = go Set.empty (Map.keys graphNodes)
  where
    go :: Set k -> [k] -> Maybe [k]
    go _ [] = Nothing
    go done (k : ks) = case visit done [] k of
        Left cycle' -> Just cycle'
        Right done' -> go done' ks

    visit :: Set k -> [k] -> k -> Either [k] (Set k)
    visit done stack k
        | k `Set.member` done = Right done
        | k `elem` stack = Left (k : reverse (takeWhile (/= k) stack) ++ [k])
        | otherwise = Set.insert k <$> foldM (\d -> visit d (k : stack)) done (dependencies k)

    dependencies :: k -> [k]
    dependencies k = case Map.lookup k graphNodes of
        Nothing -> []
        Just (_, Paths{pathsInputs, pathsOrderOnly, pathsDiscovery}) ->
            mapMaybe (producerOf g) $
                pathsInputs ++ pathsOrderOnly ++ maybeToList pathsDiscovery
