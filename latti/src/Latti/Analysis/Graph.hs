{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The graph constructor of the analysis (DESIGN.md §8, 2026-10-26;
-- PLAN.md, "Before M0: the graph constructor", step 1). An analysis
-- makes its nodes in the 'Analysis' monad: it declares each output below
-- the root that owns it, binds it by making the action that writes it,
-- and names what an action reads by 'Artifact's, which only a declared
-- output or a source yields. Running the monad gives the nodes with
-- their inputs and outputs as rooted paths ("Latti.Path"), the
-- first-order IR of §8: edges are still paths, and an artifact is the
-- path, made by its producer instead of worked out again by its
-- consumer. The consumer resolves the paths: the build against the
-- layout, the export into the variable of each root.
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
    candidate,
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

import Control.Monad.State.Strict (State, gets, modify', runState)
import Data.List (isPrefixOf)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.FilePath (normalise, splitDirectories)

--------------------------------------------------------------------------------
-- Artifacts

-- | A path as the analysis holds it, with where it comes from: a source
-- file, an output some action binds, or a candidate. Made only by
-- 'source', 'output' and 'candidate'.
data Artifact root = Artifact
    { artifactPath :: Rooted root
    , _artifactOrigin :: Origin
    }
    deriving (Eq, Ord, Show)

data Origin
    = Source
    | Produced Int
    | Candidate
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
output Output{outputId, outputPath} = Artifact outputPath (Produced outputId)

--------------------------------------------------------------------------------
-- The analysis

-- | Where each root is: the project, a unit's directory, a component's,
-- the compiler's installation.
type Layout root = root -> FilePath

-- | An analysis over roots @root@, making nodes that carry an @n@: what
-- the action runs, which the constructor never looks inside.
newtype Analysis root n a = Analysis (State (St root n) a)
    deriving (Functor, Applicative, Monad)

data St root n = St
    { stLayout :: Layout root
    , stNext :: !Int
    , stDeclared :: [Output root]
    -- ^ The latest first.
    , stBound :: Map Int Int
    -- ^ How many actions bind each output.
    , stSources :: [Rooted root]
    , stNodes :: [Node root n]
    -- ^ The latest first.
    , stErrors :: [AnalysisError root]
    -- ^ The latest first.
    }

-- | One action, with its inputs and outputs as rooted paths.
data Node root n = Node
    { nodeOutputs :: [Rooted root]
    , nodeImplicitOutputs :: [Rooted root]
    , nodeInputs :: [Rooted root]
    , nodeImplicitInputs :: [Rooted root]
    , nodeOrderOnly :: [Rooted root]
    , nodeDyndep :: Maybe (Rooted root)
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
      NotAnInput FilePath [Rooted root]
    | -- | A file an action's command says it writes that is not one of
      -- its outputs: the file, resolved, and the action's outputs.
      NotAnOutput FilePath [Rooted root]
    deriving (Eq, Show)

-- | Run an analysis: its result and its nodes, in the order they were
-- made, or every error it met.
runAnalysis :: Ord root => Layout root -> Analysis root n a -> Either [AnalysisError root] (a, [Node root n])
runAnalysis layout (Analysis m) =
    case reverse (stErrors st) ++ unbound ++ misplaced of
        [] -> Right (a, reverse (stNodes st))
        errors -> Left errors
  where
    (a, st) = runState m St{stLayout = layout, stNext = 0, stDeclared = [], stBound = Map.empty, stSources = [], stNodes = [], stErrors = []}
    declared = reverse (stDeclared st)
    unbound = [NotBound outputPath | Output{outputId, outputPath} <- declared, not (Map.member outputId (stBound st))]
    -- Every root that owns an output, against every source, on disk: a
    -- source rooted elsewhere may still name a place under an owner.
    owners = Set.toList (Set.fromList (map (rootedRoot . outputPath) declared))
    misplaced =
        [ SourceUnderOutputs path owner
        | path <- ordNub (reverse (stSources st))
        , owner : _ <- [filter (\o -> normalise (layout o) `isUnder` resolve layout path) owners]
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
    return (Artifact path Source)

-- | A file an action may write and may not, which no action can declare,
-- since an output must exist after its action ran: the C source @c2hs@
-- writes beside a module only when the module needs one (DESIGN.md §8).
-- The actions that read it wait for the one that may write it, and a
-- discovery edge says whether it did. Under an output directory, and no
-- source.
candidate :: Rooted root -> Analysis root n (Artifact root)
candidate path = return (Artifact path Candidate)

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
action :: Inputs root -> Outputs root -> n -> Analysis root n ()
action = checkedAction [] []

-- | Make an action whose command says it reads these files and writes
-- these, absolute: each must be one of its explicit or implicit inputs,
-- or outputs.
checkedAction :: [FilePath] -> [FilePath] -> Inputs root -> Outputs root -> n -> Analysis root n ()
checkedAction reading writing Inputs{explicitInputs, implicitInputs, orderOnlyInputs, dyndepInput} Outputs{explicitOutputs, implicitOutputs} payload = Analysis $ do
    layout <- gets stLayout
    bound <- gets stBound
    let outputs = explicitOutputs ++ implicitOutputs
        node =
            Node
                { nodeOutputs = map outputPath explicitOutputs
                , nodeImplicitOutputs = map outputPath implicitOutputs
                , nodeInputs = map artifactPath explicitInputs
                , nodeImplicitInputs = map artifactPath implicitInputs
                , nodeOrderOnly = map artifactPath orderOnlyInputs
                , nodeDyndep = artifactPath <$> dyndepInput
                , nodePayload = payload
                }
        inputsRead = Set.fromList [resolve layout (artifactPath i) | i <- explicitInputs ++ implicitInputs]
        outputsWritten = Set.fromList [resolve layout (outputPath o) | o <- outputs]
        twice = [o | (i, o) <- zip [0 :: Int ..] outputs, Map.member (outputId o) bound || outputId o `elem` map outputId (take i outputs)]
    mapM_ (failWith . BoundTwice . outputPath) twice
    mapM_ (\f -> failWith (NotAnInput f (map outputPath outputs))) [f | f <- ordNub (map normalise reading), not (Set.member f inputsRead)]
    mapM_ (\f -> failWith (NotAnOutput f (map outputPath outputs))) [f | f <- ordNub (map normalise writing), not (Set.member f outputsWritten)]
    modify' $ \st ->
        st
            { stBound = foldr (\o -> Map.insertWith (+) (outputId o) 1) (stBound st) outputs
            , stNodes = node : stNodes st
            }

-- | One line saying what is wrong, with the paths resolved: an error is a
-- bug in the analysis, and its reader wants the files.
renderAnalysisError :: Layout root -> AnalysisError root -> String
renderAnalysisError layout e = case e of
    NotBound p -> "no action writes the declared output " ++ resolve layout p
    BoundTwice p -> "more than one action writes " ++ resolve layout p
    SourceUnderOutputs p owner -> "the source " ++ resolve layout p ++ " is under " ++ layout owner ++ ", which holds outputs: no action declares it"
    NotAnInput f outs -> "the command of the action writing " ++ unwords (map (resolve layout) outs) ++ " reads " ++ f ++ ", which is not one of its inputs"
    NotAnOutput f outs -> "the command of the action writing " ++ unwords (map (resolve layout) outs) ++ " writes " ++ f ++ ", which is not one of its outputs"

failWith :: AnalysisError root -> State (St root n) ()
failWith e = modify' $ \st -> st{stErrors = e : stErrors st}

-- | Whether the path is the directory or under it.
isUnder :: FilePath -> FilePath -> Bool
isUnder dir path = splitDirectories dir `isPrefixOf` splitDirectories path

ordNub :: Ord a => [a] -> [a]
ordNub = go Set.empty
  where
    go _ [] = []
    go seen (x : xs)
        | Set.member x seen = go seen xs
        | otherwise = x : go (Set.insert x seen) xs
