{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The graph constructor of the analysis (DESIGN.md §8, 2026-10-26;
-- PLAN.md, "Before M0: the graph constructor", step 1). An analysis
-- makes its nodes in the 'Analysis' monad: it declares each output under
-- an owner, binds it by making the action that writes it, and names
-- what an action reads by 'Artifact's, which only a declared output or a
-- source yields. Running the monad gives the nodes with their inputs and
-- outputs as paths, the first-order IR of §8: edges are still paths, and
-- an artifact is the path, made by its producer instead of worked out
-- again by its consumer.
--
-- What this adds over building the nodes by hand is the checks, all
-- collected and reported together when the analysis is run: an output
-- declared and never bound, or bound twice; an output that is not under
-- its owner's directory; a source under a directory that holds outputs,
-- which is a path worked out wrongly, since it would otherwise be taken
-- for a file nobody writes and build stale; and a GHC action whose
-- options name an input file that is not one of its artifacts.
--
-- An owner's directory comes from the 'Layout' the analysis is run
-- with, the one place that decides where outputs go. An artifact's path
-- is resolved when it is made, since the commands still hold paths (a
-- GHC action keeps its options record) rather than artifacts.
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
    Inputs (..),
    noInputs,
    Outputs (..),
    action,
    ghcAction,

    -- * What it yields
    Node (..),
    AnalysisError (..),
) where

import Distribution.Simple.Program.GHC (GhcOptions (..))
import Distribution.Utils.NubList (fromNubListR)
import Distribution.Utils.Path (getSymbolicPath)

import Control.Monad (when)
import Control.Monad.State.Strict (State, gets, modify', runState)
import Data.List (isPrefixOf)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.FilePath (isAbsolute, normalise, splitDirectories, (</>))

--------------------------------------------------------------------------------
-- Artifacts

-- | A path as the analysis holds it, with where it comes from: a source
-- file, or an output some action binds. Made only by 'source' and
-- 'output'.
data Artifact = Artifact
    { artifactPath :: FilePath
    -- ^ Normalised.
    , _artifactOrigin :: Origin
    }
    deriving (Eq, Ord, Show)

data Origin
    = Source
    | Produced Int
    deriving (Eq, Ord, Show)

-- | An output declared under an owner, which one action must bind.
data Output = Output
    { outputId :: Int
    , outputPath :: FilePath
    }
    deriving (Eq, Ord, Show)

-- | The artifact of a declared output, for the actions that read it.
-- It may be named before the action that binds it is made.
output :: Output -> Artifact
output Output{outputId, outputPath} = Artifact outputPath (Produced outputId)

--------------------------------------------------------------------------------
-- The analysis

-- | The directory of each owner's outputs: a unit's, or a component's.
type Layout owner = owner -> FilePath

-- | An analysis over owners @owner@, making nodes that carry an @n@: what
-- the action runs, which the constructor never looks inside.
newtype Analysis owner n a = Analysis (State (St owner n) a)
    deriving (Functor, Applicative, Monad)

data St owner n = St
    { stLayout :: Layout owner
    , stNext :: !Int
    , stDeclared :: [(Output, FilePath)]
    -- ^ Each output with its owner's directory, the latest first.
    , stBound :: Map Int Int
    -- ^ How many actions bind each output.
    , stSources :: [FilePath]
    , stNodes :: [Node n]
    -- ^ The latest first.
    , stErrors :: [AnalysisError]
    -- ^ The latest first.
    }

-- | One action, with its inputs and outputs as paths.
data Node n = Node
    { nodeOutputs :: [FilePath]
    , nodeImplicitOutputs :: [FilePath]
    , nodeInputs :: [FilePath]
    , nodeImplicitInputs :: [FilePath]
    , nodeOrderOnly :: [FilePath]
    , nodeDyndep :: Maybe FilePath
    , nodePayload :: n
    }
    deriving (Eq, Show)

data AnalysisError
    = -- | A declared output that no action binds.
      NotBound FilePath
    | -- | An output that more than one action binds, or one action twice.
      BoundTwice FilePath
    | -- | An output declared as a path that is absolute or climbs out of
      -- its owner's directory: the path as given, and the directory.
      OutsideOwner FilePath FilePath
    | -- | A source under a directory that holds outputs: the source, and
      -- the directory.
      SourceUnderOutputs FilePath FilePath
    | -- | A file an action's command names that is not one of its
      -- inputs: the file, and the action's outputs.
      NotAnInput FilePath [FilePath]
    deriving (Eq, Show)

-- | Run an analysis: its result and its nodes, in the order they were
-- made, or every error it met.
runAnalysis :: Layout owner -> Analysis owner n a -> Either [AnalysisError] (a, [Node n])
runAnalysis layout (Analysis m) =
    case reverse (stErrors st) ++ unbound ++ misplaced of
        [] -> Right (a, reverse (stNodes st))
        errors -> Left errors
  where
    (a, st) = runState m St{stLayout = layout, stNext = 0, stDeclared = [], stBound = Map.empty, stSources = [], stNodes = [], stErrors = []}
    declared = reverse (stDeclared st)
    unbound = [NotBound outputPath | (Output{outputId, outputPath}, _) <- declared, not (Map.member outputId (stBound st))]
    -- Every directory that holds an output, against every source.
    directories = Set.toList (Set.fromList (map snd declared))
    misplaced =
        [ SourceUnderOutputs path dir
        | path <- ordNub (reverse (stSources st))
        , dir : _ <- [filter (`isUnder` path) directories]
        ]

-- | Declare an output, as a path relative to its owner's directory.
declare :: owner -> FilePath -> Analysis owner n Output
declare owner path = Analysis $ do
    dir <- gets (normalise . ($ owner) . stLayout)
    n <- gets stNext
    let o = Output{outputId = n, outputPath = normalise (dir </> path)}
    when (isAbsolute path || ".." `elem` splitDirectories path) $ failWith (OutsideOwner path dir)
    modify' $ \st -> st{stNext = n + 1, stDeclared = (o, dir) : stDeclared st}
    return o

-- | A file no action writes: a source of the package, or a file of the
-- installation.
source :: FilePath -> Analysis owner n Artifact
source path = Analysis $ do
    let p = normalise path
    modify' $ \st -> st{stSources = p : stSources st}
    return (Artifact p Source)

-- | What an action reads. The explicit inputs are the files its command
-- names; the implicit ones it reads without naming; the order-only ones
-- must exist first and are not read. The dyndep input is the file of a
-- discovery edge that adds to its inputs (§8).
data Inputs = Inputs
    { explicitInputs :: [Artifact]
    , implicitInputs :: [Artifact]
    , orderOnlyInputs :: [Artifact]
    , dyndepInput :: Maybe Artifact
    }

noInputs :: Inputs
noInputs = Inputs{explicitInputs = [], implicitInputs = [], orderOnlyInputs = [], dyndepInput = Nothing}

-- | What an action writes, which it binds: the explicit outputs its
-- command names, and the implicit ones it writes without naming.
data Outputs = Outputs
    { explicitOutputs :: [Output]
    , implicitOutputs :: [Output]
    }

-- | Make an action, binding its outputs.
action :: Inputs -> Outputs -> n -> Analysis owner n ()
action = actionNaming []

-- | Make an action that runs GHC with these options in this directory:
-- every input file the options name must be one of its explicit or
-- implicit inputs.
ghcAction :: FilePath -> GhcOptions -> Inputs -> Outputs -> n -> Analysis owner n ()
ghcAction dir opts = actionNaming named
  where
    named = [normalise (dir </> getSymbolicPath f) | f <- fromNubListR (ghcOptInputFiles opts)]

actionNaming :: [FilePath] -> Inputs -> Outputs -> n -> Analysis owner n ()
actionNaming named Inputs{explicitInputs, implicitInputs, orderOnlyInputs, dyndepInput} Outputs{explicitOutputs, implicitOutputs} payload = Analysis $ do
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
        inputsRead = Set.fromList (map artifactPath (explicitInputs ++ implicitInputs))
    bound <- gets stBound
    let twice = [o | (i, o) <- zip [0 :: Int ..] outputs, Map.member (outputId o) bound || o `elem` take i outputs]
    mapM_ (failWith . BoundTwice . outputPath) twice
    mapM_ (\f -> failWith (NotAnInput f (map outputPath outputs))) [f | f <- ordNub named, not (Set.member f inputsRead)]
    modify' $ \st ->
        st
            { stBound = foldr (\o -> Map.insertWith (+) (outputId o) 1) (stBound st) outputs
            , stNodes = node : stNodes st
            }

failWith :: AnalysisError -> State (St owner n) ()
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
