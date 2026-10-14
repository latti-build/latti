{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The actions of one component, from the unit's projected
-- 'LocalBuildInfo' and the component (DESIGN.md §8; PLAN.md, action
-- graph step 3). 'componentActions' is what Cabal's @buildComponent@ and
-- @GHC.build@ decided, as a list: autogen, preprocess, the compiles, the
-- extra sources, the links, and the inplace registration of a
-- per-package build. "Latti.Execute" runs them in that order.
--
-- The function is in @IO@ for the planning queries that step 4 of the
-- plan turns into plan fields, none of which is an action's business:
-- which file is the main module and whether it is Haskell; which modules
-- have an @.hsc@ or @.chs@ source, so that the C file the preprocessor
-- may write has its action from the start; which @extra-lib-dirs@ exist;
-- the dependencies' library directories for the runtime paths; and a
-- test suite's @test-code-generators@, which run here because their
-- output names modules. Nothing else here reads the file system.
module Latti.Analysis.Component (
    componentActions,
) where

import Latti.Action
import Latti.Logger (Logger, logDebug, logWarn)

import Distribution.CabalSpecVersion (CabalSpecVersion (..))
import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.ModuleName (ModuleName)
import Distribution.Package (mkAbiHash)
import Distribution.PackageDescription as PD
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Build (addExtraOtherModules, addSrcDir, benchmarkExeV10asExe, builtinAutogenFiles, generateCode, testSuiteExeV10AsExe)
import Distribution.Simple.BuildPaths (autogenComponentModulesDir, autogenPackageModulesDir)
import Distribution.Simple.BuildWay (BuildWay (..))
import Distribution.Simple.Errors (CabalException (..))
import Distribution.Simple.Flag (Flag)
import Distribution.Simple.GHC.Build.ExtraSources (extraSourceSteps)
import Distribution.Simple.GHC.Build.Link (getRPaths, linkSteps)
import Distribution.Simple.GHC.Build.Modules (compileSteps)
import Distribution.Simple.GHC.Build.Utils (compilerBuildWay, exeMainModuleName, isHaskell, withDynFLib)
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.PreProcess (Suffix (..), knownSuffixHandlers)
import Distribution.Simple.Register (inplaceInstalledPackageInfo)
import Distribution.Simple.Utils (dieWithException, findFileCwdWithExtension, findFirstFile, ordNub)
import Distribution.Types.ComponentLocalBuildInfo (componentIsIndefinite)
import Distribution.Types.ComponentRequestedSpec (ComponentRequestedSpec (..))
import Distribution.Types.ParStrat (ParStrat)
import Distribution.Types.TargetInfo (TargetInfo (..))
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.Path

import Control.Monad (filterM)
import Data.Maybe (fromMaybe)
import Data.Traversable (for)
import System.Directory (doesDirectoryExist)
import System.FilePath (splitDirectories)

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

-- | The component's actions, in order, and the registration a
-- per-package build makes of a library for the components after it.
componentActions ::
    Logger ->
    Flag ParStrat ->
    SymbolicPath Pkg (Dir Dist) ->
    LocalBuildInfo ->
    TargetInfo ->
    IO ([Action], Maybe InstalledPackageInfo)
componentActions logger numJobs distPref lbi target0 = do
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
    let target = TargetInfo{targetCLBI = clbi, targetComponent = comp}
        bi = componentBuildInfo comp
        isLib = case comp of
            CLib{} -> True
            _ -> False

        -- See Note [Build Target Dir vs Target Dir]
        targetDir :: SymbolicPath Pkg ('Dir Build)
        targetDir = componentBuildDir lbi clbi
        buildTargetDir :: SymbolicPath Pkg ('Dir Artifacts)
        buildTargetDir
            -- Libraries use the target dir for building (see above)
            | isLib = coerceSymbolicPath targetDir
            -- In other cases, use targetDir/<name-of-target-dir>-tmp
            | targetDirName : _ <- reverse $ splitDirectories $ getSymbolicPath targetDir =
                coerceSymbolicPath targetDir </> makeRelativePathEx (targetDirName ++ "-tmp")
            | otherwise = error "componentActions: targetDir is empty"

        sourceDirs = hsSourceDirs bi ++ [autogenComponentModulesDir lbi clbi, autogenPackageModulesDir lbi]

    -- The inputs: the main file and the modules.
    (mbMainFile, inputModules) <- case comp of
        CLib lib -> pure (Nothing, allLibModules lib clbi)
        CFLib flib -> pure (Nothing, foreignLibModules flib)
        CExe Executable{buildInfo = bi', modulePath} -> exeLikeInputs buildTargetDir bi' modulePath
        CTest{} -> error "componentActions: a test suite is an executable here"
        CBench{} -> error "componentActions: a benchmark is an executable here"
    let (hsMainFile, nonHsMainFile) =
            case mbMainFile of
                Just mainFile
                    | isHaskell (getSymbolicPath mainFile) ->
                        (Just mainFile, Nothing)
                    | otherwise ->
                        (Nothing, Just mainFile)
                Nothing -> (Nothing, Nothing)

    -- The C sources the preprocessors may write: one candidate per
    -- module, and per main file, with an @.hsc@ or @.chs@ source, named
    -- as hsc2hs and c2hs name them, beside the preprocessed module.
    let candidateBases =
            map moduleNameSymbolicPath inputModules
                ++ [dropExtensionsSymbolicPath modulePath | CExe Executable{modulePath} <- [comp]]
    candidates <- fmap concat . for candidateBases $ \base -> do
        hsc <- findFileCwdWithExtension mbWorkDir [Suffix "hsc"] sourceDirs base
        chs <- findFileCwdWithExtension mbWorkDir [Suffix "chs"] sourceDirs base
        return $
            [coerceSymbolicPath buildTargetDir </> makeRelativePathEx (getSymbolicPath base ++ "_hsc.c") | Just _ <- [hsc]]
                ++ [coerceSymbolicPath buildTargetDir </> makeRelativePathEx (getSymbolicPath base ++ ".chs.c") | Just _ <- [chs]]

    -- Ways which are wanted from configuration flags
    let wantedWays@(wantedLibWays, wantedFLibWay, wantedExeWay) = buildWays lbi

        -- Ways which are needed due to the compiler configuration
        doingTH =
            -- Does this component, or another component that (transitively) depends
            -- on this component, use TemplateHaskell or QuasiQuotes?
            --
            -- Ticket #7684 showed that we need to take into account intra-package
            -- dependencies.
            any usesTemplateHaskellOrQQ thisCompAndReverseDepsBuildInfos

        -- The BuildInfos for this component and all of the components that
        -- transitively depend on it (its reverse dependencies).
        thisCompAndReverseDepsBuildInfos =
            [ componentBuildInfo revDepComp
            | let compUnitId = componentUnitId clbi
            , -- 'revClosure' retrieves components that depend on this component.
            revDepCLBI <- fromMaybe [clbi] $ Graph.revClosure (componentGraph lbi) [compUnitId]
            , -- Use 'lookupComponent' here; don't use any function that goes via
            -- 'getComponent' (e.g. mkTargetInfo or unitIdTarget'), as that will
            -- tiresomely cause an error for 'detailed-0.9' test-suites because
            -- 'testSuiteLibV09AsLibAndExe' creates a stub PackageDescription with
            -- most components zeroed out.
            --
            -- The implementation below means we will get 'Nothing' when the
            -- current component is a 'detailed-0.9' test-suite, which is fine
            -- as nothing can depend on a test-suite.
            Just revDepComp <- [lookupComponent pkg $ componentLocalName revDepCLBI]
            ]

        defaultGhcWay = compilerBuildWay (compiler lbi)
        isIndef = componentIsIndefinite clbi
        wantedModBuildWays = case comp of
            CLib _ -> wantedLibWays isIndef
            CFLib fl -> [wantedFLibWay (withDynFLib fl)]
            CExe _ -> [wantedExeWay]
            CTest _ -> [wantedExeWay]
            CBench _ -> [wantedExeWay]
        finalModBuildWays =
            wantedModBuildWays
                ++ [defaultGhcWay | doingTH && defaultGhcWay `notElem` wantedModBuildWays]
        compNameStr = showComponentName $ componentName comp

    logDebug logger ("Wanted module build ways(" ++ compNameStr ++ "): " ++ show wantedModBuildWays)
    logDebug logger ("Final module build ways(" ++ compNameStr ++ "): " ++ show finalModBuildWays)

    -- The compiles, the extra sources, and the links. C sources are
    -- compiled after the Haskell modules, because they may depend on the
    -- stub headers the modules' compile writes (#842, #3294).
    (compile, buildOpts) <-
        either dieWithException return $
            compileSteps numJobs lbi target hsMainFile inputModules buildTargetDir finalModBuildWays
    let (extras, extraSources) = extraSourceSteps nonHsMainFile candidates buildTargetDir wantedWays lbi target

    -- Ensure extra lib dirs exist before passing to ghc.
    cleanedExtraLibDirs <- filterM (doesDirectoryExist . i) (extraLibDirs bi)
    cleanedExtraLibDirsStatic <- filterM (doesDirectoryExist . i) (extraLibDirsStatic bi)
    -- If not building dynamically, we don't pass any runtime paths.
    rpaths <-
        if DynWay `elem` wantedModBuildWays
            then getRPaths lbi target
            else return mempty
    let link =
            linkSteps
                lbi
                target
                extraSources
                candidates
                (buildTargetDir, targetDir)
                (wantedWays, buildOpts)
                (cleanedExtraLibDirs, cleanedExtraLibDirsStatic)
                rpaths

    -- A per-package build registers the library in place, so that the
    -- package's executables can depend on it. A per-component build
    -- has nothing to register here: there won't be any subsequent
    -- builds that need to tag us.
    register <- case comp of
        CLib lib | not (oneComponentRequested (componentEnabledSpec lbi)) -> do
            inplaceDir <- absoluteWorkingDirLBI lbi
            -- The in place registration uses the "-inplace" suffix, not an
            -- ABI hash: a fake hash avoids recomputing it every build.
            return $ Just $ inplaceInstalledPackageInfo inplaceDir distPref pkg (mkAbiHash "inplace") lib lbi clbi
        _ -> return Nothing

    let steps =
            concat
                [ [Autogen{autogenDir = autogenComponentModulesDir lbi clbi, autogenFiles = builtinAutogenFiles pkg lbi clbi}]
                , [Preprocess target0]
                , compile
                , extras
                , link
                , [RegisterInplace ipi | Just ipi <- [register]]
                ]
    return (map (Action (componentLocalName clbi)) steps, register)
  where
    pkg = localPkgDescr lbi
    clbi = targetCLBI target0
    mbWorkDir = mbWorkDirLBI lbi
    i = interpretSymbolicPathLBI lbi

    oneComponentRequested (OneComponentRequestedSpec _) = True
    oneComponentRequested _ = False

    -- The main file and the modules of an executable-like component.
    -- The main file is not necessarily a Haskell file: it could also be
    -- e.g. a C source.
    exeLikeInputs ::
        SymbolicPath Pkg ('Dir Artifacts) ->
        BuildInfo ->
        RelativePath Source File ->
        IO (Maybe (SymbolicPath Pkg File), [ModuleName])
    exeLikeInputs buildTargetDir bnfo modulePath = do
        main <- findMain buildTargetDir bnfo modulePath
        let mainModName = exeMainModuleName bnfo
            otherModNames = otherModules bnfo

        if isHaskell (getSymbolicPath main)
            then
                if PD.specVersion pkg < CabalSpecV2_0 && (mainModName `elem` otherModNames)
                    then do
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
                        return (Just main, filter (/= mainModName) otherModNames)
                    else return (Just main, otherModNames)
            else return (Just main, otherModNames)

    -- Where the main file is. Cabal looked it up after preprocessing, in
    -- the build directory first, so that a preprocessed main was found
    -- there; this runs before, so when no file of that name exists and
    -- a preprocessable source does, the preprocessed path is the answer.
    findMain ::
        SymbolicPath Pkg ('Dir Artifacts) ->
        BuildInfo ->
        RelativePath Source File ->
        IO (SymbolicPath Pkg File)
    findMain buildTargetDir bnfo modulePath = do
        let dirs = coerceSymbolicPath buildTargetDir : hsSourceDirs bnfo
        found <- findFirstFile i [dir </> modulePath | dir <- ordNub dirs]
        case found of
            Just file -> return file
            Nothing -> do
                let base = dropExtensionsSymbolicPath modulePath
                preprocessable <- findFileCwdWithExtension mbWorkDir (map fst knownSuffixHandlers) (hsSourceDirs bnfo) base
                case preprocessable of
                    Just _ -> return (coerceSymbolicPath buildTargetDir </> (base <.> "hs"))
                    Nothing -> dieWithException (FindFile (getSymbolicPath modulePath))
