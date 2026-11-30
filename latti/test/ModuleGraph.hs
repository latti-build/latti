{-# LANGUAGE LambdaCase #-}

-- | Tests for the dependency plugin's JSON ("Latti.Plugin", DESIGN.md
-- §10): what a module reads of other units. The project under
-- @test/module-graph@ is copied to a temporary directory and laid out as
-- a build lays it out; the plugin is built from the source latti carries,
-- with the GHC that compiled this suite, and run over the project's
-- @app@ component as a discovery edge runs it, against a package db that
-- holds the record of the @dep@ package and nothing else of it: no
-- module of @dep@ is compiled.
--
-- The properties: the JSON names, per module, the modules it imports
-- from other units, each with the interface GHC reads it from, also for
-- a unit of which only the record exists; it does so whatever
-- @-include-pkg-deps@ says, which decides the makefile alone; and it
-- says, per module, whether @TemplateHaskell@ or @QuasiQuotes@ is on, by
-- a pragma of the module or by the command line.
--
-- It needs @ghc@ and @ghc-pkg@ on the @PATH@, of the version that
-- compiled it, and nothing else: no network, no index. With a compiler
-- the plugin does not run on ('pluginRunsOn'), or with none found, it
-- says so and checks nothing.
module Main (main) where

import Control.Exception (finally)
import Control.Monad (filterM, forM_, unless)
import Data.ByteString.Lazy qualified as LBS
import Data.Char (chr, isDigit, isHexDigit, isSpace)
import Data.List (isInfixOf)
import Data.Map qualified as Map
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Version (showVersion, versionBranch)
import Distribution.Compiler (CompilerFlavor (GHC), CompilerId (..))
import Distribution.Simple.BuildPaths (mkSharedLibName)
import Distribution.System (buildPlatform)
import Distribution.Types.PackageName (unPackageName)
import Distribution.Types.UnitId (mkUnitId)
import Distribution.Version (Version, mkVersion)
import Latti.Plugin (pluginDependencies, pluginModule, pluginPackage, pluginRunsOn, pluginSource)
import Numeric (readHex)
import System.Directory (copyFile, createDirectoryIfMissing, doesDirectoryExist, doesFileExist, findExecutable, getTemporaryDirectory, listDirectory, makeAbsolute, removePathForcibly)
import System.Exit (ExitCode (..), exitFailure)
import System.FilePath (normalise, takeDirectory, (<.>), (</>))
import System.IO (hPutStrLn, stderr)
import System.Info (fullCompilerVersion)
import System.Process (CreateProcess (cwd), getCurrentPid, proc, readCreateProcessWithExitCode)
import Text.Read (readMaybe)

main :: IO ()
main =
    findToolchain >>= \case
        Left why -> putStrLn ("modulegraph: nothing checked: " ++ why)
        Right toolchain -> do
            fixture <- fixtureDirectory
            tmp <- getTemporaryDirectory
            pid <- getCurrentPid
            let top = tmp </> ("latti-modulegraph-test-" ++ show pid)
            removePathForcibly top
            results <- cases toolchain fixture top `finally` removePathForcibly top
            let failed = length (filter not results)
            unless (failed == 0) $ do
                putStrLn (show failed ++ " of " ++ show (length results) ++ " cases failed")
                exitFailure
            putStrLn (show (length results) ++ " cases passed")

--------------------------------------------------------------------------------
-- The compiler

data Toolchain = Toolchain
    { ghc :: FilePath
    , ghcPkg :: FilePath
    , ghcVersion :: Version
    }

-- | The GHC that compiled this suite and its @ghc-pkg@, from the @PATH@,
-- by the names ghcup gives them and then by the plain ones; or why the
-- plugin is not run.
findToolchain :: IO (Either String Toolchain)
findToolchain = do
    let version = showVersion fullCompilerVersion
        named name = [name ++ "-" ++ version, name]
        ofVersion flag path = do
            (code, out, _) <- readCreateProcessWithExitCode (proc path [flag]) ""
            return (code == ExitSuccess && listToMaybe (reverse (words out)) == Just version)
        search name flag = do
            found <- concat <$> mapM (fmap (maybe [] pure) . findExecutable) (named name)
            listToMaybe <$> filterM (ofVersion flag) found
    foundGhc <- search "ghc" "--numeric-version"
    foundGhcPkg <- search "ghc-pkg" "--version"
    case (foundGhc, foundGhcPkg) of
        (Nothing, _) -> return (Left ("no ghc " ++ version ++ " on the PATH"))
        (_, Nothing) -> return (Left ("no ghc-pkg " ++ version ++ " on the PATH"))
        (Just ghcPath, Just ghcPkgPath) -> do
            info <- run Nothing ghcPath ["--info"]
            let properties = Map.fromList (fromMaybe [] (readMaybe info))
                ghcVersion' = mkVersion (versionBranch fullCompilerVersion)
            return $
                if pluginRunsOn ghcVersion' properties
                    then Right Toolchain{ghc = ghcPath, ghcPkg = ghcPkgPath, ghcVersion = ghcVersion'}
                    else Left ("the dependency plugin does not run on ghc " ++ version ++ " (Latti.Plugin.pluginRunsOn)")

-- | A program's standard output; a failure stops the suite, with what
-- the program wrote.
run :: Maybe FilePath -> FilePath -> [String] -> IO String
run dir program args = do
    (code, out, err) <- readCreateProcessWithExitCode (proc program args){cwd = dir} ""
    case code of
        ExitSuccess -> return out
        ExitFailure n -> do
            hPutStrLn stderr (unwords (program : args) ++ ": exit " ++ show n)
            hPutStrLn stderr out
            hPutStrLn stderr err
            exitFailure

-- | A field of a package of the compiler's own db.
installedField :: Toolchain -> String -> String -> IO String
installedField Toolchain{ghcPkg} package field =
    trim <$> run Nothing ghcPkg ["--global", "--simple-output", "field", package, field]
  where
    trim = reverse . dropWhile isSpace . reverse . dropWhile isSpace

--------------------------------------------------------------------------------
-- The project, as a build lays it out

-- | @test/module-graph@, from @latti/@ or from the repository root.
fixtureDirectory :: IO FilePath
fixtureDirectory = do
    candidates <- filterM doesDirectoryExist ["test/module-graph", "latti/test/module-graph"]
    case candidates of
        dir : _ -> makeAbsolute dir
        [] -> do
            hPutStrLn stderr "modulegraph: test/module-graph not found; run from latti/ or from the repository root"
            exitFailure

copyTree :: FilePath -> FilePath -> IO ()
copyTree from to = do
    isDirectory <- doesDirectoryExist from
    if isDirectory
        then do
            createDirectoryIfMissing True to
            entries <- listDirectory from
            forM_ entries $ \entry -> copyTree (from </> entry) (to </> entry)
        else copyFile from to

writeFileIn :: FilePath -> String -> IO ()
writeFileIn path contents = do
    createDirectoryIfMissing True (takeDirectory path)
    writeFile path contents

depUnit, appUnit :: String
depUnit = "dep-0.1-inplace"
appUnit = "app-0.1-inplace"

-- | A unit's directory, from a package's directory, where GHC runs.
unitDirectory :: String -> FilePath
unitDirectory unit = ".." </> ".latti" </> "build" </> unit

-- | The plugin's package db, from a package's directory.
pluginDb :: FilePath
pluginDb = ".." </> ".latti" </> "helpers" </> pluginPackage </> "package.db"

-- | The plugin, built under the project as "Latti.Export" builds it: a
-- shared library against the compiler's boot packages by id, and a
-- record in a db of its own.
buildPlugin :: Toolchain -> FilePath -> IO ()
buildPlugin toolchain@Toolchain{ghc, ghcPkg, ghcVersion} project = do
    let dir = project </> ".latti" </> "helpers" </> pluginPackage
        source = "Latti" </> "Plugin" </> "MakeDeps.hs"
        library = "build" </> mkSharedLibName buildPlatform (CompilerId GHC ghcVersion) (mkUnitId pluginPackage)
    createDirectoryIfMissing True (dir </> takeDirectory source)
    createDirectoryIfMissing True (dir </> "build")
    LBS.writeFile (dir </> source) pluginSource
    deps <- mapM (\name -> installedField toolchain (unPackageName name) "id") pluginDependencies
    _ <-
        run (Just dir) ghc $
            ["--make", "-shared", "-dynamic", "-fPIC", "-dynload", "deploy", "-hisuf", "dyn_hi", "-osuf", "dyn_o"]
                ++ ["-hide-all-packages", "-no-user-package-db", "-package-env", "-"]
                ++ concat [["-package-id", dep] | dep <- deps]
                ++ ["-this-unit-id", pluginPackage, "-outputdir", "build", "-o", library, source]
    writeFileIn (dir </> "package.db" </> pluginPackage <.> "conf") . unlines $
        [ "name: " ++ pluginPackage
        , "version: 0"
        , "id: " ++ pluginPackage
        , "key: " ++ pluginPackage
        , "exposed: True"
        , "exposed-modules: " ++ pluginModule
        , "import-dirs: ${pkgroot}/build"
        , "library-dirs: ${pkgroot}/build"
        , "dynamic-library-dirs: ${pkgroot}/build"
        , "hs-libraries: HS" ++ pluginPackage
        , "depends: " ++ unwords deps
        ]
    _ <- run Nothing ghcPkg ["recache", "--package-db=" ++ dir </> "package.db"]
    return ()

-- | The record of the @dep@ package, as a register node writes one
-- before the unit's compiles: its db, and nothing under the directory
-- the record takes the interfaces from.
registerDep :: Toolchain -> FilePath -> String -> IO ()
registerDep Toolchain{ghcPkg} project base = do
    let db = project </> ".latti" </> "build" </> depUnit </> "package.db"
    writeFileIn (db </> depUnit <.> "conf") . unlines $
        [ "name: dep"
        , "version: 0.1"
        , "visibility: public"
        , "id: " ++ depUnit
        , "key: " ++ depUnit
        , "exposed: True"
        , "exposed-modules: Dep.Greeting"
        , "import-dirs: ${pkgroot}/build"
        , "library-dirs: ${pkgroot}/build"
        , "dynamic-library-dirs: ${pkgroot}/build"
        , "hs-libraries: HS" ++ depUnit
        , "depends: " ++ base
        ]
    _ <- run Nothing ghcPkg ["recache", "--package-db=" ++ db]
    return ()

-- | The module graph of the @app@ component, as its discovery edge
-- extracts it ("Latti.Analysis.Component"): in the package's directory,
-- the plugin loaded in the compiler's way, the closure's flags in a
-- response file the plugin is told of, and the flags given besides.
-- Returns the JSON and the makefile.
moduleGraph :: Toolchain -> FilePath -> String -> [String] -> [String] -> IO (String, String)
moduleGraph Toolchain{ghc} project name closure flags = do
    let build = unitDirectory appUnit </> "build"
        closureFile = build </> ("closure-" ++ name) <.> "rsp"
        json = build </> ("modules-" ++ name) <.> "json"
        makefile = build </> ("modules-" ++ name) <.> "make"
        package = project </> "app"
    writeFileIn (package </> closureFile) (unlines closure)
    _ <-
        run (Just package) ghc $
            ["-dynamic", "-outputdir", build, "-i", "-isrc", "-this-unit-id", appUnit, "-hide-all-packages", "-XHaskell2010"]
                ++ ["Plain", "Quoted", "Quoter", "Spliced", "Uses"]
                ++ ["-package-db", pluginDb, "-plugin-package", pluginPackage, "--frontend", pluginModule]
                ++ ["-ffrontend-opt", json, "-ffrontend-opt=@" ++ closureFile]
                ++ flags
                ++ ["-include-cpp-deps", "-dep-makefile", makefile]
    (,) <$> readFile (package </> json) <*> readFile (package </> makefile)

--------------------------------------------------------------------------------
-- The cases

-- | What the JSON says of a module, of the fields under test: the
-- modules of its own unit it imports, the modules of other units by
-- unit (the unit's id, the package's name, each module with its
-- interface), and whether it may run splices.
data Reads = Reads
    { readsHome :: [String]
    , readsOthers :: [(String, String, [(String, FilePath)])]
    , readsSplices :: Bool
    }
    deriving (Eq, Show)

cases :: Toolchain -> FilePath -> FilePath -> IO [Bool]
cases toolchain fixture top = do
    let project = top </> "project"
        package = project </> "app"
    copyTree fixture project
    buildPlugin toolchain project
    base <- installedField toolchain "base" "id"
    baseDir <- installedField toolchain "base" "import-dirs"
    th <- installedField toolchain "template-haskell" "id"
    thDir <- installedField toolchain "template-haskell" "import-dirs"
    registerDep toolchain project base
    let closure =
            ["-no-user-package-db", "-package-db", unitDirectory depUnit </> "package.db"]
                ++ concat [["-package-id", unit] | unit <- [base, depUnit, th]]
        -- An interface, as the plugin names it: where GHC's finder has
        -- it, the path normalised.
        interface dir path = normalise (dir </> path <.> "hi")
        depInterface = interface (unitDirectory depUnit </> "build") ("Dep" </> "Greeting")
        fromBase = (base, "base", [("Prelude", interface baseDir "Prelude")])
        fromTh modules = (th, "template-haskell", [(m, interface thDir path) | (m, path) <- modules])
        fromDep = (depUnit, "dep", [("Dep.Greeting", depInterface)])
        thModule = ("Language.Haskell.TH", "Language" </> "Haskell" </> "TH")
        thQuote = ("Language.Haskell.TH.Quote", "Language" </> "Haskell" </> "TH" </> "Quote")
        expected =
            [ ("Plain", Reads [] [fromBase] False)
            , ("Quoted", Reads ["Quoter"] [fromBase] True)
            , ("Quoter", Reads [] [fromBase, fromTh [thModule, thQuote]] False)
            , ("Spliced", Reads [] [fromBase, fromTh [thModule]] True)
            , ("Uses", Reads ["Plain"] [fromBase, fromDep] False)
            ]
        graph name flags = do
            (json, makefile) <- moduleGraph toolchain project name closure flags
            return (maybe (Left json) Right (moduleReads =<< parseJson json), makefile)

    -- As a discovery edge runs the plugin: without -include-pkg-deps.
    (edge, edgeMakefile) <- graph "edge" []
    -- The dependency was never compiled: the interface the JSON names
    -- for its module is not there, and GHC's own are.
    depCompiled <- doesFileExist (package </> depInterface)
    baseInstalled <- doesFileExist (interface baseDir "Prelude")
    -- With the flag: the same JSON, and a makefile that names the
    -- interfaces of other units too.
    (flagged, flaggedMakefile) <- graph "flagged" ["-include-pkg-deps"]
    -- With the extension on for the whole component.
    (everywhere, _) <- graph "everywhere" ["-XTemplateHaskell"]

    sequence
        [ check "the modules of other units, with their interfaces, and the splices" edge (Right expected)
        , check "only the record of the dependency exists" depCompiled False
        , check "an installed unit's interface is the file GHC reads" baseInstalled True
        , check "without -include-pkg-deps the makefile names no interface of another unit" (namesInterface edgeMakefile) False
        , check "with -include-pkg-deps the JSON is the same" flagged edge
        , check "with -include-pkg-deps the makefile names the dependency's interface" (namesInterface flaggedMakefile) True
        , check
            "an extension on the command line is on for every module"
            (fmap (map (fmap readsSplices)) everywhere)
            (Right [(m, True) | (m, _) <- expected])
        ]
  where
    namesInterface makefile = "Dep/Greeting.hi" `isInfixOf` makefile

check :: (Eq a, Show a) => String -> a -> a -> IO Bool
check name actual expected
    | actual == expected = return True
    | otherwise = do
        putStrLn ("FAIL " ++ name)
        putStrLn ("  expected: " ++ show expected)
        putStrLn ("  actual:   " ++ show actual)
        return False

-- | The fields under test of every module of the JSON, in its order.
moduleReads :: Json -> Maybe [(String, Reads)]
moduleReads = \case
    JObject modules -> mapM (\(name, value) -> (,) name <$> reads' value) modules
    _ -> Nothing
  where
    reads' value =
        Reads
            <$> (mapM string =<< array =<< field "modules" value)
            <*> (mapM package =<< array =<< field "packages" value)
            <*> (bool =<< field "splices" value)
    package value =
        (,,)
            <$> (string =<< field "id" value)
            <*> (string =<< field "name" value)
            <*> (mapM imported =<< array =<< field "modules" value)
    imported value = (,) <$> (string =<< field "name" value) <*> (string =<< field "interface" value)
    field name = \case
        JObject fields -> lookup name fields
        _ -> Nothing
    array = \case
        JArray values -> Just values
        _ -> Nothing
    string = \case
        JString s -> Just s
        _ -> Nothing
    bool = \case
        JBool b -> Just b
        _ -> Nothing

--------------------------------------------------------------------------------
-- JSON, as much of it as GHC's renderer writes

data Json
    = JObject [(String, Json)]
    | JArray [Json]
    | JString String
    | JNumber String
    | JBool Bool
    | JNull
    deriving (Eq, Show)

parseJson :: String -> Maybe Json
parseJson text = case value text of
    Just (json, rest) | all isSpace rest -> Just json
    _ -> Nothing
  where
    value s = case dropWhile isSpace s of
        '{' : rest -> members [] rest
        '[' : rest -> elements [] rest
        '"' : rest -> (\(str, rest') -> (JString str, rest')) <$> stringBody rest
        't' : 'r' : 'u' : 'e' : rest -> Just (JBool True, rest)
        'f' : 'a' : 'l' : 's' : 'e' : rest -> Just (JBool False, rest)
        'n' : 'u' : 'l' : 'l' : rest -> Just (JNull, rest)
        rest@(c : _)
            | isDigit c || c == '-' ->
                let (number, rest') = span (\d -> isDigit d || d `elem` "-+.eE") rest
                 in Just (JNumber number, rest')
        _ -> Nothing

    members acc s = case dropWhile isSpace s of
        '}' : rest -> Just (JObject (reverse acc), rest)
        ',' : rest | not (null acc) -> member acc rest
        rest | null acc -> member acc rest
        _ -> Nothing
    member acc s = case dropWhile isSpace s of
        '"' : rest -> do
            (key, rest') <- stringBody rest
            case dropWhile isSpace rest' of
                ':' : rest'' -> do
                    (v, rest''') <- value rest''
                    members ((key, v) : acc) rest'''
                _ -> Nothing
        _ -> Nothing

    elements acc s = case dropWhile isSpace s of
        ']' : rest -> Just (JArray (reverse acc), rest)
        ',' : rest | not (null acc) -> element acc rest
        rest | null acc -> element acc rest
        _ -> Nothing
    element acc s = do
        (v, rest) <- value s
        elements (v : acc) rest

    stringBody = go []
      where
        go acc = \case
            '"' : rest -> Just (reverse acc, rest)
            '\\' : 'u' : a : b : c : d : rest
                | all isHexDigit [a, b, c, d]
                , [(code, "")] <- readHex [a, b, c, d] ->
                    go (chr code : acc) rest
            '\\' : c : rest -> do
                unescaped <- lookup c (zip "\"\\/bfnrt" "\"\\/\b\f\n\r\t")
                go (unescaped : acc) rest
            c : rest -> go (c : acc) rest
            [] -> Nothing
