{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | What the engine knows about an action, and the graph of actions
-- (DESIGN.md §8: a unit's actions are first-order data; §11: the engine).
--
-- The engine is generic in the action type @a@ and its key @k@. It never
-- looks inside an action; everything it needs is a function in 'Rules':
-- the paths an action reads and writes, the edge file it reads before it
-- runs, how to run it, and what it discovered it read while running. The
-- graph is the actions and the producer of every output path; edges are
-- paths, so a dependent names what it reads and the graph says who writes
-- it (§8, 2026-10-21).
module Latti.Engine.Rules (
    -- * Rules
    Rules (..),

    -- * The graph
    Graph,
    GraphError (..),
    graph,
    graphActions,
    lookupAction,
    producer,
) where

import Control.Monad (foldM)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe, maybeToList)
import Data.Set (Set)
import qualified Data.Set as Set
import System.FilePath (normalise)

-- | How the engine handles one kind of action. @k@ is the stable key of
-- DESIGN.md §8; @a@ the action.
data Rules k a = Rules
    { ruleKey :: a -> k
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
    -- know before (Template Haskell's @addDependentFile@, §11,
    -- 2026-10-21). Their digests complete its trace.
    }

-- | The actions, by key, and the producer of every output path. Paths are
-- kept normalised.
data Graph k a = Graph
    { graphActions :: Map k a
    , graphProducers :: Map FilePath k
    }

data GraphError k
    = -- | Two actions with one key.
      DuplicateKey k
    | -- | Two actions writing one path, which no action graph can express
      -- (§9: one writer per output).
      DuplicateProducer FilePath k k
    | -- | A cycle through static inputs, order-only inputs or edge files.
      StaticCycle [k]
    deriving (Eq, Show)

-- | Build the graph, refusing duplicate keys, two producers of one path and
-- static cycles. A cycle through the edges a discovery file adds cannot be
-- seen here; the build reports it when it meets one.
graph :: forall k a. Ord k => Rules k a -> [a] -> Either (GraphError k) (Graph k a)
graph rules actions = do
    byKey <- foldM addAction Map.empty actions
    producers <- foldM addOutputs Map.empty actions
    let g = Graph{graphActions = byKey, graphProducers = producers}
    case staticCycle rules g of
        Just cycle' -> Left (StaticCycle cycle')
        Nothing -> Right g
  where
    addAction m a =
        let k = ruleKey rules a
         in if Map.member k m then Left (DuplicateKey k) else Right (Map.insert k a m)
    addOutputs m a = foldM (addOutput (ruleKey rules a)) m (ruleOutputs rules a)
    addOutput k m path =
        let p = normalise path
         in case Map.lookup p m of
                Just k' -> Left (DuplicateProducer p k' k)
                Nothing -> Right (Map.insert p k m)

lookupAction :: Ord k => Graph k a -> k -> Maybe a
lookupAction Graph{graphActions} k = Map.lookup k graphActions

-- | The action that writes a path, if any; otherwise the path is a source.
producer :: Ord k => Graph k a -> FilePath -> Maybe k
producer Graph{graphProducers} path = Map.lookup (normalise path) graphProducers

-- | A depth-first search over the static edges. The result is the cycle,
-- closed: the first key appears at both ends.
staticCycle :: forall k a. Ord k => Rules k a -> Graph k a -> Maybe [k]
staticCycle rules g@Graph{graphActions} = go Set.empty (Map.keys graphActions)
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
    dependencies k = case Map.lookup k graphActions of
        Nothing -> []
        Just a ->
            mapMaybe (producer g) $
                ruleInputs rules a ++ ruleOrderOnly rules a ++ maybeToList (ruleDiscovery rules a)
