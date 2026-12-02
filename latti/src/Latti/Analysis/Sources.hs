{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The inventory of a component's sources: the planning queries of
-- DESIGN.md §8, resolved before the component's actions are made and
-- recorded as fields. Which file is the main module; which modules have a
-- source a preprocessor turns into Haskell, with which preprocessor,
-- whether an @.hs-boot@ sits beside it, and whether @hsc2hs@ will write a
-- C file for it. It reads the component as the unit holds it
-- ("Latti.Unit"): its kind, its main file, its modules and where they
-- are looked for. This is the one place the in-library build reads the
-- source tree before building; "Latti.Analysis.Component" is a pure
-- function of the result.
--
-- A module's file, a main file and an @.hs-boot@ are looked for in the
-- listings of the directories they may be in ("Latti.Analysis.Listing"),
-- read once each for the whole graph, and never asked of the file system
-- by name.
--
-- It looks for modules and main files in source directories only, never
-- in a directory the build writes (the unit's build directory, its
-- autogen directories), so the plan is the same before a build and after
-- one (DESIGN.md §8). A generated module is the output of the action that
-- writes it, not a file found on disk. The one exception is an
-- install-include, which is also looked for under the component's build
-- directory, where a configure script run during the analysis may have
-- written it.
module Latti.Analysis.Sources (
    ComponentSources (..),
    PreprocessedSource (..),
    inventory,
    hsc2hsWritesC,
) where

import Latti.Analysis.Compile (mainModuleName)
import Latti.Analysis.Link (libraryModules)
import Latti.Analysis.Linked (Linked (..))
import Latti.Analysis.Listing (Listings, caseVariants, listed)
import Latti.Analysis.Preprocess (Preprocessor (..), suffixPreprocessors)
import Latti.Analysis.Setting
import Latti.Logger (Logger, logWarn)
import Latti.Path (fromFilePath, pathText)
import Latti.Unit (Unit, UnitOf (..))
import qualified Latti.Unit as Unit

import Distribution.CabalSpecVersion (CabalSpecVersion (..))
import Distribution.ModuleName (ModuleName)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Errors (CabalException (..))
import Distribution.Simple.GHC.Build.Utils (isHaskell)
import Distribution.Simple.Glob (matchDirFileGlob)
import Distribution.Simple.PreProcess.Types (Suffix (..), builtinHaskellSuffixes)
import Distribution.Simple.Utils (dieWithException, findFirstFile, ordNub)
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.Generic (isAbsoluteOnAnyPlatform)
import Distribution.Utils.Path

import qualified Data.ByteString.Char8 as BS8
import qualified Distribution.ModuleName as ModuleName
import Data.Char (isAlphaNum, isSpace)
import Data.List (intercalate)
import Data.Maybe (catMaybes, fromMaybe, isNothing)
import Data.Traversable (for)
import System.Directory (doesDirectoryExist)
import qualified System.FilePath as FilePath
import System.FilePath (replaceExtension, takeExtension)

-- | What the inventory found.
data ComponentSources = ComponentSources
    { sourcesDirs :: [FilePath]
    -- ^ Where the component's modules were looked for, in order, each
    -- as a step spells it: the component's source directories; before
    -- them, for a test suite, the directory its code generators would
    -- write into, as Cabal has it whether it has any or not; after them,
    -- the directory of preprocessed sources a tarball ships, when it
    -- ships one.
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
    -- looks (latti/README.md). Empty for other components.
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

\* buildTargetDir is the component's build directory for every component:
where its preprocessed sources, objects and interfaces go.

\* For libraries and foreign libraries, targetDir == buildTargetDir: the
library is written beside its artifacts.

\* For executables, test suites and benchmarks, targetDir is the unit's
bin/, where the executable is linked, so a unit's executables are at
<unit>/bin/<name> (latti/README.md).

Cabal links an executable into its build directory, <buildDir>/<name>,
and has to move the artifacts one level down, to <buildDir>/<name>/<name>-tmp,
so that a module directory cannot clash with the executable (#9498).
With the executable outside the build directory, there is nothing to
separate.

For instance, for an executable `latti`:
  targetDir == <unit>/bin
  buildTargetDir == <buildDir>/latti

Or, for a library `Cabal`:
  targetDir == <buildDir>/.
  buildTargetDir == targetDir

Cabal shortened a library's buildTargetDir relative to the working
directory here, against the command-line length limit. latti's build
directory is relative to the package already, so there is nothing to
shorten, and the paths are used as they are.
-}

-- | The inventory of one component of a unit, whose sources are in the
-- directory given. Fails as Cabal's preprocessing does: a library or
-- executable module with no source at all, or a main file that is
-- nowhere, is an error here; a test suite's or benchmark's missing
-- module is left for the compiler to report. A test suite or a benchmark
-- of a kind Lattice does not build is refused. The generated modules,
-- which the autogen action writes, are not looked for. The listings are
-- the graph's: components that share a source directory read it once.
inventory :: Logger -> Listings -> Bool -> [ModuleName] -> SymbolicPath CWD (Dir Pkg) -> Unit -> Setting -> Target -> IO ComponentSources
inventory logger listings fromTarball generatedModules workDir unit setting target = do
    -- A program's main file, as the component names it.
    mainIs <- case Unit.componentKind component of
        Unit.UnsupportedTestSuite kind -> dieWithException (NoSupportBuildingTestSuite kind)
        Unit.UnsupportedBenchmark kind -> dieWithException (NoSupportBuildingBenchMark kind)
        Unit.Program{Unit.programMain} -> return (Just (makeRelativePathEx programMain))
        Unit.Library{} -> return Nothing
    shipped <- shippedSources
    let sourceDirs = ownDirs ++ maybe [] (pure . getSymbolicPath) shipped
        searchDirs :: [SymbolicPath Pkg (Dir Source)]
        searchDirs = map makeSymbolicPath sourceDirs
        -- A test suite's or benchmark's module may be missing: Cabal
        -- left that to the compiler, as its main file could be written
        -- later by a code generator.
        failOnMissing = case linkedName l of
            CTestName{} -> False
            CBenchName{} -> False
            _ -> True

    -- The modules, and the preprocessed ones among them.
    let modules0
            | isLibrary target = libraryModules target
            | otherwise = Unit.buildOtherModules fields
    moduleSources <-
        catMaybes <$> for modules0 (\m -> lookupSource searchDirs (moduleNameSymbolicPath m) failOnMissing)
    let preprocessedModules = [pps | Right pps <- moduleSources]
    foundModules <- fmap concat . for [found | Left found <- moduleSources] $ \(dir, file) -> do
        boot <- present dir (hsBootOf file)
        return ((dir </> file) : [dir </> hsBootOf file | boot])

    -- The main file: found in the source directories, or predicted when
    -- a preprocessor writes it.
    (main, preprocessedMain, foundMain, modules) <- case mainIs of
        Just modulePath -> do
            let stem = dropExtensionsSymbolicPath modulePath
            source <- lookupSource searchDirs stem failOnMissing
            (mainFile, pps) <- case source of
                Just (Right pps) -> return (buildTargetDir </> (stem <.> "hs"), Just pps)
                _ -> do
                    found <- firstPresent [(dir, modulePath) | dir <- ordNub searchDirs]
                    (,) <$> maybe (dieWithException (FindFile (getSymbolicPath modulePath))) (return . uncurry (</>)) found <*> pure Nothing
            mods <- programModules mainFile
            return (Just mainFile, pps, [mainFile | isNothing pps], mods)
        Nothing -> return (Nothing, Nothing, [], modules0)

    -- What an installed package exposes beyond its libraries, found
    -- here and copied by the component's actions: the install-includes
    -- of a library, and the package's data files.
    installIncludesFound <- if isLibrary target then findInstallIncludes else return []
    dataFilesFound <- matchDataFiles

    return
        ComponentSources
            { sourcesDirs = sourceDirs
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
    findInstallIncludes :: IO [(FilePath, SymbolicPath Pkg File)]
    findInstallIncludes =
        for (Unit.buildInstallIncludes fields) $ \name -> do
            let candidates =
                    [ root </> dir </> makeRelativePathEx name
                    | dir <- sameDirectory : [makeRelativePathEx d | d <- map spell (Unit.buildIncludeDirs fields), not (isAbsoluteOnAnyPlatform d)]
                    , root <- [sameDirectory, makeSymbolicPath (componentBuildDirectory setting l)]
                    ]
            found <- findFirstFile i candidates
            case found of
                Just file -> return (name, file)
                Nothing -> dieWithException (CantFindIncludeFile name (map i candidates))

    -- The data-files globs, matched under the package's data-dir.
    matchDataFiles :: IO [(SymbolicPath Pkg File, FilePath)]
    matchDataFiles =
        fmap concat . for (unitDataFiles unit) $ \glob -> do
            files <- matchDirFileGlob logger (unitSpecVersion unit) (Just dataDirCWD) (makeRelativePathEx glob)
            return [(dataDir </> file, getSymbolicPath file) | file <- files]
      where
        dataDir :: SymbolicPath Pkg (Dir DataDir)
        dataDir = makeSymbolicPath (spell (unitDataDir unit))
        dataDirCWD :: SymbolicPath CWD (Dir DataDir)
        dataDirCWD = makeSymbolicPath (i dataDir)

    -- Some old packages' tarballs ship a dist/ of preprocessed sources,
    -- written by the Cabal that made the sdist, for a tool the builder
    -- might lack. It is part of the unpacked source tree, and is searched
    -- as one more source directory of the component, after its own, at
    -- the place that Cabal's layout gives the component (dist/build for
    -- the library, dist/build/<name>/<name>-tmp for an executable, a test
    -- suite or a benchmark). A workspace package's dist/ is an old
    -- build's output, and is not looked at.
    shippedSources :: IO (Maybe (SymbolicPath Pkg (Dir Source)))
    shippedSources
        | not fromTarball = return Nothing
        | Just dir <- shippedDir = do
            shipped <- doesDirectoryExist (i dir)
            return (if shipped then Just dir else Nothing)
        | otherwise = return Nothing
    shippedDir :: Maybe (SymbolicPath Pkg (Dir Source))
    shippedDir = case linkedName l of
        CLibName LMainLibName -> Just (makeSymbolicPath (FilePath.joinPath ["dist", "build"]))
        CLibName LSubLibName{} -> Nothing
        CFLibName{} -> Nothing
        name | Just n <- programName name -> Just (makeSymbolicPath (FilePath.joinPath ["dist", "build", n, n ++ "-tmp"]))
        _ -> Nothing
    programName name = case name of
        CExeName n -> Just (unUnqualComponentName n)
        CTestName n -> Just (unUnqualComponentName n)
        CBenchName n -> Just (unUnqualComponentName n)
        _ -> Nothing

    -- The component's own source directories, as a step spells them;
    -- for a test suite, with the directory its code generators would
    -- write into before them, which Cabal adds whether it has any or
    -- not.
    ownDirs = case linkedName l of
        CTestName name ->
            let n = unUnqualComponentName name
             in ordNub ((buildDirectory setting FilePath.</> (n FilePath.</> n ++ "-gen")) : dirs)
        _ -> dirs
      where
        dirs = map spell (Unit.buildSourceDirs fields)

    component = targetComponent target
    fields = Unit.componentBuild component
    l = targetLinked target
    buildTargetDir :: SymbolicPath Pkg (Dir Source)
    buildTargetDir = makeSymbolicPath (componentBuildDirectory setting l)
    mbWorkDir = Just workDir
    i :: SymbolicPath Pkg to -> FilePath
    i = interpretSymbolicPath mbWorkDir

    -- The one source a preprocessor is run on for this module path, if
    -- there is one; else the plain source, or nothing when there is none
    -- and that is allowed.
    lookupSource ::
        [SymbolicPath Pkg (Dir Source)] ->
        RelativePath Source File ->
        Bool ->
        IO (Maybe (Either (SymbolicPath Pkg (Dir Source), RelativePath Source File) PreprocessedSource))
    lookupSource dirs base failOnMissing = do
        found <- withSuffix (map fst suffixPreprocessors) dirs base
        case found of
            Just (dir, file) -> do
                let pp = fromMaybe (error "inventory: a suffix without its preprocessor") $
                        lookup (Suffix (drop 1 (takeExtension (getSymbolicPath file)))) suffixPreprocessors
                    source = i (dir </> file)
                hsBoot <- present dir (hsBootOf file)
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
                -- to make sure one exists at all for this module. A
                -- builtin generated module has none: the autogen action
                -- writes it.
                plain <- withSuffix builtinSuffixes dirs base
                if isNothing plain && failOnMissing && getSymbolicPath base `notElem` autogenModulePaths
                    then do
                        misspelt <- differingInCase (map fst suffixPreprocessors ++ builtinSuffixes) dirs base
                        dieWithException $
                            CantFindSourceForPreProcessFile $
                                "can't find source for "
                                    ++ getSymbolicPath base
                                    ++ " in "
                                    ++ intercalate ", " (map getSymbolicPath dirs)
                                    ++ concat ["; " ++ file ++ " differs only in case, and a module's file has its exact name" | file <- misspelt]
                    else return (Left <$> plain)
    builtinSuffixes = builtinHaskellSuffixes ++ map Suffix cSourceExtensions

    -- The first of the file's candidates that is there: the directories
    -- in order and, in each, the suffixes in order, as Cabal's
    -- @findFileCwdWithExtension'@ looks. The answer is the directory it
    -- was found in and the file below it.
    withSuffix ::
        [Suffix] ->
        [SymbolicPath Pkg (Dir Source)] ->
        RelativePath Source File ->
        IO (Maybe (SymbolicPath Pkg (Dir Source), RelativePath Source File))
    withSuffix suffixes dirs base =
        firstPresent [(dir, base <.> ext) | dir <- ordNub dirs, Suffix ext <- ordNub suffixes]

    firstPresent ::
        [(SymbolicPath Pkg (Dir Source), RelativePath Source File)] ->
        IO (Maybe (SymbolicPath Pkg (Dir Source), RelativePath Source File))
    firstPresent [] = return Nothing
    firstPresent (candidate : rest) = do
        there <- uncurry present candidate
        if there then return (Just candidate) else firstPresent rest

    -- Whether the file is in the directory, by the listings.
    present :: SymbolicPath Pkg (Dir Source) -> RelativePath Source File -> IO Bool
    present dir file = uncurry (listed listings) =<< inListings dir file

    -- The candidates that are not there but for the case of their names,
    -- for the message that says none was found.
    differingInCase :: [Suffix] -> [SymbolicPath Pkg (Dir Source)] -> RelativePath Source File -> IO [FilePath]
    differingInCase suffixes dirs base =
        fmap concat . for [(dir, base <.> ext) | dir <- ordNub dirs, Suffix ext <- ordNub suffixes] $ \(dir, file) -> do
            names <- uncurry (caseVariants listings) =<< inListings dir file
            return [getSymbolicPath dir FilePath.</> FilePath.replaceFileName (getSymbolicPath file) (pathText name) | name <- names]

    -- A file below a source directory as the listings name it: the
    -- directory where the search starts, and the segments below it.
    inListings dir file =
        (,) <$> fromFilePath (i dir) <*> traverse fromFilePath (filter (/= ".") (FilePath.splitDirectories (getSymbolicPath file)))

    hsBootOf :: RelativePath Source File -> RelativePath Source File
    hsBootOf file = makeRelativePathEx (replaceExtension (getSymbolicPath file) "hs-boot")

    -- The generated modules are written by the autogen action, after
    -- this inventory, into a directory it does not search.
    autogenModulePaths = map ModuleName.toFilePath generatedModules

    -- The modules of a program, less the main module when it is listed
    -- among them.
    programModules :: SymbolicPath Pkg File -> IO [ModuleName]
    programModules mainFile
        | isHaskell (getSymbolicPath mainFile)
        , unitSpecVersion unit < CabalSpecV2_0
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
        mainModName = mainModuleName fields
        otherModNames = Unit.buildOtherModules fields

-- | The extensions of a C-like source file (C, C++, Objective-C and
-- Objective-C++), headers excluded: a module whose source has one of these
-- needs no preprocessor. Cabal's @Distribution.Simple.CCompiler@.
cSourceExtensions :: [String]
cSourceExtensions =
    ["c", "i", "ii", "m", "mi", "mm", "M", "mii", "cc", "cp", "cxx", "cpp", "CPP", "c++", "C"]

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
