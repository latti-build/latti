{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Building the plan: the action graph of "Latti.Export", run by the
-- engine (@latti-engine@; DESIGN.md §11).
--
-- The graph @latti build@ runs is the graph @latti plan@ exports, so the
-- two cannot disagree: every unit's edges, from a Configure unit's script
-- to its test runs, with their inputs and outputs as paths and their
-- commands as data. The engine decides what has to run, from its traces,
-- and runs it concurrently; this module gives it the edges as actions
-- ('edgeRules'), interprets an edge's commands ('runCommands'), and turns
-- what happened to the edges into what happened to the units
-- ('unitOutcomes'), for the failure report.
--
-- The fetch and unpack edges are the export's: @latti build@ fetches and
-- unpacks in-process before the graph is made ('ensureSources'), since
-- the inventory of a component reads the sources (DESIGN.md §8, /fetch/).
module Latti.Build (
    -- * Sources
    ensureSources,

    -- * The graph as actions
    EdgeKey,
    edgeKey,
    edgeRules,
    engineGraph,

    -- * Running it
    tracesFile,
    loadTraces,
    saveTraces,
    demandTests,
    Prepared,
    prepareGraph,
    buildGraph,
    checkGraph,
    Checked (..),
    UnitStatus (..),

    -- * Build outcomes
    BuildOutcomes,
    BuildOutcome,
    BuildResult (..),
    BuildFailure (..),
    BuildFailureReason (..),
) where

import Latti.Analysis (Source (..), UnitBuild (..))
import Latti.Cmd (renderArg)
import qualified Latti.Cmd as Cmd
import Latti.ConcretePlan
import Latti.Depfile (Rule (..), dependentFiles, dumpFiles, moduleDependencies, moduleSources, parseMakefile, renderDepfile, resolvePath)
import Latti.Engine hiding (Graph, graph)
import qualified Latti.Engine as Engine
import Latti.Path (fromFilePath, pathText, pathTextUtf8, toFilePath)
import Latti.Export
import Latti.Invocation (EnvValue (..), resolveEnvironment)
import Latti.Logger (Logger, Status (..), logDebug, logStatus, logStatusBecause, logWarn)
import Latti.Console (Console, closeWindow, consoleEnv, openWindow, printAbove, suspended, windowLine)
import Latti.Process (Lines (..), Stdio, detached, piped, runProcess, terminal, withBuildLog, withLogFile)
import Lipstick (ColorProfile (NoTTY), envProfile)
import Latti.ResponseFile (escapeResponseFileArg, withResponseFile)
import Latti.Tarball (extractTarGzFile)

import Distribution.Client.DistDirLayout (DistDirLayout (..))
import Distribution.Client.FetchUtils (checkFetched, fetchPackage)
import Distribution.Client.HashValue (readFileHashValue, showHashValue)
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.ProjectConfig (projectConfigWithSolverRepoContext)
import Distribution.Client.ProjectConfig.Types (BuildTimeSettings (..), ProjectConfig (..))
import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..))
import Latti.Unit (UnitOf (..), unitCabalFile)
import qualified Latti.Unit as Unit
import Distribution.Client.Types.PackageLocation (FetchedSource (..))
import Distribution.Package (PackageId, UnitId, installedUnitId, packageId, packageName)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Utils (copyDirectoryRecursive, defaultTempFileOptions, die', ordNub, removeFileForcibly, toUTF8LBS, writeFileAtomic)
import Distribution.Utils.Path (getSymbolicPath)

import Control.Concurrent.MVar
import Control.Exception (SomeException, bracket, throwIO)
import Control.Monad (unless, when)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as BB
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as LBS
import Data.Foldable (for_)
import Data.IORef
import Data.List (isPrefixOf, stripPrefix)
import Data.Map (Map)
import Data.Char (isAsciiLower, isAsciiUpper, isDigit)
import qualified Data.Map as Map
import Data.Maybe (isJust, isNothing, mapMaybe)
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import Data.Time.Clock (getCurrentTime)
import System.Directory
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath (normalise, takeDirectory, takeFileName, (<.>), (</>))
import System.OsPath (OsPath)
import System.IO (readFile', stderr)
import System.Process (CreateProcess (..), proc)

--------------------------------------------------------------------------------
-- Sources

-- | Fetch and unpack the sources of every unit from a repository whose
-- source directory is not there yet.
ensureSources :: Logger -> ProjectConfig -> BuildTimeSettings -> ConcreteInstallPlan -> Map UnitId UnitBuild -> IO ()
ensureSources logger ctxProjectConfig ctxBuildSettings plan builds =
    for_ (InstallPlan.toList plan) $ \node -> case node of
        InstallPlan.Configured unit
            | Just record@UnitBuild{unitSource = TarballSource{sourceLocation, sourceHash}, unitWorkDir} <- Map.lookup (installedUnitId unit) builds -> do
                unpacked <- doesDirectoryExist (getSymbolicPath unitWorkDir)
                unless unpacked $ do
                    fetched <- checkFetched sourceLocation
                    tarball <- case fetched of
                        Just (SourceTarball path) -> return path
                        Just (SourceDirectory dir) -> return dir
                        Nothing
                            | buildSettingOfflineMode ctxBuildSettings ->
                                die' (prettyShow (packageId unit) ++ " is not in the package cache, and --offline does not allow downloading it.")
                            | otherwise ->
                                projectConfigWithSolverRepoContext logger (projectConfigShared ctxProjectConfig) (projectConfigBuildOnly ctxProjectConfig) $ \repoctx -> do
                                    source <- fetchPackage logger repoctx sourceLocation
                                    case source of
                                        SourceTarball path -> return path
                                        SourceDirectory dir -> return dir
                    for_ sourceHash $ \pinned -> do
                        actual <- readFileHashValue tarball
                        when (actual /= pinned) $
                            die' (tarball ++ " has SHA-256 " ++ showHashValue actual ++ ", and the plan pins " ++ showHashValue pinned ++ " for " ++ prettyShow (packageId unit) ++ ".")
                    unpackSources logger unit record tarball
        _ -> return ()

-- | Unpack a unit's tarball where its record says ('unitWorkDir'), under
-- the project's build directory: the tarball's own @.cabal@ file is
-- replaced by the revision the plan chose. A @dist/@ of preprocessed
-- sources some packages ship stays where it is, part of the source tree,
-- which the inventory searches ("Latti.Analysis.Sources"); cabal-install
-- moves it into the unit's build directory instead.
unpackSources :: Logger -> ConcreteUnit -> UnitBuild -> FilePath -> IO ()
unpackSources logger ConcreteUnit{unitConfigured = pkg} UnitBuild{unitWorkDir} tarball = do
    let srcdir = getSymbolicPath unitWorkDir
        parentdir = takeDirectory srcdir
        pkgid = packageId pkg
        cabalFile = parentdir </> prettyShow pkgid </> prettyShow (packageName pkgid) <.> "cabal"
    createDirectoryIfMissing True parentdir
    logDebug logger ("Extracting " ++ tarball ++ " to " ++ parentdir ++ "...")
    extractTarGzFile parentdir (prettyShow pkgid) tarball
    exists <- doesFileExist cabalFile
    unless exists $
        die' (tarball ++ " does not contain " ++ cabalFile)
    for_ (unitCabalFile pkg) $ \text -> do
        logDebug logger ("Updating " ++ prettyShow (packageName pkgid) <.> "cabal" ++ " with the latest revision from the index.")
        writeFileAtomic cabalFile text

--------------------------------------------------------------------------------
-- The graph as actions

-- | An edge's key: its first output, as the engine's 'Path'. Stable
-- across runs, as DESIGN.md §8 wants of a key, since every path in the
-- graph is a function of the plan; and what Ninja keys an edge by.
type EdgeKey = Path

edgeKey :: Edge OsPath -> EdgeKey
edgeKey = fromOsPath . edgeOutput

-- | A path of the engine's as text, for a message.
graphPath :: Path -> String
graphPath = pathText . toOsPath

-- | An edge's first output.
edgeOutput :: Edge p -> p
edgeOutput Edge{edgeOutputs} = case edgeOutputs of
    out : _ -> out
    [] -> error "edgeOutput: an edge without an output"

-- | What running the edges needs that the edges do not say.
data Runtime = Runtime
    { rtLogger :: Logger
    , rtSettings :: BuildTimeSettings
    , rtShared :: ElaboratedSharedConfig
    , rtUnitOf :: Map EdgeKey (ConcreteUnit, UnitBuild)
    , rtLogNames :: Map EdgeKey FilePath
    -- ^ The name of each unit edge's log in its unit's log directory.
    , rtExtraInputs :: Map EdgeKey [Path]
    -- ^ The source tree of a workspace unit, as the inputs of its edges
    -- that read it (below).
    , rtStarted :: IORef (Set.Set UnitId)
    -- ^ The units a compiler edge has run for: the first announces the
    -- unit.
    , rtReasons :: Map UnitId String
    -- ^ Why each unit builds, which its announcement says.
    , rtConsole :: MVar ()
    -- ^ The terminal, held by one test run at a time.
    , rtRoot :: FilePath
    -- ^ The project root: a command's paths under it are spelled from
    -- the directory the command runs in, as the export spells them.
    , rtLive :: Maybe Console
    -- ^ The live area of the terminal, when the build has one.
    }

-- | The engine's rules for an edge.
edgeRules :: Runtime -> Rules EdgeKey (Edge OsPath)
edgeRules rt =
    Rules
        { ruleKey = edgeKey
        , ruleCommand = edgeCommandDigest
        , ruleInputs = \e -> map fromOsPath (edgeInputs e ++ edgeImplicitInputs e) ++ Map.findWithDefault [] (edgeKey e) (rtExtraInputs rt)
        , ruleOrderOnly = map fromOsPath . edgeOrderOnly
        , ruleOutputs = \e -> map fromOsPath (edgeOutputs e ++ edgeImplicitOutputs e)
        , ruleDiscovery = fmap fromOsPath . edgeDyndep
        , ruleReadEdges = \e -> case edgeDyndep e of
            Nothing -> return []
            Just file -> do
                target <- toFilePath (edgeOutput e)
                enginePaths =<< readDyndep target =<< toFilePath file
        , ruleRun = \e -> runEdge rt (edgeKey e) =<< spelled e
        , ruleDiscovered = \e -> enginePaths =<< discoveredInputs =<< spelled e
        }

-- | An edge as it is run: its paths spelled as the libraries its
-- commands go through take them, 'process' and the code that reads and
-- writes files by 'FilePath'. Only an edge that runs is spelled.
spelled :: Edge OsPath -> IO (Edge FilePath)
spelled = traverse toFilePath

-- | Paths a file names, read as text, as the engine holds them.
enginePaths :: [FilePath] -> IO [Path]
enginePaths = traverse (fmap fromOsPath . fromFilePath)

-- | What an edge does, for its trace (DESIGN.md §11, "Self-tracking"):
-- its commands, with their directories, environments and the bytes a
-- 'Write' writes, what it writes and where it says what it read. A
-- change to any of them runs the edge again. The files it reads are not
-- here: the trace holds their digests.
--
-- The encoding is one no two edges share: a tag for each constructor,
-- a count before each list and string, a length before each byte
-- string. Every constructor is matched, so a new one cannot be left out.
--
-- A path is digested as its text is ('pathTextUtf8'), and an argument
-- as the text its pieces make, so that a trace made when an edge held
-- its paths as text still stands.
edgeCommandDigest :: Edge OsPath -> Digest
edgeCommandDigest Edge{edgeCommands, edgeOutputs, edgeImplicitOutputs, edgeDiscovered} =
    hashLazyBytes . BB.toLazyByteString $
        list command edgeCommands <> list path edgeOutputs <> list path edgeImplicitOutputs <> list discovered edgeDiscovered
  where
    -- Text: how many characters, then their UTF-8.
    text :: (Int, BB.Builder) -> BB.Builder
    text (n, utf8) = count n <> utf8
    path :: OsPath -> BB.Builder
    path = text . pathTextUtf8
    tag :: Int -> BB.Builder
    tag = BB.word8 . fromIntegral
    count :: Int -> BB.Builder
    count = BB.word64BE . fromIntegral
    str s = text (length s, BB.stringUtf8 s)
    list :: (a -> BB.Builder) -> [a] -> BB.Builder
    list f xs = count (length xs) <> foldMap f xs
    optional f = maybe (tag 0) (\x -> tag 1 <> f x)
    arg a = text (sum (map fst spellings), foldMap snd spellings)
      where
        spellings = map piece (Cmd.pieces a)
    piece p = case p of
        Cmd.Text s -> (length s, BB.stringUtf8 s)
        Cmd.Input file -> pathTextUtf8 file
        Cmd.Output file -> pathTextUtf8 file
        Cmd.Path file -> pathTextUtf8 file

    command c = case c of
        Exec Run{runDirectory, runProgram, runArguments, runResponseFile, runEnvironment, runAbsolute} ->
            tag 0
                <> path runDirectory
                <> program runProgram
                <> list arg runArguments
                <> optional (list arg) runResponseFile
                <> list environment runEnvironment
                <> tag (fromEnum runAbsolute)
        Write file bytes -> tag 1 <> path file <> count (fromIntegral (LBS.length bytes)) <> BB.lazyByteString bytes
        Copy from to -> tag 2 <> path from <> path to
        CopyTree from to -> tag 3 <> path from <> path to
        Move from to -> tag 4 <> path from <> path to
        RemoveFile file -> tag 5 <> path file
        RemoveTree dir -> tag 6 <> path dir
        Touch file -> tag 7 <> path file
        Stamp file -> tag 8 <> path file
        ResponseFile{responseFileTo, responseFileDirectory, responseFileArguments} ->
            tag 12 <> path responseFileTo <> path responseFileDirectory <> list arg responseFileArguments
        Fetch{fetchUrl, fetchSha256, fetchTo} -> tag 9 <> str fetchUrl <> optional str fetchSha256 <> path fetchTo
        Unpack{unpackTarball, unpackInto, unpackExclude} -> tag 10 <> path unpackTarball <> path unpackInto <> optional str unpackExclude
        MakefileDyndep{dyndepMakefile, dyndepDirectory, dyndepTargets, dyndepTo, dyndepDepfile} ->
            tag 11 <> path dyndepMakefile <> path dyndepDirectory <> list path dyndepTargets <> path dyndepTo <> path dyndepDepfile

    program p = case p of
        Tool name file -> tag 0 <> str name <> str file
        Path file -> tag 1 <> path file

    environment (name, value) =
        str name <> case value of
            EnvSet s -> tag 0 <> str s
            EnvPrependPath dirs -> tag 1 <> list str dirs
            EnvAppendWords ws -> tag 2 <> str ws

    discovered d = case d of
        Depfile file dir -> tag 0 <> path file <> path dir
        InterfaceDumps{dumpsMakefile, dumpsDirectory, dumpsRunDirectory} -> tag 1 <> path dumpsMakefile <> path dumpsDirectory <> path dumpsRunDirectory

-- | The engine's graph: every unit's edges and the helpers' (the
-- dependency plugin's). The fetch and unpack edges are left out (above).
engineGraph :: Runtime -> Graph OsPath -> Either (GraphError EdgeKey) (Engine.Graph EdgeKey (Edge OsPath))
engineGraph rt g = Engine.graph (edgeRules rt) (graphHelpers g ++ concatMap unitGraphEdges (graphUnits g))

-- | The edges by their unit.
unitsByEdge :: Graph OsPath -> Map EdgeKey (ConcreteUnit, UnitBuild)
unitsByEdge g =
    Map.fromList
        [ (edgeKey e, (unitGraphUnit u, unitGraphBuild u))
        | u <- graphUnits g
        , e <- unitGraphEdges u
        ]

-- | Each unit edge's log, named by its rule and its place among the
-- unit's edges, which the plan fixes: @ghc-3.log@. One file per edge, so
-- that two edges of a unit running at once never write the same file.
logNames :: Graph OsPath -> Map EdgeKey FilePath
logNames g =
    Map.fromList
        [ (edgeKey e, filter safe (edgeRule e) ++ "-" ++ show i ++ ".log")
        | u <- graphUnits g
        , (i, e) <- zip [1 :: Int ..] (unitGraphEdges u)
        ]
  where
    safe c = isAsciiLower c || isAsciiUpper c || isDigit c || c == '-'

-- | A workspace unit's sources, as inputs of the edges of the unit that
-- read files of the tree they neither name nor discover
-- ('edgeReadsSourceTree'): every file under the unit's source directory,
-- which is what cabal-install's file monitor watches. The compiles name
-- their sources and discover the rest (DESIGN.md §11); a
-- preprocessor, a configure script or a Setup does not say what it
-- read. A tarball's sources do not change under the build: its hash is
-- pinned by the plan.
localSourceInputs :: Graph OsPath -> IO (Map EdgeKey [Path])
localSourceInputs g = do
    -- The graph's paths are absolute; the walk's must be too, or a
    -- package at the project root would find the build directory's
    -- files, its own outputs among them, and call them sources.
    dist <- makeAbsolute (graphDistDirectory g)
    let written = Set.fromList (map fromOsPath (concat [edgeOutputs e ++ edgeImplicitOutputs e | u <- graphUnits g, e <- unitGraphEdges u]))
        -- The units with such an edge, by source directory: the units of
        -- one package share theirs, and its tree is walked once.
        reading =
            [ (getSymbolicPath unitWorkDir, keys)
            | u <- graphUnits g
            , UnitBuild{unitSource = LocalSource, unitWorkDir} <- [unitGraphBuild u]
            , let keys = [edgeKey e | e <- unitGraphEdges u, edgeReadsSourceTree e]
            , not (null keys)
            ]
    trees <-
        Map.traverseWithKey
            (\directory () -> fmap (filter (`Set.notMember` written)) . enginePaths =<< sourceTree dist =<< makeAbsolute directory)
            (Map.fromList [(directory, ()) | (directory, _) <- reading])
    return (Map.fromList [(key, Map.findWithDefault [] directory trees) | (directory, keys) <- reading, key <- keys])

-- | Every file under a directory, both absolute, except under the
-- project's build directory and under directories whose name starts
-- with a dot (version control, editors).
sourceTree :: FilePath -> FilePath -> IO [FilePath]
sourceTree dist = go
  where
    go dir = do
        entries <- listDirectory dir
        fmap concat . sequence $
            [ do
                isDir <- doesDirectoryExist path
                if isDir then go path else return [path]
            | entry <- entries
            , not ("." `isPrefixOf` entry)
            , let path = dir </> entry
            , path /= dist
            , not (path `isUnder` dist)
            ]

--------------------------------------------------------------------------------
-- Running an edge

-- | Run an edge's commands in order, with the directories of its outputs
-- in place first, as Ninja makes them, and its output where the unit's
-- goes (DESIGN.md §13, "Terminal output"): a dependency's to its log file,
-- a test run's to the terminal, one at a time, and a workspace unit's or a
-- helper's, which is no unit's, to the terminal. With a live area, an
-- edge that does not own the terminal shows in a window of it what its
-- process writes to stdout, the progress; what it writes to stderr, the
-- diagnostics, is printed above the area for a workspace unit or a helper,
-- and only logged for a dependency.
runEdge :: Runtime -> EdgeKey -> Edge FilePath -> IO ()
runEdge rt@Runtime{rtLogger, rtStarted, rtReasons, rtConsole, rtUnitOf, rtLive} key e@Edge{edgeOutputs, edgeImplicitOutputs, edgeCommands, edgePool, edgeDescription, edgeRule} = do
    for_ (Set.fromList (map takeDirectory (edgeOutputs ++ edgeImplicitOutputs))) (createDirectoryIfMissing True)
    let run logger stdio = for_ edgeCommands (runCommand logger stdio rt key e)
        logFile = edgeLogFile rt key
    for_ (Map.lookup key rtUnitOf) $ \(unit, _) ->
        -- A unit is building when the compiler starts on it, as cargo says
        -- Compiling: its first edge that runs GHC or a Setup, not the
        -- files it writes or its module graph, which run long before.
        when (edgeRule `elem` ["ghc", "setup"]) $ do
            let uid = installedUnitId unit
            first <- atomicModifyIORef' rtStarted (\s -> (Set.insert uid s, Set.notMember uid s))
            when first $ case Map.lookup uid rtReasons of
                Just why -> logStatusBecause rtLogger Building (unitName unit) why
                Nothing -> logStatus rtLogger Building (unitName unit)
    for_ logFile (createDirectoryIfMissing True . takeDirectory)
    case (edgePool, rtLive, logFile) of
        (Just ConsolePool, _, _) -> withMVar rtConsole $ \() -> maybe id suspended rtLive (run rtLogger terminal)
        (_, Nothing, Just f) -> withBuildLog rtLogger f run
        (_, Nothing, Nothing) -> run rtLogger (detached stderr)
        (_, Just con, _) ->
            bracket (openWindow con edgeDescription) closeWindow $ \w ->
                withLog logFile $ \logger toLog ->
                    run logger $
                        piped
                            Lines
                                { linesOut = \l -> toLog l >> windowLine w l
                                , linesErr = \l -> toLog l >> if isJust logFile then windowLine w l else printAbove con l
                                }
  where
    withLog Nothing body = body rtLogger (\_ -> pure ())
    withLog (Just f) body = withLogFile rtLogger f (\logger _ toLog -> body logger toLog)

-- | A unit as the plan names it: @demo-0.1 (exe:demo)@, the component
-- left out of a per-package unit.
unitName :: ConcreteUnit -> String
unitName unit = prettyShow (packageId unit) ++ component
  where
    component = maybe "" (\c -> " (" ++ c ++ ")") (Unit.unitComponentLabel (unitConfigured unit))

-- | A unit that is not the project's own builds to log files, one per
-- edge, in a directory of its own.
unitLogDirectory :: BuildTimeSettings -> ElaboratedSharedConfig -> ConcreteUnit -> Maybe FilePath
unitLogDirectory BuildTimeSettings{buildSettingLogDirectory} ElaboratedSharedConfig{pkgConfigCompiler, pkgConfigPlatform} unit
    | unitWorkspace (unitConfigured unit) = Nothing
    | otherwise = fmap (\mk -> mk pkgConfigCompiler pkgConfigPlatform (packageId unit) (installedUnitId unit)) buildSettingLogDirectory

-- | The log of a unit's edge, if the unit builds to log files.
edgeLogFile :: Runtime -> EdgeKey -> Maybe FilePath
edgeLogFile Runtime{rtSettings, rtShared, rtUnitOf, rtLogNames} key = do
    (unit, _) <- Map.lookup key rtUnitOf
    dir <- unitLogDirectory rtSettings rtShared unit
    name <- Map.lookup key rtLogNames
    pure (dir </> name)

-- | One command. A program that exits with a failure throws its exit
-- code, which the failure report renders when it adds anything.
runCommand :: Logger -> Stdio -> Runtime -> EdgeKey -> Edge FilePath -> Command FilePath -> IO ()
runCommand logger stdio rt@Runtime{rtRoot, rtLive} key e cmd = case cmd of
    Exec Run{runDirectory, runProgram, runArguments, runResponseFile, runEnvironment, runAbsolute} -> do
        env <- getEnvironment
        let program = case runProgram of
                Tool _ path -> path
                Path path -> path
            env' = overrideEnvironment env runEnvironment
            -- GHC colours its diagnostics only on a terminal, and through
            -- the live area its stderr is a pipe. The flag is added here,
            -- not in the graph: it changes no output and recompiles
            -- nothing, and the export must not carry it (DESIGN.md §13,
            -- "Terminal output"). Not for an edge with a log, which keeps
            -- plain text.
            colour = case (runProgram, rtLive) of
                (Tool "ghc" _, Just con)
                    | envProfile (consoleEnv con) /= NoTTY
                    , isNothing (edgeLogFile rt key) ->
                        ["-fdiagnostics-color=always"]
                _ -> []
            spell = map (renderArg (if runAbsolute then id else spellPath rtRoot runDirectory))
            exec extra = do
                code <- runProcess logger stdio (proc program (spell runArguments ++ extra ++ colour)){cwd = Just runDirectory, env = Just env'}
                case code of
                    ExitSuccess -> return ()
                    ExitFailure _ -> throwIO code
        case runResponseFile of
            Nothing -> exec []
            Just responseArgs ->
                withResponseFile logger defaultTempFileOptions (takeFileName program ++ ".rsp") Nothing (spell responseArgs) $ \path ->
                    exec ['@' : path]
    Write path bytes -> do
        createDirectoryIfMissing True (takeDirectory path)
        writeFileAtomic path bytes
    Copy from to -> do
        createDirectoryIfMissing True (takeDirectory to)
        copyFile from to
    CopyTree from to -> copyDirectoryRecursive logger from to
    Move from to -> do
        createDirectoryIfMissing True (takeDirectory to)
        renamePath from to
    RemoveFile path -> removeFileForcibly path
    RemoveTree path -> do
        exists <- doesDirectoryExist path
        when exists (removeDirectoryRecursive path)
    Touch path -> do
        exists <- doesFileExist path
        if exists
            then setModificationTime path =<< getCurrentTime
            else do
                createDirectoryIfMissing True (takeDirectory path)
                LBS.writeFile path LBS.empty
    Stamp path -> do
        let inputs = ordNub (edgeInputs e ++ edgeImplicitInputs e)
        digests <- mapM (\f -> (\d -> digestHex d ++ " " ++ f) <$> (hashFile =<< fromFilePath f)) inputs
        createDirectoryIfMissing True (takeDirectory path)
        writeFileAtomic path (toUTF8LBS (unlines digests))
    ResponseFile{responseFileTo, responseFileDirectory, responseFileArguments} -> do
        createDirectoryIfMissing True (takeDirectory responseFileTo)
        writeFileAtomic responseFileTo . toUTF8LBS . unlines $
            map (escapeResponseFileArg . renderArg (spellPath rtRoot responseFileDirectory)) responseFileArguments
    Fetch{} -> notRun "fetch"
    Unpack{} -> notRun "unpack"
    MakefileDyndep{..} -> do
        rules <- parseMakefile <$> readFile' dyndepMakefile
        let deps = ordNub (map (resolvePath dyndepDirectory) (moduleDependencies rules))
        writeFileAtomic dyndepTo (toUTF8LBS (renderDyndep [(t, deps) | t <- dyndepTargets]))
        writeFileAtomic dyndepDepfile (toUTF8LBS (renderDepfile dyndepTo deps))
  where
    notRun what = die' (what ++ " is the export's: latti build " ++ what ++ "s in-process before the graph is made (" ++ edgeDescription e ++ ")")

-- | The environment with the overrides applied.
overrideEnvironment :: [(String, String)] -> [(String, EnvValue)] -> [(String, String)]
overrideEnvironment env overrides =
    foldl apply env (resolveEnvironment env overrides)
  where
    apply vars (name, value) = case value of
        Just v -> (name, v) : filter ((/= name) . fst) vars
        Nothing -> filter ((/= name) . fst) vars

-- | A dyndep file, in Ninja's syntax, as the export's discovery script
-- writes it: one line per edge, with the objects to add to its inputs.
-- Paths are absolute here; the export's are relative to the root.
renderDyndep :: [(FilePath, [FilePath])] -> String
renderDyndep entries =
    unlines $
        "ninja_dyndep_version = 1"
            : [ "build " ++ escape target ++ ": dyndep" ++ (if null objects then "" else " | " ++ unwords (map escape objects))
              | (target, objects) <- entries
              ]
  where
    escape = concatMap (\c -> case c of ' ' -> "$ "; '$' -> "$$"; ':' -> "$:"; _ -> [c])

-- | The inputs a dyndep file adds to the edge with this output.
readDyndep :: FilePath -> FilePath -> IO [FilePath]
readDyndep target file = do
    contents <- readFile' file
    return $
        concat
            [ map unescape (splitArgs (drop 1 (dropWhile (/= '|') rest)))
            | line <- lines contents
            , Just entry <- [stripPrefix "build " line]
            , let (name, rest) = breakOn ": dyndep" entry
            , unescape name == target
            , '|' `elem` rest
            ]
  where
    unescape s = case s of
        '$' : ' ' : cs -> ' ' : unescape cs
        '$' : '$' : cs -> '$' : unescape cs
        '$' : ':' : cs -> ':' : unescape cs
        c : cs -> c : unescape cs
        [] -> []
    breakOn needle s = case s of
        [] -> ([], [])
        c : cs
            | needle `isPrefixOf` s -> ([], drop (length needle) s)
            | otherwise -> let (before, after) = breakOn needle cs in (c : before, after)
    -- Ninja's escape of a space is "$ ", which 'words' splits; the
    -- pieces are joined back before unescaping.
    splitArgs = joinEscaped . words
    joinEscaped ws = case ws of
        w : rest
            | not (null w) && last w == '$' -> case joinEscaped rest of
                w' : rest' -> (w ++ " " ++ w') : rest'
                [] -> [w]
            | otherwise -> w : joinEscaped rest
        [] -> []

-- | What an edge discovered it read, once it ran (DESIGN.md §11): the
-- files its dependency files name, and the files its
-- modules' splices declared, less what the edge wrote itself (the object
-- of a home module a splice loaded). A file that is not there is left
-- out, as is a dependency file that is not, since the edge read nothing
-- from either.
discoveredInputs :: Edge FilePath -> IO [FilePath]
discoveredInputs e@Edge{edgeDiscovered, edgeOutputs, edgeImplicitOutputs} = do
    found <- concat <$> mapM discovered edgeDiscovered
    let own = Set.fromList (map normalise (edgeOutputs ++ edgeImplicitOutputs))
    return (ordNub [f | f <- found, normalise f `Set.notMember` own, f /= edgeOutput e])
  where
    discovered d = case d of
        Depfile file dir -> do
            text <- readIfPresent file
            return [resolvePath dir dep | Rule _ deps <- maybe [] parseMakefile text, dep <- deps]
        InterfaceDumps{dumpsMakefile, dumpsDirectory, dumpsRunDirectory} -> do
            text <- readIfPresent dumpsMakefile
            fmap concat . sequence $
                [ map (resolvePath dumpsRunDirectory) <$> usages file
                | (_, src) <- moduleSources (maybe [] parseMakefile text)
                , file <- dumpFiles dumpsRunDirectory dumpsDirectory src
                ]
    readIfPresent file = do
        exists <- doesFileExist file
        if exists then Just <$> readFile' file else return Nothing
    -- A dump is the whole interface, megabytes for a large module: its
    -- usage lines are picked from the bytes before anything is decoded.
    usages file = do
        exists <- doesFileExist file
        if not exists
            then return []
            else do
                bytes <- BS.readFile file
                let picked = BS8.unlines (filter (BS8.pack "addDependentFile" `BS.isInfixOf`) (BS8.lines bytes))
                return (dependentFiles (T.unpack (T.decodeUtf8Lenient picked)))

--------------------------------------------------------------------------------
-- Building

-- | Where the traces live: in the project's cache directory, until the
-- store of DESIGN.md §9 holds them.
tracesFile :: DistDirLayout -> FilePath
tracesFile layout = distProjectCacheFile layout "traces"

-- | The traces of the last build; none when there is no file, or when it
-- cannot be read, which costs one rebuild and a warning.
loadTraces :: Logger -> DistDirLayout -> IO (Database EdgeKey)
loadTraces logger layout = do
    r <- loadDatabase =<< fromFilePath (tracesFile layout)
    case r of
        Right db -> return db
        Left err -> do
            logWarn logger ("Cannot read " ++ tracesFile layout ++ " (" ++ err ++ "); building everything.")
            return emptyDatabase

-- | Keep the traces for the next build.
saveTraces :: DistDirLayout -> Database EdgeKey -> IO ()
saveTraces layout db = do
    createDirectoryIfMissing True (takeDirectory (tracesFile layout))
    file <- fromFilePath (tracesFile layout)
    saveDatabase file db

-- | What the engine needs to run a graph, without a live area or reasons:
-- the build adds those.
newRuntime :: Logger -> BuildTimeSettings -> BuildEnvironment -> Graph OsPath -> IO Runtime
newRuntime logger settings BuildEnvironment{envShared} g = do
    extra <- localSourceInputs g
    started <- newIORef Set.empty
    Runtime logger settings envShared (unitsByEdge g) (logNames g) extra started Map.empty <$> newMVar () <*> pure (graphRoot g) <*> pure Nothing

-- | A graph ready for the engine, made once for the dry run and the build
-- that follows it: the runtime, which walks the workspace units' source
-- trees, the engine's graph, which checks the action graph, and the
-- targets.
data Prepared = Prepared
    { preparedGraph :: Graph OsPath
    , preparedRuntime :: Runtime
    , preparedEngine :: Engine.Graph EdgeKey (Edge OsPath)
    , preparedTargets :: [EdgeKey]
    }

prepareGraph :: Logger -> BuildTimeSettings -> BuildEnvironment -> Graph OsPath -> IO Prepared
prepareGraph logger settings env g = do
    rt <- newRuntime logger settings env g
    engine <- either (die' . ("the action graph is not a graph: " ++) . show) return (engineGraph rt g)
    -- The targets whose producer the engine graph has: a unit's outputs
    -- are its edges', so all of them.
    return Prepared{preparedGraph = g, preparedRuntime = rt, preparedEngine = engine, preparedTargets = mapMaybe (producer engine . fromOsPath) (targetsOf g)}

-- | The targets: what building each unit means, and its test runs.
targetsOf :: Graph OsPath -> [OsPath]
targetsOf g = concat [unitGraphOutputs u ++ unitGraphTests u | u <- graphUnits g]

-- | A test run is demanded every time it is asked for, as cabal runs tests
-- every time: its stamp goes before the dry run and the build, so that
-- the engine finds its output missing.
demandTests :: Graph OsPath -> IO ()
demandTests g = for_ (concatMap unitGraphTests (graphUnits g)) (\stamp -> removeFileForcibly =<< toFilePath stamp)

-- | Build the graph: every unit's outputs and test runs. The reasons are
-- why each unit builds, from 'checkGraph', which the unit's @Building@
-- line says. Returns what happened to each unit, for the failure report,
-- and the traces to keep.
buildGraph :: Maybe Console -> Map UnitId String -> Prepared -> Database EdgeKey -> IO (BuildOutcomes, Database EdgeKey)
buildGraph live reasons Prepared{preparedGraph = g, preparedRuntime, preparedEngine = engine, preparedTargets = targets} db = do
    let rt@Runtime{rtLogger = logger, rtSettings = settings} = preparedRuntime{rtLive = live, rtReasons = reasons}
        config =
            Config
                { configJobs = buildSettingNumJobs settings
                , configKeepGoing = buildSettingKeepGoing settings
                , configEvent = \case
                    Started k reason -> logDebug logger (describe k ++ ": " ++ showReason (graphRoot g) reason)
                    Finished k (Failed failure) -> logDebug logger (describe k ++ " failed: " ++ show failure)
                    Finished _ _ -> return ()
                }
        describe k = maybe (graphPath k) edgeDescription (lookupAction engine k)
    (result, db') <- build config (edgeRules rt) engine db targets
    outcomes <- traverse (either (fmap Left . withLogTail) (pure . Right)) (unitOutcomes rt g result)
    return (outcomes, db')

-- | The last lines of a failure's log, which the report shows: the output
-- the live area or the log file kept from the terminal.
withLogTail :: BuildFailure -> IO BuildFailure
withLogTail failure = case buildFailureLogFile failure of
    Nothing -> pure failure
    Just f -> do
        exists <- doesFileExist f
        ls <- if exists then lines . T.unpack . T.decodeUtf8Lenient <$> BS.readFile f else pure []
        pure failure{buildFailureLogTail = drop (length ls - logTailLines) ls}

-- | How many lines of a failed edge's log the report shows, as nix does.
logTailLines :: Int
logTailLines = 25

-- | What happened to each unit, from what happened to its edges. A unit
-- fails with the first of its edges that failed on its own, or of the
-- helper edges they waited on, which no other unit's report would name;
-- one whose edges only waited on another unit's failure did not build
-- because of that dependency, and one whose edges were stopped by a
-- failure elsewhere was not built.
unitOutcomes :: Runtime -> Graph OsPath -> Result EdgeKey -> BuildOutcomes
unitOutcomes rt g result =
    Map.fromList
        [ (installedUnitId unit, outcome unit unitGraphEdges)
        | UnitGraph{unitGraphUnit = unit, unitGraphEdges} <- graphUnits g
        ]
  where
    outcome unit edges =
        let failures = [(e, f) | e <- edges, Just (Failed f) <- [Map.lookup (edgeKey e) result]]
            -- An edge that failed on its own points at its log.
            own = [(r, edgeLogFile rt (edgeKey e)) | (e, f) <- failures, Just r <- [direct e f]]
            helpers = [(r, Nothing) | (_, Upstream k) <- failures, Just r <- [helperFailure k]]
            dependents =
                [ (DependentFailed (packageId dep), Nothing)
                | (_, Upstream k) <- failures
                , Just (dep, _) <- [Map.lookup k (rtUnitOf rt)]
                , installedUnitId dep /= installedUnitId unit
                ]
            stopped = [(BuildStopped, Nothing) | (_, Stopped) <- failures]
         in case own ++ helpers ++ dependents ++ stopped of
                (reason, logFile) : _ -> Left BuildFailure{buildFailureLogFile = logFile, buildFailureLogTail = [], buildFailureReason = reason}
                [] -> Right BuildResult

    -- The failure of a helper edge, followed from the producer an edge
    -- waited on to the one that failed on its own.
    helperEdges = Map.fromList [(edgeKey e, e) | e <- graphHelpers g]
    helperFailure k = do
        e <- Map.lookup k helperEdges
        Failed f <- Map.lookup k result
        case f of
            Upstream k' -> helperFailure k'
            _ -> direct e f

    direct e f = case f of
        ActionFailed ex -> Just (phase e ex)
        OutputNotWritten p -> Just (GracefulFailure (edgeDescription e ++ " did not write " ++ graphPath p))
        MissingInput p -> Just (GracefulFailure (edgeDescription e ++ " reads " ++ graphPath p ++ ", which does not exist"))
        Cycle ks -> Just (GracefulFailure ("the action graph has a cycle through the edges a discovery added: " ++ unwords (map graphPath ks)))
        UnknownKey k -> Just (GracefulFailure ("no edge produces " ++ graphPath k))
        Interrupted -> Just (GracefulFailure "interrupted")
        Upstream _ -> Nothing
        Stopped -> Nothing

    -- The phase the report names, from the kind of edge.
    phase Edge{edgeRule, edgeDescription} ex
        | edgeRule == "configure" || "setup configure" `isPrefixOf` edgeDescription = ConfigureFailed ex
        | edgeRule == "ghc-pkg" || "setup register" `isPrefixOf` edgeDescription = InstallFailed ex
        | edgeRule == "test" || "setup test" `isPrefixOf` edgeDescription = TestsFailed ex
        | otherwise = BuildFailed ex

--------------------------------------------------------------------------------
-- The dry run

-- | A unit in the plan report: up to date, or why it would build.
data UnitStatus
    = UnitUpToDate
    | UnitStale String

-- | What the dry run found.
data Checked = Checked
    { checkedUnits :: Map UnitId UnitStatus
    -- ^ What a build would do to each unit.
    , checkedCurrent :: Bool
    -- ^ Every edge the targets need is up to date: a build would run
    -- nothing, and need not be started.
    , checkedDatabase :: Database EdgeKey
    -- ^ The database given, with the digests of the files whose stamp
    -- changed refreshed: what a build starts from.
    , checkedRefreshed :: Bool
    -- ^ Whether any digest was refreshed, so that the database is worth
    -- keeping even when nothing builds.
    }

-- | What a build would do to each unit: the first of its edges that
-- would run, and why, or that a dependency would.
checkGraph :: Prepared -> Database EdgeKey -> IO Checked
checkGraph Prepared{preparedGraph = g, preparedRuntime = rt, preparedEngine = engine, preparedTargets = targets} db = do
    (statuses, db') <- check (edgeRules rt) engine db targets
    return
        Checked
            { checkedUnits = units statuses
            , checkedCurrent = all (== Current) statuses
            , checkedDatabase = db'
            , checkedRefreshed = databaseFiles db' /= databaseFiles db
            }
  where
    units statuses =
        Map.fromList
            [ (installedUnitId unit, status)
            | UnitGraph{unitGraphUnit = unit, unitGraphEdges} <- graphUnits g
            , let ofEdges = [(e, s) | e <- unitGraphEdges, Just s <- [Map.lookup (edgeKey e) statuses]]
                  -- A test run is always stale ('demandTests'); its stamp is
                  -- not the reason worth printing.
                  stale = [if edgePool e == Just ConsolePool then "test run" else showReason (graphRoot g) r | (e, Stale r) <- ofEdges]
                  downstream = [k | (_, Downstream k) <- ofEdges, maybe True ((/= installedUnitId unit) . installedUnitId . fst) (Map.lookup k (rtUnitOf rt))]
                  -- A helper's edge is no unit's (the dependency plugin).
                  helper = [k | k <- downstream, Map.notMember k (rtUnitOf rt)]
                  status = case (stale, helper, downstream) of
                    (r : _, _, _) -> UnitStale r
                    ([], _ : _, _) -> UnitStale "dependency plugin rebuilt"
                    ([], [], _ : _) -> UnitStale "dependency rebuilt"
                    ([], [], []) -> UnitUpToDate
            ]

-- | Why an edge runs, with paths relative to the root.
showReason :: FilePath -> Reason -> String
showReason root reason = case reason of
    NeverBuilt -> "first build"
    CommandChanged -> "its command changed"
    InputChanged p -> "file " ++ rel p ++ " changed"
    InputAdded p -> "file " ++ rel p ++ " added"
    InputRemoved p -> "file " ++ rel p ++ " removed"
    DiscoveredChanged p -> "file " ++ rel p ++ " changed"
    OutputMissing p -> rel p ++ " is missing"
    OutputChanged p -> rel p ++ " changed"
    InputMissing p -> rel p ++ " does not exist"
  where
    rel = relativePath root . graphPath

------------------------------------------------------------------------------
-- Build outcomes: what building the plan's units came to, the outcome of
-- each, for the failure report ("Latti.Orchestration").

-- | A summary of the outcome for building a whole set of packages.
type BuildOutcomes = Map UnitId BuildOutcome

-- | A summary of the outcome for building a single package: either success
-- or failure.
type BuildOutcome = Either BuildFailure BuildResult

-- | Information arising from successfully building a single package.
data BuildResult = BuildResult
    deriving Show

-- | Information arising from the failure to build a single package.
data BuildFailure = BuildFailure
    { buildFailureLogFile :: Maybe FilePath
    , buildFailureLogTail :: [String]
    -- ^ The last lines of the log, for the report.
    , buildFailureReason :: BuildFailureReason
    }
    deriving Show


-- | Detail on the reason that a package failed to build.
data BuildFailureReason
    = DependentFailed PackageId
    | -- | Not built: another unit's failure stopped the build, without
      -- @--keep-going@.
      BuildStopped
    | GracefulFailure String
    | ConfigureFailed SomeException
    | BuildFailed SomeException
    | TestsFailed SomeException
    | InstallFailed SomeException
    deriving Show
