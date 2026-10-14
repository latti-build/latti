{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | A program invocation as data (DESIGN.md §8): the configured program,
-- its arguments, and the arguments that go through a response file when
-- the program takes one. Cabal's 'Distribution.Simple.Program.Run.ProgramInvocation'
-- carries an @IO@ predicate, so it is not used as an action's field; one
-- is made from this when the action runs.
module Latti.Invocation (
    Invocation (..),
    runInvocation,
) where

import Latti.Logger (Logger)
import Latti.Process (Stdio)

import Distribution.Simple.Program.ResponseFile (withResponseFile)
import Distribution.Simple.Program.Run (programInvocationCwd, runProgramInvocation)
import Distribution.Simple.Program.Types (ConfiguredProgram)
import Distribution.Simple.Utils (defaultTempFileOptions)
import Distribution.Utils.Path (CWD, FileOrDir (..), Pkg, SymbolicPath)

data Invocation = Invocation
    { invocationProgram :: ConfiguredProgram
    , invocationArgs :: [String]
    -- ^ On the command line, in this order, before the response file.
    , invocationResponseFile :: Maybe (String, [String])
    -- ^ A template for the response file's name, and the arguments
    -- written into it; the file is passed as @\@file@ after the others.
    }

-- | Run the invocation in the package directory and wait for it; a
-- failing exit code is an exception, as for every program latti runs.
runInvocation :: Logger -> Stdio -> Maybe (SymbolicPath CWD (Dir Pkg)) -> Invocation -> IO ()
runInvocation logger stdio mbWorkDir Invocation{invocationProgram, invocationArgs, invocationResponseFile} =
    case invocationResponseFile of
        Nothing ->
            runProgramInvocation logger stdio (programInvocationCwd mbWorkDir invocationProgram invocationArgs)
        Just (template, responseArgs) ->
            withResponseFile logger defaultTempFileOptions template Nothing responseArgs $ \path ->
                runProgramInvocation logger stdio (programInvocationCwd mbWorkDir invocationProgram (invocationArgs ++ ['@' : path]))
