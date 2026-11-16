{-# LANGUAGE DeriveFoldable #-}
{-# LANGUAGE DeriveFunctor #-}
{-# LANGUAGE DeriveTraversable #-}

-- | A command's arguments as values (DESIGN.md §8, commands are values;
-- Buck2's @cmd_args@). An argument is a list of pieces: text,
-- or a path tagged as an input the program reads, an output it writes, or
-- a path it is only told (a search directory, an output directory, a
-- package db). A renderer decides how a path is spelled, relative to the
-- directory the program runs in or absolute, so a path in a command line
-- is never text to be found again. The path type is a parameter, as for
-- the action graph: rooted in the graph, absolute once resolved.
module Latti.Cmd (
    Arg,
    Piece (..),
    pieces,

    -- * Making arguments
    textArg,
    pathArg,
    inputArg,
    outputArg,

    -- * Reading them
    renderArg,
    argText,
    argInputs,
    argOutputs,
) where

-- | One piece of an argument.
data Piece p
    = Text String
    | -- | A file the program reads.
      Input p
    | -- | A file the program writes.
      Output p
    | -- | A path the program is told, which is neither: a directory it
      -- searches or writes into, a file it may or may not read.
      Path p
    deriving (Eq, Show, Functor, Foldable, Traversable)

-- | One argument: its pieces, joined with nothing between them, as
-- @-i@ and a directory make @-isrc@.
newtype Arg p = Arg [Piece p]
    deriving (Eq, Show, Functor, Foldable, Traversable)

-- | Pieces join.
instance Semigroup (Arg p) where
    Arg a <> Arg b = Arg (a ++ b)

instance Monoid (Arg p) where
    mempty = Arg []

pieces :: Arg p -> [Piece p]
pieces (Arg ps) = ps

textArg :: String -> Arg p
textArg s = Arg [Text s]

pathArg, inputArg, outputArg :: p -> Arg p
pathArg p = Arg [Path p]
inputArg p = Arg [Input p]
outputArg p = Arg [Output p]

-- | The argument as the program gets it, with each path spelled.
renderArg :: (p -> String) -> Arg p -> String
renderArg spell (Arg ps) = concatMap piece ps
  where
    piece (Text s) = s
    piece (Input p) = spell p
    piece (Output p) = spell p
    piece (Path p) = spell p

-- | The text of an argument with no path in it.
argText :: Arg p -> Maybe String
argText (Arg ps) = concat <$> traverse text ps
  where
    text (Text s) = Just s
    text _ = Nothing

-- | The files the arguments say the program reads, and writes.
argInputs, argOutputs :: [Arg p] -> [p]
argInputs args = [p | Arg ps <- args, Input p <- ps]
argOutputs args = [p | Arg ps <- args, Output p <- ps]
