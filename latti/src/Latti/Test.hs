{-# LANGUAGE NamedFieldPuns #-}

-- | Running a unit's test suites (DESIGN.md §8, /test/; PLAN.md, action
-- graph step 6): the interpreter of the unit record's 'TestStep'. Each
-- 'TestRun' is spawned with the build tools on its PATH, the data
-- directories in its environment, @HPCTIXFILE@ when coverage is on, and
-- the dependencies' library directories on the loader path for a
-- dynamic executable; its output is captured into the suite's log, and
-- shown as the show-details policy says. Then the package log is
-- written, the results summarised, the coverage report made, and a
-- failed suite fails the phase. What Cabal's @Distribution.Simple.Test@
-- and @Test.ExeV10@ did, over the record rather than the package
-- description; the @detailed-0.9@ interface is a non-goal (DESIGN.md §15)
-- and is refused at the inventory.
module Latti.Test (
    runTests,
) where

import Latti.Analysis (TestRun (..), TestStep (..))
import Latti.Logger (Logger, logInfo)
import Latti.Process (Stdio (..), runProcessWith)

import Distribution.Package (packageId)
import qualified Distribution.PackageDescription as PD
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (compilerId)
import Distribution.Simple.Errors (CabalException (..))
import Distribution.Simple.Flag (fromFlag, fromFlagOrDefault)
import Distribution.Simple.Hpc (HPCMarkupInfo (..), markupPackage)
import Distribution.Simple.InstallDirs (PathTemplateVariable (..), fromPathTemplate, substPathTemplate, toPathTemplate)
import Distribution.Simple.LocalBuildInfo hiding (substPathTemplate)
import Distribution.Types.LocalBuildInfo (componentNameCLBIs, testCoverage)
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.Program.Run (getFullEnvironment)
import Distribution.Simple.Setup (TestFlags (..), TestShowDetails (..), configCoverageFor, setupDistPref)
import Distribution.Simple.Setup.Common (extraCompilationArtifacts)
import Distribution.Simple.Test.Log
import Distribution.Simple.Utils (addLibraryPath, dieWithException, ordNub)
import Distribution.System (Platform (..))
import Distribution.TestSuite (Result (..))
import qualified Distribution.Types.InstalledPackageInfo as IPI
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.Path (coerceSymbolicPath, makeSymbolicPath, (</>))
import qualified Distribution.Utils.Path as Path

import Control.DeepSeq (force)
import Control.Exception (evaluate, throwIO)
import Control.Monad (unless, when)
import qualified Data.ByteString.Lazy as LBS
import Data.Foldable (for_, traverse_)
import Data.List (intercalate)
import Data.Traversable (for)
import System.Directory (createDirectoryIfMissing, doesFileExist, listDirectory, removePathForcibly)
import System.Exit (ExitCode (..))
import System.FilePath (searchPathSeparator, takeDirectory)
import qualified System.FilePath as FilePath
import System.IO (hClose, stdout)
import System.Process (createPipe)
import qualified System.Process as Process

-- | Run the unit's test suites, write the logs, summarise, and fail with
-- exit code 1 when a suite failed, as Cabal's test phase did.
runTests :: Logger -> Stdio -> LocalBuildInfo -> TestStep -> IO ()
runTests logger stdio lbi TestStep{testFlags, testRuns} = do
    for_ (take 1 testRuns) $ \TestRun{testRunLogDir} -> do
        createDirectoryIfMissing True testRunLogDir
        -- Delete the logs of the last run.
        listDirectory testRunLogDir >>= traverse_ (removePathForcibly . (testRunLogDir FilePath.</>))

    logInfo logger $ "Running " ++ show (length testRuns) ++ " test suites..."
    suiteLogs <- for testRuns (runTestSuite logger stdio lbi)

    let packageLog = (localPackageLog pkg lbi){testSuites = suiteLogs}
    for_ (take 1 testRuns) $ \TestRun{testRunLogDir, testRunTemplateEnv} -> do
        let machineLog = fromPathTemplate (substPathTemplate testRunTemplateEnv (fromFlagOrDefault (toPathTemplate "$pkgid.log") (testMachineLog testFlags)))
        writeFile (testRunLogDir FilePath.</> machineLog) (show packageLog)
    allOk <- summarizePackage logger packageLog

    when (testCoverage lbi) $ do
        info <- coverageInfo lbi
        markupPackage logger stdio info lbi distPref pkg
            [suite | suite <- PD.testSuites pkg, PD.testName suite `elem` map testRunName testRuns]

    unless allOk $ throwIO (ExitFailure 1)
  where
    pkg = localPkgDescr lbi
    distPref = fromFlag (setupDistPref (testCommonFlags testFlags))

-- | What @hpc markup@ needs about the libraries the test suites cover:
-- their coverage artifacts and exposed modules, read off their records in
-- the unit's index, where Cabal asked @ghc-pkg@.
coverageInfo :: LocalBuildInfo -> IO HPCMarkupInfo
coverageInfo lbi = do
    records <- for coverageFor $ \uid ->
        maybe (dieWithException (MissingCoveredInstalledLibrary uid)) return (PackageIndex.lookupUnitId (installedPkgs lbi) uid)
    return
        HPCMarkupInfo
            { pathsToLibsArtifacts =
                [ makeSymbolicPath dir </> coerceSymbolicPath extraCompilationArtifacts
                | ipi <- records
                , dir <- IPI.libraryDirs ipi
                ]
            , libsModulesToInclude = [IPI.exposedName m | ipi <- records, m <- IPI.exposedModules ipi]
            }
  where
    coverageFor = ordNub (fromFlagOrDefault [] (configCoverageFor (configFlags lbi)) <> extraCoverageFor lbi)

-- | Run one test suite and write its log.
runTestSuite :: Logger -> Stdio -> LocalBuildInfo -> TestRun -> IO TestSuiteLog
runTestSuite logger stdio lbi run@TestRun{testRunName, testRunExecutable, testRunArguments, testRunPath, testRunEnvironment, testRunWrapper, testRunTixFile, testRunShowDetails, testRunKeepTix} = do
    exists <- doesFileExist testRunExecutable
    unless exists $
        dieWithException (Couldn'tFindTestProgram testRunExecutable)

    -- The coverage file of the last run goes, unless kept.
    for_ testRunTixFile $ \tix -> do
        unless testRunKeepTix $ removePathForcibly (takeDirectory tix)
        createDirectoryIfMissing True (takeDirectory tix)

    logInfo logger $ summarizeSuiteStart name

    -- The environment: the build tools first on the PATH, the data
    -- directories, the tix file, and the library directories of the
    -- dependencies for a dynamically linked executable.
    inherited <- getFullEnvironment ([("HPCTIXFILE", Just tix) | Just tix <- [testRunTixFile]] ++ testRunEnvironment)
    let path = intercalate [searchPathSeparator] (testRunPath ++ [p | ("PATH", p) <- inherited])
        env0 = ("PATH", path) : [v | v@(k, _) <- inherited, k /= "PATH"]
        Platform _ os = hostPlatform lbi
        env
            | withDynExe lbi = addLibraryPath os (depLibraryPaths True False lbi clbi) env0
            | otherwise = env0

    -- Where the suite's output goes: straight to the terminal, or through
    -- a pipe that is read back, to be logged and shown as asked.
    (childStdio, getLogText) <- case testRunShowDetails of
        Direct -> return (stdio, return LBS.empty)
        _ -> do
            (rOut, wOut) <- createPipe
            return $ (,) stdio{stdioOut = Process.UseHandle wOut, stdioErr = Process.UseHandle wOut} $ do
                -- The child has its own copy of the write end; ours must
                -- go, or the read below never sees the end.
                hClose wOut
                logText <- LBS.hGetContents rOut
                when (testRunShowDetails == Streaming) $
                    LBS.hPutStr stdout logText
                evaluate (force logText)

    let (exe, args) = case testRunWrapper of
            Just wrapper -> (wrapper, testRunExecutable : testRunArguments)
            Nothing -> (testRunExecutable, testRunArguments)
    (exit, logText) <-
        runProcessWith
            logger
            (Process.proc exe args)
                { Process.cwd = fmap Path.interpretSymbolicPathCWD (mbWorkDirLBI lbi)
                , Process.env = Just env
                , Process.std_in = stdioIn childStdio
                , Process.std_out = stdioOut childStdio
                , Process.std_err = stdioErr childStdio
                }
            (\_ _ _ -> getLogText)

    let result = case exit of
            ExitSuccess -> Pass
            ExitFailure c -> Fail ("exit code: " ++ show c)
        logs = TestLog{testName = name, testOptionsReturned = [], testResult = result}
        suiteLog =
            TestSuiteLog
                { testSuiteName = testRunName
                , testLogs = logs
                , logFile = testRunLogDir run FilePath.</> fromPathTemplate (substPathTemplate (testRunTemplateEnv run ++ [(TestSuiteResultVar, toPathTemplate (resultName logs))]) (testRunLogTemplate run))
                }

    -- The human-readable log: the suite's output between the notices.
    appendFile (logFile suiteLog) (summarizeSuiteStart name)
    LBS.appendFile (logFile suiteLog) logText
    appendFile (logFile suiteLog) (summarizeSuiteFinish suiteLog)

    -- Show the output on the terminal if there is a failure and/or
    -- detailed output is requested.
    when (testRunShowDetails == Always || testRunShowDetails == Failures && not (suitePassed logs)) $ do
        LBS.hPutStr stdout logText
        putChar '\n'

    logInfo logger (summarizeSuiteFinish suiteLog)
    return suiteLog
  where
    name = unUnqualComponentName testRunName
    clbi = case componentNameCLBIs lbi (CTestName testRunName) of
        c : _ -> c
        [] -> error ("runTestSuite: no component " ++ prettyShow testRunName)
    resultName logs
        | suiteError logs = "error"
        | suiteFailed logs = "fail"
        | otherwise = "pass"
