{-# LANGUAGE CPP #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
-----------------------------------------------------------------------------
{-# OPTIONS_GHC -Wno-deprecations #-}

-- |
-- Module      :  Distribution.Simple.ConfigureScript
-- Copyright   :  Isaac Jones 2003-2005
-- License     :  BSD3
--
-- Portability :  portable
module Distribution.Simple.ConfigureScript
  ( ConfigureInvocation (..)
  , configureScriptInvocation
  , configureScriptArgument
  , runConfigureScript
  ) where

import Latti.Process (Stdio (..))
import Control.Monad (unless, when)
import Data.Char (isAlphaNum)
import Data.Foldable (for_)
import Data.List.NonEmpty (NonEmpty(..))
import Data.Map (Map)

-- local
import Distribution.PackageDescription
import Distribution.Pretty
import Distribution.Simple.Errors
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.Program
import Distribution.Simple.Program.Db
import Distribution.Simple.Setup.Common
import Distribution.Simple.Setup.Config
import Distribution.Simple.Utils
import Distribution.System (Platform, buildPlatform)
import Distribution.Utils.NubList
import Distribution.Utils.Path
import Latti.Invocation (EnvValue (..), resolveEnvironment)
import Latti.Logger (Logger, logWarn)

-- Base
import System.Directory (createDirectoryIfMissing, doesFileExist, makeAbsolute)
import qualified System.FilePath as FilePath
#ifdef mingw32_HOST_OS
import System.FilePath    (normalise, splitDrive)
import System.Win32.Info  (getShortPathName)
#endif
import Distribution.Simple.Program.Run (getEnvironment)

import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Map as Map

-- | A Configure package's @configure@ script, as the configure action
-- runs it (DESIGN.md §3, §8): the shell, the script, its arguments, the
-- directory it runs in, and what its environment is given. A value, so
-- that the export can render it; 'runConfigureScript' runs one.
data ConfigureInvocation = ConfigureInvocation
  { configureShell :: ConfiguredProgram
  -- ^ The @sh@ the script runs under.
  , configureScript :: FilePath
  -- ^ The script, absolute, as the platform spells it. The shell is given
  -- 'configureScriptArgument' of it.
  , configureArguments :: [String]
  , configureDirectory :: FilePath
  -- ^ The unit's build directory, where the script runs and writes.
  , configureEnvironment :: [(String, EnvValue)]
  -- ^ @CFLAGS@ and @CXXFLAGS@, the @CABAL_FLAG_*@ and @CABAL_FLAGS@
  -- variables and the extra program path, over whatever environment the
  -- script is given.
  }

-- | What running the script consists of. Fails when there is no script
-- or no @sh@.
configureScriptInvocation
  :: Logger
  -> ConfigFlags
  -> FlagAssignment
  -> ProgramDb
  -> Platform
  -- ^ host platform
  -> IO ConfigureInvocation
configureScriptInvocation logger cfg flags programDb hp = do
  let commonCfg = configCommonFlags cfg
  -- latti always sets the dist directory, so the default is never used.
  let dist_dir = fromFlagOrDefault defaultDistPref $ setupDistPref commonCfg
      build_dir = dist_dir </> makeRelativePathEx "build"
      mbWorkDir = flagToMaybe $ setupWorkingDir commonCfg
      configureScriptPath = packageRoot commonCfg </> "configure"
  confExists <- doesFileExist configureScriptPath
  unless confExists $
    dieWithException (ConfigureScriptNotFound configureScriptPath)
  configureFile <- makeAbsolute configureScriptPath
  (ccProg, ccFlags) <- configureCCompiler logger programDb
  ccProgShort <- withoutSpaces ccProg
  -- The C compiler's compilation and linker flags (e.g.
  -- "C compiler flags" and "Gcc Linker flags" from GHC) have already
  -- been merged into ccFlags, which go to the script as CFLAGS;
  -- LDFLAGS is not set.
  -- We don't try and tell configure which ld to use, as we don't have
  -- a way to pass its flags too

  -- Do not presume the CXX compiler is available, but it always will be after 9.4.
  (mcxxProgShort, mcxxFlags) <- do
    mprog <- needProgram logger gppProgram programDb
    case mprog of
      Just (p, _) -> do
        let pInv = programInvocation p []
        let cxxProg = progInvokePath pInv
        let cxxFlags = progInvokeArgs pInv
        cxxProgShort <- withoutSpaces cxxProg
        return (Just cxxProgShort, Just cxxFlags)
      Nothing -> return (Nothing, Nothing)

  let configureFile' = configureScriptArgument configureFile
  -- autoconf is fussy about filenames, and has a set of forbidden
  -- characters that can't appear in the build directory, etc:
  -- https://www.gnu.org/software/autoconf/manual/autoconf.html#File-System-Conventions
  --
  -- This has caused hard-to-debug failures in the past (#5368), so we
  -- detect some cases early and warn with a clear message. Windows's
  -- use of backslashes is problematic here, so we'll switch to
  -- slashes, but we do still want to fail on backslashes in POSIX
  -- paths.
  --
  -- TODO: We don't check for colons, tildes or leading dashes. We
  -- also should check the builddir's path, destdir, and all other
  -- paths as well.
  for_ badAutoconfCharacters $ \(c, cname) ->
    when (c `elem` FilePath.dropDrive configureFile') $
      logWarn logger $
        concat
          [ "The path to the './configure' script, '"
          , configureFile'
          , "', contains the character '"
          , [c]
          , "' ("
          , cname
          , ")."
          , " This may cause the script to fail with an obscure error, or for"
          , " building the package to fail later."
          ]

  let
    -- Convert a flag name to name of environment variable to represent its
    -- value for the configure script.
    flagEnvVar :: FlagName -> String
    flagEnvVar flag = "CABAL_FLAG_" ++ map f (unFlagName flag)
      where
        f c
          | isAlphaNum c = c
          | otherwise = '_'
    -- A map from such env vars to every flag name and value where the name
    -- name maps to that that env var.
    cabalFlagMap :: Map String (NonEmpty (FlagName, Bool))
    cabalFlagMap =
      Map.fromListWith
        (<>)
        [ (flagEnvVar flag, (flag, bool) :| [])
        | (flag, bool) <- unFlagAssignment flags
        ]
  -- A map from env vars to flag names to the single flag we will go with
  cabalFlagMapDeconflicted :: Map String (FlagName, Bool) <-
    flip Map.traverseWithKey cabalFlagMap $ \envVar -> \case
      -- No conflict: no problem
      singleFlag :| [] -> pure singleFlag
      -- Conflict: warn and discard all but first
      collidingFlags@(firstFlag :| _ : _) -> do
        let quote s = "'" ++ s ++ "'"
            toName = quote . unFlagName . fst
            renderedList = intercalate ", " $ NonEmpty.toList $ toName <$> collidingFlags
        logWarn logger $
          unwords
            [ "Flags"
            , renderedList
            , "all map to the same environment variable"
            , quote envVar
            , "causing a collision."
            , "The value first flag"
            , toName firstFlag
            , "will be used."
            ]
        pure firstFlag

  let cabalFlagEnv =
        [ (envVar, EnvSet val)
        | (envVar, (_, bool)) <- Map.toList cabalFlagMapDeconflicted
        , let val = if bool then "1" else "0"
        ]
          ++ [
               ( "CABAL_FLAGS"
               , EnvSet $ unwords [showFlagValue fv | fv <- unFlagAssignment flags]
               )
             ]
  let extraPath = fromNubList $ configProgramPathExtra cfg
      overEnv =
        ("CFLAGS", EnvAppendWords (unwords ccFlags))
          : [("CXXFLAGS", EnvAppendWords (unwords cxxFlags)) | Just cxxFlags <- [mcxxFlags]]
          ++ [("PATH", EnvPrependPath extraPath) | not (null extraPath)]
          ++ cabalFlagEnv
      maybeHostFlag = ["--host=" ++ show (pretty hp) | hp /= buildPlatform]
      args' =
        args
          ++ ["CC=" ++ ccProgShort]
          ++ ["CXX=" ++ cxxProgShort | Just cxxProgShort <- [mcxxProgShort]]
          ++ maybeHostFlag
      shProg = simpleProgram "sh"
  progDb <- prependProgramSearchPath logger extraPath [] emptyProgramDb
  shConfiguredProg <-
    lookupProgram shProg
      `fmap` configureProgram logger shProg progDb
  case shConfiguredProg of
    Just sh ->
      return
        ConfigureInvocation
          { configureShell = sh
          , configureScript = configureFile
          , configureArguments = args'
          , configureDirectory = interpretSymbolicPath mbWorkDir build_dir
          , configureEnvironment = overEnv
          }
    Nothing -> dieWithException NotFoundMsg
  where
    args = configureArgs backwardsCompatHack cfg
    backwardsCompatHack = False

-- | Run the script: the configure action of a Configure unit.
runConfigureScript
  :: Logger -> Stdio
  -> ConfigFlags
  -> FlagAssignment
  -> ProgramDb
  -> Platform
  -- ^ host platform
  -> IO ()
runConfigureScript logger stdio cfg flags programDb hp = do
  ConfigureInvocation{..} <- configureScriptInvocation logger cfg flags programDb hp
  env <- getEnvironment
  createDirectoryIfMissing True configureDirectory
  runProgramInvocation logger stdio $
    (programInvocation (configureShell{programOverrideEnv = resolveEnvironment env configureEnvironment}) (configureScriptArgument configureScript : configureArguments))
      { progInvokeCwd = Just configureDirectory
      }

-- | The script's path as the shell is given it. On Windows it is an
-- MSYS path, @\/C\/src\/pkg\/configure@ for @C:\\src\\pkg\\configure@: the
-- script finds its sources by the directory of the name it was run
-- under, which it takes apart at forward slashes, and it looks for its
-- auxiliary files along a list it splits at colons, so neither a
-- backslash nor a drive's colon may be in it (with @C:\/src\/pkg@ it
-- stops at "cannot find required auxiliary files").
configureScriptArgument :: FilePath -> String
#ifdef mingw32_HOST_OS
configureScriptArgument s =
  let (l, rest) = case splitDrive (normalise s) of
        ([], x) -> ("/", x)
        (h : _, x) -> ('/' : h : "/", x)
   in l ++ intercalate "/" (FilePath.splitDirectories rest)
#else
-- The path is Unix already; Cabal rebuilds it from its components, which
-- doubles the leading slash.
configureScriptArgument = FilePath.normalise
#endif

-- | The program's path, by its short name when it has a space in it,
-- which a configure script does not survive. A path without one is left
-- as it is: the short name is no better there, and it is another
-- spelling of the compiler's directory, which the export could not then
-- recognise.
withoutSpaces :: FilePath -> IO FilePath
withoutSpaces path
  | ' ' `elem` path = getShortPathName path
  | otherwise = return path

-- On Windows, 'getShortPathName' is the Win32 API function, which returns the
-- MS DOS short path name (up to 8 characters for file name + 3 for file
-- extension). Elsewhere it returns the path unchanged.
--
-- What's going on here? Why do we care about MS DOS?
-- In practice the short name serves as an alternative name,
-- which does not contain spaces even if the original name does.
-- Some applications (including certain versions of Autoconf) do not like
-- spaces in filenames, so getting a short path name gives us
-- a chance to work around it. That's not bullet proof though:
-- some objects might not have a short name.
--
-- Whether current Autoconf still has trouble with spaces is unverified
-- (https://github.com/haskell/cabal/issues/3185).
--
-- Compare to the similar functionality in Stack:
-- https://hackage.haskell.org/package/stack-3.3.1/docs/src/Stack.Config.html#local-6989586621679973356
#ifndef mingw32_HOST_OS
getShortPathName :: FilePath -> IO FilePath
getShortPathName path = return path
#endif

badAutoconfCharacters :: [(Char, String)]
badAutoconfCharacters =
  [ (' ', "space")
  , ('\t', "tab")
  , ('\n', "newline")
  , ('\0', "null")
  , ('"', "double quote")
  , ('#', "hash")
  , ('$', "dollar sign")
  , ('&', "ampersand")
  , ('\'', "single quote")
  , ('(', "left bracket")
  , (')', "right bracket")
  , ('*', "star")
  , (';', "semicolon")
  , ('<', "less-than sign")
  , ('=', "equals sign")
  , ('>', "greater-than sign")
  , ('?', "question mark")
  , ('[', "left square bracket")
  , ('\\', "backslash")
  , ('`', "backtick")
  , ('|', "pipe")
  ]
