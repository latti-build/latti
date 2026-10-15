{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | A program invocation as data (DESIGN.md §8): the configured program,
-- its arguments, and the arguments that go through a response file when
-- the program takes one. Cabal's 'Distribution.Simple.Program.Run.ProgramInvocation'
-- carries an @IO@ predicate, so it is not used as an action's field; one
-- is made from this when the action runs.
--
-- An invocation that needs variables in its environment says so as
-- 'EnvValue's: what to set, what to put in front of a search path, what
-- to add to a list of words. They are resolved against the environment
-- the process is given when it runs ('resolveEnvironment'), and rendered
-- as shell syntax by the Ninja export.
module Latti.Invocation (
    Invocation (..),
    runInvocation,

    -- * Environment variables as data
    EnvValue (..),
    resolveEnvironment,
) where

import Latti.Logger (Logger)
import Latti.Process (Stdio)

import Distribution.Simple.Program.ResponseFile (withResponseFile)
import Distribution.Simple.Program.Run (programInvocationCwd, runProgramInvocation)
import Distribution.Simple.Program.Types (ConfiguredProgram)
import Distribution.Simple.Utils (defaultTempFileOptions)
import Distribution.Utils.Path (CWD, FileOrDir (..), Pkg, SymbolicPath)

import Data.List (intercalate)
import System.FilePath (searchPathSeparator)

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

-- | What a program needs in one variable of its environment.
data EnvValue
    = -- | Set the variable to this value.
      EnvSet String
    | -- | Put these directories in front of the variable's search path.
      EnvPrependPath [FilePath]
    | -- | Add these words after the variable's value, space-separated.
      EnvAppendWords String
    deriving (Eq, Show)

-- | The overrides to apply to this environment, as Cabal's
-- @programOverrideEnv@ takes them.
resolveEnvironment :: [(String, String)] -> [(String, EnvValue)] -> [(String, Maybe String)]
resolveEnvironment env = map resolve
  where
    resolve (name, value) = (name, Just (resolved (lookup name env) value))
    resolved _ (EnvSet v) = v
    resolved current (EnvPrependPath dirs) =
        intercalate [searchPathSeparator] (dirs ++ maybe [] pure current)
    resolved current (EnvAppendWords ws) = maybe ws (\c -> c ++ " " ++ ws) current
