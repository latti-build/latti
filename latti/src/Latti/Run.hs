{-# LANGUAGE NamedFieldPuns #-}

-- | @latti run@: build what a command needs, then run the command in the
-- project's environment (DESIGN.md §13).
--
-- The first word of the command decides what it is, in order:
--
-- 1. a word with a path separator is a program, run as it is;
-- 2. a word that names an executable of a project package, or a target
--    (@PKG:exe:NAME@, @PKG:test:NAME@) that names an executable or a test
--    suite, is that component;
-- 3. any other word is a program looked up on the PATH, after the
--    project's executables.
--
-- With no command, the only executable of the package in the current
-- directory runs, or else the only executable of the project.
--
-- What is built follows from that: a component and its closure, or, for
-- any other program, the libraries and executables of every project
-- package and the libraries its test suites and benchmarks depend on. The
-- program then runs with three things set: the PATH, with the built
-- executables first; @GHC_ENVIRONMENT@, a GHC package environment that
-- exposes the project's libraries and the direct dependencies of its
-- components; and
-- a @<pkg>_datadir@ variable for every package built in place, pointing at
-- its sources, so that data files are read live.
--
-- latti spawns the program and waits for it, rather than replacing itself
-- (DESIGN.md §13): Ctrl-C goes to the program alone, and latti exits with
-- the program's status, or 128+N when signal N killed it.
--
-- Where this departs from DESIGN.md, because the store and its
-- environments do not exist yet: the environment file is written to the
-- project's cache directory, named by the digest of its contents, and
-- points at the store and in-place package dbs rather than at a view of
-- the store; there is no lease against collection, since nothing collects;
-- and there is no @--with@ and no @dependencies:@ field.
module Latti.Run (
    runRun,
) where

import Control.Exception (AsyncException (..), catch, throwIO)
import Control.Monad (filterM, unless, when)
import Data.Char (toUpper)
import Data.List (intercalate, isPrefixOf, nub)
import qualified Data.Map as Map
import Data.Maybe (isJust, mapMaybe)
import Data.Set (Set)
import qualified Data.Set as Set
import System.Directory (
    createDirectoryIfMissing,
    doesDirectoryExist,
    doesFileExist,
    findExecutablesInDirectories,
    getCurrentDirectory,
    makeAbsolute,
 )
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..), exitSuccess, exitWith)
import System.FilePath (
    isExtensionOf,
    isPathSeparator,
    normalise,
    searchPathSeparator,
    splitDirectories,
    splitSearchPath,
    takeDirectory,
    (</>),
 )
import System.Info (os)
import System.Process (CreateProcess (..), proc)

import Distribution.Package (HasUnitId (..), PackageName, UnitId, newSimpleUnitId, packageName)
import qualified Distribution.PackageDescription as PD
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (PackageDBX (..), compilerId)
import Distribution.Types.ComponentName (ComponentName (..), componentNameString)
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.LibraryVisibility (LibraryVisibility (..))
import Distribution.Utils.Generic (toUTF8LBS, writeFileAtomic)

import Distribution.Client.DistDirLayout (DistDirLayout (..))
import Distribution.Client.HashValue (hashValue, showHashValue, truncateHash)
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectPlanning (TargetAction (..))
import Distribution.Client.ProjectPlanning.Types (
    ElaboratedComponent (..),
    ElaboratedConfiguredPackage (..),
    ElaboratedInstallPlan,
    ElaboratedPackageOrComponent (..),
    ElaboratedSharedConfig (..),
    elabLibDependencies,
    elabLocalToProject,
    elabPkgDescription,
    elabPkgSourceLocation,
 )
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..))
import Distribution.Client.Types.PackageLocation (PackageLocation (..))

import Distribution.Simple.Utils (die')

import Latti.ConcretePlan
import Latti.Logger (Logger)
import Latti.Orchestration
import Latti.Process (inherit, runProcess)
import Latti.Targets

-- | What the command line asks to run.
data Program
    = -- | An executable or test suite of a project package.
      RunComponent Runnable
    | -- | A program named by a path, run as it is.
      RunPath FilePath
    | -- | A program to look up on the PATH.
      RunProgram String

-- | Run @latti run@: the command, if any, is the program and its
-- arguments. Never returns: exits with the program's status, or through
-- 'die'' when the program cannot be built or found.
runRun :: Logger -> BaseContext -> Options -> Maybe (String, [String]) -> IO ()
runRun logger ctx opts command = do
    (plan, env) <- planProject logger ctx opts
    let named = namedPackages ctx
        layout = ctxDistDirLayout ctx

    program <- case command of
        Nothing -> RunComponent <$> defaultRunnable named plan
        Just (word, _)
            | any isPathSeparator word -> pure (RunPath word)
            | otherwise ->
                either die' (pure . maybe (RunProgram word) RunComponent) $
                    resolveRunnable named plan word

    -- A component needs its closure; anything else, the whole project.
    TargetSelection{selectedTargets} <- case program of
        RunComponent r -> pure (runnableSelection r)
        _ -> either (die' . unlines) pure (selectEnvironmentTargets named plan)
    built <- buildSelected logger ctx (optDryRun opts) (optVerbose opts) False TargetActionBuild selectedTargets plan env
    when (optDryRun opts) exitSuccess

    let units =
            Map.fromList
                [ (installedUnitId unit, unit)
                | node <- InstallPlan.toList built
                , unit <- InstallPlan.foldPlanPackage (const []) pure node
                ]
        executable r = do
            unit <- Map.lookup (runnableUnit r) units
            name <- componentNameString (runnableComponent r)
            pure (componentExecutable layout env unit (prettyShow name))
        -- The executables of the project that this invocation built, and
        -- for a component, the executables it depends on.
        pathDirs =
            nub $
                map takeDirectory (mapMaybe executable (projectExecutables named plan))
                    ++ case program of
                        RunComponent r ->
                            maybe [] (pure . takeDirectory) (executable r)
                                ++ maybe [] unitExeDependencyPaths (Map.lookup (runnableUnit r) units)
                        _ -> []

    -- The project components whose dependencies the environment exposes:
    -- for a component, those in its closure; otherwise all of them, test
    -- suites and benchmarks included, which were not built themselves.
    let scope = case program of
            RunComponent _ -> map unitPlan (Map.elems units)
            _ -> [elab | node <- InstallPlan.toList plan, elab <- InstallPlan.foldPlanPackage (const []) pure node]
    envFile <- writeGhcEnvironment layout env (visibleLibraries named scope)
    inherited <- getEnvironment
    let systemPath = maybe [] splitSearchPath (lookupVariable "PATH" inherited)
        overrides =
            ("PATH", intercalate [searchPathSeparator] (pathDirs ++ systemPath))
                : ("GHC_ENVIRONMENT", envFile)
                : [(name, value) | (name, Just value) <- dataDirsEnvironment built]
        childEnv = overrides ++ [var | var@(name, _) <- inherited, not (any (sameVariable name . fst) overrides)]

    path <- case program of
        RunComponent r -> case executable r of
            Just exe -> do
                present <- doesFileExist exe
                unless present $
                    die' (renderRunnable r ++ " was built, but its executable is not at " ++ exe ++ ".")
                pure exe
            Nothing -> die' (renderRunnable r ++ " has no executable.")
        RunPath p -> pure p
        RunProgram name -> do
            found <- findExecutablesInDirectories (pathDirs ++ systemPath) name
            case found of
                exe : _ -> pure exe
                [] -> die' (notFound name)

    let args = maybe [] snd command
    -- The one process that gets the terminal (DESIGN.md §13). With
    -- delegate_ctlc, a program that died of SIGINT surfaces as
    -- UserInterrupt rather than as its status.
    status <- runProcess logger inherit (proc path args){env = Just childEnv, delegate_ctlc = True} `catch` \e -> case e of
        UserInterrupt -> pure (ExitFailure (-2))
        _ -> throwIO e
    exitWith $ case status of
        ExitFailure n | n < 0, not isWindows -> ExitFailure (128 - n)
        _ -> status
  where
    notFound name =
        "'"
            ++ name
            ++ "' is neither an executable of the project nor a program on the PATH."
            ++ if "hs" `isExtensionOf` name || "lhs" `isExtensionOf` name
                then " To run a Haskell source file, use 'latti run runghc " ++ name ++ "'."
                else ""

-- | The executable to run when the command line names none: the only one
-- of the package in the current directory, or else the only one of the
-- project.
defaultRunnable :: Set PackageName -> ElaboratedInstallPlan -> IO Runnable
defaultRunnable named plan = do
    cwd <- getCurrentDirectory
    let exes = projectExecutables named plan
        here = [r | r <- exes, Just dir <- [packageDirectory r], dir `contains` cwd]
    case (here, exes) of
        ([r], _) -> pure r
        ([], [r]) -> pure r
        ([], []) -> die' "the project has no executables. Give a command: latti run COMMAND [ARGS...]"
        ([], rs) -> die' (which rs)
        (rs, _) -> die' (which rs)
  where
    which rs = "which executable? Give one of " ++ intercalate ", " (map renderRunnable rs) ++ ", or another command."

    packageDirectory r = case InstallPlan.lookup plan (runnableUnit r) of
        Just (InstallPlan.Configured elab) -> localDirectory elab
        Just (InstallPlan.Installed elab) -> localDirectory elab
        _ -> Nothing
    localDirectory elab = case elabPkgSourceLocation elab of
        LocalUnpackedPackage dir -> Just dir
        _ -> Nothing

    contains dir path = splitDirectories (normalise dir) `isPrefixOf` splitDirectories (normalise path)

-- | The libraries the environment exposes (DESIGN.md §13): those of the
-- project packages among these units, public sublibraries included, and the
-- direct library dependencies of every project component among them, test
-- suites and benchmarks included, so that a dependency added to a package
-- can be imported in @latti run ghci@. Everything else stays registered but
-- hidden.
visibleLibraries :: Set PackageName -> [ElaboratedConfiguredPackage] -> [UnitId]
visibleLibraries named units =
    nub $
        [installedUnitId elab | elab <- projectUnits, exposesLibrary elab]
            ++ [newSimpleUnitId (confInstId dep) | elab <- projectUnits, dep <- elabLibDependencies elab]
  where
    projectUnits = [elab | elab <- units, elabLocalToProject elab || packageName elab `Set.member` named]

    exposesLibrary elab = case elabPkgOrComp elab of
        ElabComponent comp -> case compComponentName comp of
            Just (CLibName LMainLibName) -> True
            Just (CLibName sub@(LSubLibName _)) ->
                or [PD.libVisibility lib == LibraryVisibilityPublic | lib <- PD.subLibraries pd, PD.libName lib == sub]
            _ -> False
        ElabPackage _ -> isJust (PD.library pd)
      where
        pd = elabPkgDescription elab

-- | Write the GHC package environment file that exposes these units, and
-- return its path. The file sees the global db, the store db and the
-- project's in-place db, and is named by the digest of its contents, so
-- that two runs with different environments do not race.
writeGhcEnvironment :: DistDirLayout -> BuildEnvironment -> [UnitId] -> IO FilePath
writeGhcEnvironment layout env visible = do
    let compiler = pkgConfigCompiler (envShared env)
    dbs <- filterM exists (envStorePackageDBs env ++ [distPackageDB layout (compilerId compiler)])
    dbLines <- traverse dbLine dbs
    let content = unlines ("clear-package-db" : dbLines ++ ["package-id " ++ prettyShow uid | uid <- visible])
        bytes = toUTF8LBS content
        file = distProjectCacheDirectory layout </> "environments" </> showHashValue (truncateHash 16 (hashValue bytes))
    createDirectoryIfMissing True (takeDirectory file)
    present <- doesFileExist file
    unless present (writeFileAtomic file bytes)
    pure file
  where
    exists (SpecificPackageDB dir) = doesDirectoryExist dir
    exists _ = pure True
    dbLine GlobalPackageDB = pure "global-package-db"
    dbLine UserPackageDB = pure "user-package-db"
    dbLine (SpecificPackageDB dir) = ("package-db " ++) <$> makeAbsolute dir

-- | Environment variable names are case-insensitive on Windows.
sameVariable :: String -> String -> Bool
sameVariable a b
    | isWindows = map toUpper a == map toUpper b
    | otherwise = a == b

lookupVariable :: String -> [(String, String)] -> Maybe String
lookupVariable name vars = case [value | (n, value) <- vars, sameVariable n name] of
    value : _ -> Just value
    [] -> Nothing

isWindows :: Bool
isWindows = os == "mingw32"
