{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The graph constructor of the analysis (DESIGN.md §8). An analysis
-- makes its nodes in the 'Analysis' monad: it declares each output below
-- the root that owns it, binds it by making the action that writes it,
-- and names what an action reads by 'Artifact's, which only a declared
-- output or a source yields. Running the monad gives the
-- nodes with their inputs and outputs as paths, the first-order IR of
-- §8: edges are still paths, and an artifact is the path, made by its
-- producer instead of worked out again by its consumer. The consumer
-- says what a rooted path ("Latti.Path") is to it, and each artifact's
-- is made once: every node that names an artifact holds the one value.
--
-- What this adds over building the nodes by hand is the checks, all
-- collected and reported together when the analysis is run: an output
-- declared and never bound, or bound twice; a source under a directory
-- that holds outputs, which is a path worked out wrongly, since it
-- would otherwise be taken for a file nobody writes and build stale;
-- and a command that names, as a file it reads or writes, one that is not
-- among its action's inputs or outputs (DESIGN.md §8, commands are
-- values). An output cannot climb out of its owner: a 'RelPath' does not
-- climb.
--
-- An analysis is one unit's. What it reads of another unit is an
-- artifact the other's analysis made, handed over in its provider
-- (DESIGN.md §8); a source under a root that holds another analysis's
-- outputs is the same mistake as one under its own, and is refused the
-- same way.
--
-- The 'Layout' the analysis is run with says where each root is. The
-- checks compare paths through it, since a command's paths are not
-- artifacts.
module Latti.Analysis.Graph (
    -- * Artifacts
    Artifact,
    artifactPath,
    Output,
    output,

    -- * The analysis
    Analysis,
    Layout,
    runAnalysis,
    declare,
    source,
    provided,
    undeclared,
    Inputs (..),
    noInputs,
    Outputs (..),
    action,
    checkedAction,

    -- * What it yields
    Node (..),
    AnalysisError (..),
    renderAnalysisError,
) where

import Latti.Path

import Control.Monad.State.Strict (State, gets, modify', runState, state)
import qualified Data.IntMap.Lazy as IntMap
import Data.List (isPrefixOf)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.OsPath (OsPath, normalise, splitDirectories)

--------------------------------------------------------------------------------
-- Artifacts

-- | A path as the analysis holds it, with where it comes from: a source
-- file, an output some action binds, or a file of another analysis's.
-- Made only by 'source', 'output', 'provided' and 'undeclared', and
-- good in the analysis that made it and no other: what crosses from one
-- analysis to the next is a path, which 'provided' makes an artifact
-- of again.
data Artifact root = Artifact
    { artifactPath :: Rooted root
    , artifactOrigin :: Origin
    , artifactId :: Int
    -- ^ Which artifact of its analysis it is: an output's is its
    -- output's, and any other's is its own, so that two that name one
    -- path are still told apart where each is given what the consumer
    -- makes of a path ('runAnalysis').
    }
    deriving (Show)

-- | Two artifacts are one when they are one path from one kind of
-- place.
instance Eq root => Eq (Artifact root) where
    a == b = artifactPath a == artifactPath b && artifactOrigin a == artifactOrigin b

instance Ord root => Ord (Artifact root) where
    compare a b = compare (artifactPath a, artifactOrigin a) (artifactPath b, artifactOrigin b)

data Origin
    = Source
    | Produced
    | Provided
    | Undeclared
    deriving (Eq, Ord, Show)

-- | An output declared below a root, which one action must bind.
data Output root = Output
    { outputId :: Int
    , outputPath :: Rooted root
    }
    deriving (Eq, Ord, Show)

-- | The artifact of a declared output, for the actions that read it.
-- It may be named before the action that binds it is made.
output :: Output root -> Artifact root
output Output{outputId, outputPath} = Artifact outputPath Produced outputId

--------------------------------------------------------------------------------
-- The analysis

-- | Where each root is (in the export: the project, the build directory,
-- a unit's directory, a package's sources).
type Layout root = root -> OsPath

-- | An analysis over roots @root@, making nodes that carry an @n@: what
-- the action runs, which the constructor never looks inside.
newtype Analysis root n a = Analysis (State (St root n) a)
    deriving (Functor, Applicative, Monad)

data St root n = St
    { stNext :: !Int
    , stDeclared :: [Output root]
    -- ^ The latest first.
    , stBound :: Map Int Int
    -- ^ How many actions bind each output.
    , stSources :: [Rooted root]
    , stNodes :: [Node (Int, Rooted root) n]
    -- ^ The latest first, each path with the artifact it is.
    , stErrors :: [AnalysisError root]
    -- ^ The latest first.
    }

-- | One action, with its inputs and outputs as paths @p@.
data Node p n = Node
    { nodeOutputs :: [p]
    , nodeImplicitOutputs :: [p]
    , nodeInputs :: [p]
    , nodeImplicitInputs :: [p]
    , nodeOrderOnly :: [p]
    , nodeDyndep :: Maybe p
    , nodePayload :: n
    }
    deriving (Eq, Show)

data AnalysisError root
    = -- | A declared output that no action binds.
      NotBound (Rooted root)
    | -- | An output that more than one action binds, or one action twice.
      BoundTwice (Rooted root)
    | -- | A source under a root that owns outputs: the source, and the
      -- root.
      SourceUnderOutputs (Rooted root) root
    | -- | A file an action's command says it reads that is not one of
      -- its inputs: the file, resolved, and the action's outputs.
      NotAnInput (Rooted root) [Rooted root]
    | -- | A file an action's command says it writes that is not one of
      -- its outputs: the file, resolved, and the action's outputs.
      NotAnOutput (Rooted root) [Rooted root]
    deriving (Eq, Show)

-- | Run an analysis: its result and its nodes, in the order they were
-- made, or every error it met. The roots that hold the outputs of other
-- analyses are given: a source below one is misplaced too.
--
-- The nodes hold their paths as the consumer makes them of rooted ones,
-- resolved against a layout or left as they are. Each artifact's is
-- made once: an output read by a hundred actions is one value in a
-- hundred and one nodes, where a path made again at each would be as
-- many copies.
runAnalysis :: Ord root => Layout root -> (root -> Bool) -> (Rooted root -> p) -> Analysis root n a -> Either [AnalysisError root] (a, [Node p n])
runAnalysis layout elsewhere spell (Analysis m) =
    case reverse (stErrors st) ++ unbound ++ misplaced of
        [] -> Right (a, map spelled nodes)
        errors -> Left errors
  where
    (a, st) = runState m St{stNext = 0, stDeclared = [], stBound = Map.empty, stSources = [], stNodes = [], stErrors = []}
    nodes = reverse (stNodes st)
    -- What the consumer makes of each artifact's path, by the artifact:
    -- made when a node is first read, and then the same for every node.
    spellings = IntMap.fromList [(n, spell path) | node <- nodes, (n, path) <- nodePaths node]
    spelled node =
        node
            { nodeOutputs = map one (nodeOutputs node)
            , nodeImplicitOutputs = map one (nodeImplicitOutputs node)
            , nodeInputs = map one (nodeInputs node)
            , nodeImplicitInputs = map one (nodeImplicitInputs node)
            , nodeOrderOnly = map one (nodeOrderOnly node)
            , nodeDyndep = fmap one (nodeDyndep node)
            }
    one (n, _) = spellings IntMap.! n
    nodePaths node = nodeOutputs node ++ nodeImplicitOutputs node ++ nodeInputs node ++ nodeImplicitInputs node ++ nodeOrderOnly node ++ foldMap pure (nodeDyndep node)
    declared = reverse (stDeclared st)
    unbound = [NotBound outputPath | Output{outputId, outputPath} <- declared, not (Map.member outputId (stBound st))]
    -- Every root that owns an output, against every source, on disk: a
    -- source rooted elsewhere may still name a place under an owner.
    -- Each root that owns outputs, with its directory's segments, split
    -- once for every source it is tested against.
    owners = [(owner, splitDirectories (normalise (layout owner))) | owner <- Set.toList (Set.fromList (map (rootedRoot . outputPath) declared))]
    misplaced =
        [ SourceUnderOutputs path owner
        | path <- ordNub (reverse (stSources st))
        , let segs = splitDirectories (resolve layout path)
        , owner : _ <- [[rootedRoot path | elsewhere (rootedRoot path)] ++ [o | (o, dir) <- owners, dir `isPrefixOf` segs]]
        ]

-- | Declare an output below the root that owns it.
declare :: Rooted root -> Analysis root n (Output root)
declare path = Analysis $ do
    n <- gets stNext
    let o = Output{outputId = n, outputPath = path}
    modify' $ \st -> st{stNext = n + 1, stDeclared = o : stDeclared st}
    return o

-- | A file no action writes: a source of the package, or a file of the
-- installation.
source :: Rooted root -> Analysis root n (Artifact root)
source path = Analysis $ do
    modify' $ \st -> st{stSources = path : stSources st}
    artifact path Source

-- | A file of another analysis's provider (DESIGN.md §8): an output of
-- an action that analysis made, by the path its provider hands over.
provided :: Rooted root -> Analysis root n (Artifact root)
provided path = Analysis (artifact path Provided)

-- | A file that an action of another analysis writes without declaring
-- it: what a Setup phase installs, which Lattice does not control
-- (DESIGN.md §8). It is no source, and nothing is checked of it.
undeclared :: Rooted root -> Analysis root n (Artifact root)
undeclared path = Analysis (artifact path Undeclared)

-- | An artifact that is no output of this analysis, with an identity of
-- its own.
artifact :: Rooted root -> Origin -> State (St root n) (Artifact root)
artifact path origin = state $ \st -> (Artifact path origin (stNext st), st{stNext = stNext st + 1})

-- | What an action reads. The explicit inputs are the files its command
-- names; the implicit ones it reads without naming; the order-only ones
-- must exist first and are not read. The dyndep input is the file of a
-- discovery edge that adds to its inputs (§8).
data Inputs root = Inputs
    { explicitInputs :: [Artifact root]
    , implicitInputs :: [Artifact root]
    , orderOnlyInputs :: [Artifact root]
    , dyndepInput :: Maybe (Artifact root)
    }

noInputs :: Inputs root
noInputs = Inputs{explicitInputs = [], implicitInputs = [], orderOnlyInputs = [], dyndepInput = Nothing}

-- | What an action writes, which it binds: the explicit outputs its
-- command names, and the implicit ones it writes without naming.
data Outputs root = Outputs
    { explicitOutputs :: [Output root]
    , implicitOutputs :: [Output root]
    }

-- | Make an action, binding its outputs.
action :: Ord root => Inputs root -> Outputs root -> n -> Analysis root n ()
action = checkedAction [] []

-- | Make an action whose command says it reads these files and writes
-- these: each must be one of its explicit or implicit inputs, or
-- outputs, by its rooted path. Two paths under different roots are
-- different files to the constructor, wherever a layout puts them.
checkedAction :: Ord root => [Rooted root] -> [Rooted root] -> Inputs root -> Outputs root -> n -> Analysis root n ()
checkedAction reading writing Inputs{explicitInputs, implicitInputs, orderOnlyInputs, dyndepInput} Outputs{explicitOutputs, implicitOutputs} payload = Analysis $ do
    bound <- gets stBound
    let outputs = explicitOutputs ++ implicitOutputs
        node =
            Node
                { nodeOutputs = map written explicitOutputs
                , nodeImplicitOutputs = map written implicitOutputs
                , nodeInputs = map read' explicitInputs
                , nodeImplicitInputs = map read' implicitInputs
                , nodeOrderOnly = map read' orderOnlyInputs
                , nodeDyndep = read' <$> dyndepInput
                , nodePayload = payload
                }
        written o = (outputId o, outputPath o)
        read' i = (artifactId i, artifactPath i)
        inputsRead = Set.fromList [artifactPath i | i <- explicitInputs ++ implicitInputs]
        outputsWritten = Set.fromList (map outputPath outputs)
        -- Each output bound before, or earlier in this action: a set of
        -- the ones seen, since a compile writes hundreds.
        twice = go Set.empty outputs
          where
            go _ [] = []
            go seen (o : os)
                | Map.member (outputId o) bound || Set.member (outputId o) seen = o : go seen os
                | otherwise = go (Set.insert (outputId o) seen) os
    mapM_ (failWith . BoundTwice . outputPath) twice
    mapM_ (\f -> failWith (NotAnInput f (map outputPath outputs))) [f | f <- ordNub reading, not (Set.member f inputsRead)]
    mapM_ (\f -> failWith (NotAnOutput f (map outputPath outputs))) [f | f <- ordNub writing, not (Set.member f outputsWritten)]
    modify' $ \st ->
        st
            { stBound = foldr (\o -> Map.insertWith (+) (outputId o) 1) (stBound st) outputs
            , stNodes = node : stNodes st
            }

-- | One line saying what is wrong, with the paths resolved: an error is a
-- bug in the analysis, and its reader wants the files.
renderAnalysisError :: Layout root -> AnalysisError root -> String
renderAnalysisError layout e = case e of
    NotBound p -> "no action writes the declared output " ++ at p
    BoundTwice p -> "more than one action writes " ++ at p
    SourceUnderOutputs p owner -> "the source " ++ at p ++ " is under " ++ pathText (layout owner) ++ ", which holds outputs: no action declares it"
    NotAnInput f outs -> "the command of the action writing " ++ unwords (map at outs) ++ " reads " ++ at f ++ ", which is not one of its inputs"
    NotAnOutput f outs -> "the command of the action writing " ++ unwords (map at outs) ++ " writes " ++ at f ++ ", which is not one of its outputs"
  where
    at = pathText . resolve layout

failWith :: AnalysisError root -> State (St root n) ()
failWith e = modify' $ \st -> st{stErrors = e : stErrors st}

ordNub :: Ord a => [a] -> [a]
ordNub = go Set.empty
  where
    go _ [] = []
    go seen (x : xs)
        | Set.member x seen = go seen xs
        | otherwise = x : go (Set.insert x seen) xs
