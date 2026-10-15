{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The inventory of a component's sources: the planning queries of
-- DESIGN.md §8, resolved before the component's actions are made and
-- recorded as fields (PLAN.md, action graph step 4). Which file is the
-- main module; which modules have a source a preprocessor turns into
-- Haskell, with which preprocessor, whether an @.hs-boot@ sits beside it,
-- and whether @hsc2hs@ will write a C file for it; and the modules a test
-- suite's @test-code-generators@ write, which run here because their
-- output names modules. This is the one place the in-library build reads
-- the source tree before building; "Latti.Analysis.Component" is a pure
-- function of the result.
module Latti.Analysis.Sources (
    ComponentSources (..),
    PreprocessedSource (..),
    inventory,
    buildTargetDirOf,
    hsc2hsWritesC,
) where

import Latti.Logger (Logger, logWarn)

import Distribution.CabalSpecVersion (CabalSpecVersion (..))
import Distribution.ModuleName (ModuleName)
import Distribution.PackageDescription as PD
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Build (AutogenFile (..), addExtraOtherModules, addSrcDir, benchmarkExeV10asExe, builtinAutogenFiles, generateCode, testSuiteExeV10AsExe)
import Distribution.Simple.BuildPaths (autogenComponentModulesDir, autogenPackageModulesDir)
import Distribution.Simple.CCompiler (cSourceExtensions)
import Distribution.Simple.Errors (CabalException (..))
import Distribution.Simple.GHC.Build.Utils (exeMainModuleName, isHaskell)
import Distribution.Simple.Glob (matchDirFileGlob)
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.PreProcess (Preprocessor (..), Suffix (..), builtinHaskellSuffixes, knownSuffixHandlers, ppSuffixes)
import Distribution.Simple.Utils (dieWithException, findFileCwdWithExtension, findFileCwdWithExtension', findFirstFile, ordNub)
import Distribution.Types.TargetInfo (TargetInfo (..))
import Distribution.Utils.Path

import qualified Data.ByteString.Char8 as BS8
import qualified Data.Map as Map
import qualified Distribution.ModuleName as ModuleName
import Data.Char (isAlphaNum, isSpace)
import Data.List (intercalate)
import Data.Maybe (catMaybes, fromMaybe, isNothing, mapMaybe)
import Data.Traversable (for)
import System.Directory (doesFileExist)
import System.FilePath (replaceExtension, splitDirectories, takeExtension)

-- | What the inventory found.
data ComponentSources = ComponentSources
    { sourcesComponent :: Component
    -- ^ The component as built: a test suite or a benchmark as an
    -- executable, with the modules its code generators wrote and the
    -- directory they wrote them in.
    , sourcesMain :: Maybe (SymbolicPath Pkg File)
    -- ^ An executable-like component's main file, as found, or as the
    -- preprocessor will write it. Not necessarily Haskell.
    , sourcesModules :: [ModuleName]
    -- ^ The modules to compile, the main module excepted.
    , sourcesPreprocessed :: [PreprocessedSource]
    -- ^ The modules, and the main file, that a preprocessor writes.
    , sourcesFound :: [SymbolicPath Pkg File]
    -- ^ The sources found as they are: the modules' Haskell files that
    -- no preprocessor writes, their @.hs-boot@ files, and the main file
    -- when it was found rather than predicted. What the compile reads
    -- besides the preprocessed and generated modules; the export names
    -- them as its inputs.
    , sourcesInstallIncludes :: [(FilePath, SymbolicPath Pkg File)]
    -- ^ A library's @install-includes@: each header's name under the
    -- unit's @include/@, and where it was found, in the package's
    -- include directories or the build directory, as Cabal's install
    -- looked (DESIGN.md §17, 2026-10-15). Empty for other components.
    , sourcesDataFiles :: [(SymbolicPath Pkg File, FilePath)]
    -- ^ The package's @data-files@, as the globs match them: each file
    -- and its name under the unit's @data/@.
    }

-- | A source a preprocessor turns into a Haskell module.
data PreprocessedSource = PreprocessedSource
    { ppsPreprocessor :: Preprocessor
    , ppsSourceDir :: SymbolicPath Pkg (Dir Source)
    -- ^ The source directory it was found in.
    , ppsSourceFile :: RelativePath Source File
    -- ^ The file under it: the module's path with the suffix.
    , ppsHsBoot :: Bool
    -- ^ An @.hs-boot@ sits beside it, to be copied beside the output.
    , ppsWritesC :: Bool
    -- ^ @hsc2hs@ will write a C file and a header beside the output,
    -- because the source has a @#def@.
    }

{- Note [Build Target Dir vs Target Dir]
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Where to place the build result (targetDir) and the build artifacts (buildTargetDir).

\* For libraries, targetDir == buildTargetDir, where both the library and
artifacts are put together.

\* For executables or foreign libs, buildTargetDir == targetDir/<name-of-target-dir>-tmp, where
    the targetDir is the location where the target (e.g. the executable) is written to
    and buildTargetDir is where the compilation artifacts (e.g. Main.o) will live
  Arguably, this difference should not exist (#9498) (TODO)

For instance, for a component `cabal-benchmarks`:
  targetDir == <buildDir>/cabal-benchmarks
  buildTargetDir == <buildDir>/cabal-benchmarks/cabal-benchmarks-tmp

Or, for a library `Cabal`:
  targetDir == <buildDir>/.
  buildTargetDir == targetDir

Cabal shortened a library's buildTargetDir relative to the working
directory here, against the command-line length limit. latti's build
directory is relative to the package already, so there is nothing to
shorten, and the paths are used as they are.
-}

-- | Where a component's artifacts go. See Note [Build Target Dir vs Target Dir].
buildTargetDirOf :: LocalBuildInfo -> ComponentLocalBuildInfo -> Bool -> SymbolicPath Pkg ('Dir Artifacts)
buildTargetDirOf lbi clbi isLib
    -- Libraries use the target dir for building (see above)
    | isLib = coerceSymbolicPath targetDir
    -- In other cases, use targetDir/<name-of-target-dir>-tmp
    | targetDirName : _ <- reverse $ splitDirectories $ getSymbolicPath targetDir =
        coerceSymbolicPath targetDir </> makeRelativePathEx (targetDirName ++ "-tmp")
    | otherwise = error "buildTargetDirOf: targetDir is empty"
  where
    targetDir = componentBuildDir lbi clbi

-- | The inventory of one component. Fails as Cabal's preprocessing did:
-- a library, foreign library or executable module with no source at all,
-- or a main file that is nowhere, is an error here; a test suite's or
-- benchmark's missing module is left for the compiler to report.
inventory :: Logger -> LocalBuildInfo -> TargetInfo -> IO ComponentSources
inventory logger lbi target0 = do
    -- The component as built: a test suite or a benchmark is an
    -- executable, with the modules its code generators write.
    comp <- case targetComponent target0 of
        CTest TestSuite{testInterface = TestSuiteUnsupported tt} ->
            dieWithException (NoSupportBuildingTestSuite tt)
        CTest TestSuite{testInterface = TestSuiteLibV09 v _} ->
            -- The detailed-0.9 interface is a non-goal (DESIGN.md §15).
            dieWithException (NoSupportBuildingTestSuite (TestTypeLib v))
        CBench Benchmark{benchmarkInterface = BenchmarkUnsupported tt} ->
            dieWithException (NoSupportBuildingBenchMark tt)
        CTest test@TestSuite{testInterface = TestSuiteExeV10{}} -> do
            (genDir, generated) <- generateCode (testCodeGenerators test) (testName test) pkg (testBuildInfo test) lbi clbi logger
            let exe = testSuiteExeV10AsExe test
            return (CExe exe{buildInfo = addSrcDir (addExtraOtherModules (buildInfo exe) generated) genDir})
        CBench bm -> return (CExe (benchmarkExeV10asExe bm))
        c -> return c
    let bi = componentBuildInfo comp
        isLib = case comp of
            CLib{} -> True
            _ -> False
        buildTargetDir = buildTargetDirOf lbi clbi isLib
        searchDirs = hsSourceDirs bi ++ [autogenComponentModulesDir lbi clbi, autogenPackageModulesDir lbi]
        -- A test suite's or benchmark's module may be missing: Cabal
        -- left that to the compiler, as its main file could be written
        -- later by a code generator.
        failOnMissing = case targetComponent target0 of
            CTest{} -> False
            CBench{} -> False
            _ -> True

    -- The modules, and the preprocessed ones among them.
    let modules0 = case comp of
            CLib lib -> allLibModules lib clbi
            CFLib flib -> foreignLibModules flib
            CExe exe -> otherModules (buildInfo exe)
            CTest{} -> error "inventory: a test suite is an executable here"
            CBench{} -> error "inventory: a benchmark is an executable here"
    moduleSources <-
        catMaybes <$> for modules0 (\m -> lookupSource buildTargetDir searchDirs (moduleNameSymbolicPath m) failOnMissing)
    let preprocessedModules = [pps | Right pps <- moduleSources]
    foundModules <- fmap concat . for [file | Left file <- moduleSources] $ \file -> do
        boot <- doesFileExist (replaceExtension (i file) "hs-boot")
        return (file : [makeSymbolicPath (replaceExtension (getSymbolicPath file) "hs-boot") | boot])

    -- The main file: found where Cabal looked after preprocessing, the
    -- build directory first, or predicted when a preprocessor writes it.
    (main, preprocessedMain, foundMain, modules) <- case comp of
        CExe Executable{buildInfo = bi', modulePath} -> do
            let stem = dropExtensionsSymbolicPath modulePath
            source <- lookupSource buildTargetDir (hsSourceDirs bi') stem failOnMissing
            (mainFile, pps) <- case source of
                Just (Right pps) -> return (coerceSymbolicPath buildTargetDir </> (stem <.> "hs"), Just pps)
                _ -> do
                    found <- findFirstFile i [dir </> modulePath | dir <- ordNub (coerceSymbolicPath buildTargetDir : hsSourceDirs bi')]
                    (,) <$> maybe (dieWithException (FindFile (getSymbolicPath modulePath))) return found <*> pure Nothing
            mods <- exeLikeModules mainFile bi'
            return (Just mainFile, pps, [mainFile | isNothing pps], mods)
        _ -> return (Nothing, Nothing, [], modules0)

    -- What an installed package exposes beyond its libraries, found
    -- here and copied by the component's actions: the install-includes
    -- of a library, and the package's data files.
    installIncludesFound <- case comp of
        CLib lib -> findInstallIncludes (libBuildInfo lib)
        CFLib flib -> findInstallIncludes (foreignLibBuildInfo flib)
        _ -> return []
    dataFilesFound <- matchDataFiles

    return
        ComponentSources
            { sourcesComponent = comp
            , sourcesMain = main
            , sourcesModules = modules
            , sourcesPreprocessed = preprocessedModules ++ maybe [] pure preprocessedMain
            , sourcesFound = foundModules ++ foundMain
            , sourcesInstallIncludes = installIncludesFound
            , sourcesDataFiles = dataFilesFound
            }
  where
    -- Each header of install-includes, looked for under the package
    -- directory and under the component's build directory, in the
    -- package directory itself and its relative include-dirs.
    findInstallIncludes :: BuildInfo -> IO [(FilePath, SymbolicPath Pkg File)]
    findInstallIncludes bi' =
        for (installIncludes bi') $ \header -> do
            let name = getSymbolicPath header
                candidates =
                    [ root </> dir </> makeRelativePathEx name
                    | dir <- sameDirectory : mapMaybe symbolicPathRelative_maybe (includeDirs bi')
                    , root <- [sameDirectory, coerceSymbolicPath (componentBuildDir lbi clbi)]
                    ]
            found <- findFirstFile i candidates
            case found of
                Just file -> return (name, file)
                Nothing -> dieWithException (CantFindIncludeFile name (map i candidates))

    -- The data-files globs, matched under the package's data-dir.
    matchDataFiles :: IO [(SymbolicPath Pkg File, FilePath)]
    matchDataFiles =
        fmap concat . for (dataFiles pkg) $ \glob -> do
            files <- matchDirFileGlob logger (specVersion pkg) (Just dataDirCWD) glob
            return [(dataDir pkg </> file, getSymbolicPath file) | file <- files]
      where
        dataDirCWD :: SymbolicPath CWD (Dir DataDir)
        dataDirCWD = makeSymbolicPath (i (dataDir pkg))

    pkg = localPkgDescr lbi
    clbi = targetCLBI target0
    mbWorkDir = mbWorkDirLBI lbi
    i :: SymbolicPath Pkg to -> FilePath
    i = interpretSymbolicPathLBI lbi

    -- The one source a preprocessor is run on for this module path, if
    -- there is one; else the plain source, looked for in the build
    -- directory too, or nothing when there is none and that is allowed.
    lookupSource ::
        SymbolicPath Pkg ('Dir Artifacts) ->
        [SymbolicPath Pkg (Dir Source)] ->
        RelativePath Source File ->
        Bool ->
        IO (Maybe (Either (SymbolicPath Pkg File) PreprocessedSource))
    lookupSource buildTargetDir dirs base failOnMissing = do
        found <- findFileCwdWithExtension' mbWorkDir (ppSuffixes knownSuffixHandlers) dirs base
        case found of
            Just (dir, file) -> do
                let pp = fromMaybe (error "inventory: a suffix without its preprocessor") $
                        lookup (Suffix (drop 1 (takeExtension (getSymbolicPath file)))) knownSuffixHandlers
                    source = i (dir </> file)
                hsBoot <- doesFileExist (replaceExtension source "hs-boot")
                writesC <-
                    if pp == Hsc2hs
                        then hsc2hsWritesC . BS8.unpack <$> BS8.readFile source
                        else return False
                return $
                    Just $
                        Right
                            PreprocessedSource
                                { ppsPreprocessor = pp
                                , ppsSourceDir = dir
                                , ppsSourceFile = file
                                , ppsHsBoot = hsBoot
                                , ppsWritesC = writesC
                                }
            Nothing -> do
                -- No preprocessable source: look for an ordinary one,
                -- in the build directory too, to make sure one exists
                -- at all for this module.
                plain <- findFileCwdWithExtension mbWorkDir builtinSuffixes (coerceSymbolicPath buildTargetDir : dirs) base
                if isNothing plain && failOnMissing && getSymbolicPath base `notElem` autogenModulePaths
                    then
                        dieWithException $
                            CantFindSourceForPreProcessFile $
                                "can't find source for "
                                    ++ getSymbolicPath base
                                    ++ " in "
                                    ++ intercalate ", " (map getSymbolicPath dirs)
                    else return (Left <$> plain)
    builtinSuffixes = builtinHaskellSuffixes ++ map Suffix cSourceExtensions

    -- The generated modules are written by the autogen action, after
    -- this inventory; their sources are not looked for.
    autogenModulePaths =
        [ModuleName.toFilePath m | AutogenModule m _ <- Map.keys (builtinAutogenFiles pkg lbi clbi)]

    -- The modules of an executable-like component, less the main module
    -- when it is listed among them.
    exeLikeModules :: SymbolicPath Pkg File -> BuildInfo -> IO [ModuleName]
    exeLikeModules mainFile bnfo
        | isHaskell (getSymbolicPath mainFile)
        , PD.specVersion pkg < CabalSpecV2_0
        , mainModName `elem` otherModNames = do
            -- The cabal manual clearly states that `other-modules` is
            -- intended for non-main modules.  However, there's at least one
            -- important package on Hackage (happy-1.19.5) which
            -- violates this. We workaround this here so that we don't
            -- invoke GHC with e.g.  'ghc --make Main src/Main.hs' which
            -- would result in GHC complaining about duplicate Main
            -- modules.
            --
            -- Finally, we only enable this workaround for
            -- specVersion < 2, as 'cabal-version:>=2.0' cabal files
            -- have no excuse anymore to keep doing it wrong... ;-)
            logWarn logger $
                "Enabling workaround for Main module '"
                    ++ prettyShow mainModName
                    ++ "' listed in 'other-modules' illegally!"
            return (filter (/= mainModName) otherModNames)
        | otherwise = return otherModNames
      where
        mainModName = exeMainModuleName bnfo
        otherModNames = otherModules bnfo

-- | Whether @hsc2hs@ writes a C file for this source: it does exactly
-- when the source has a @#def@ directive (hsc2hs 0.68's
-- @DirectCodegen@: @needsC = any ((== "def") . key) specials@). A
-- directive is @#@, optional space, an optional @{@, optional space,
-- then the keyword; @##@ is a literal hash.
hsc2hsWritesC :: String -> Bool
hsc2hsWritesC = go
  where
    go ('#' : '#' : rest) = go rest
    go ('#' : rest)
        | isDef (braced (dropWhile isSpace rest)) = True
        | otherwise = go rest
    go (_ : rest) = go rest
    go [] = False
    braced ('{' : rest) = dropWhile isSpace rest
    braced rest = rest
    isDef ('d' : 'e' : 'f' : rest) = case rest of
        c : _ -> not (isAlphaNum c || c == '_')
        [] -> True
    isDef _ = False
