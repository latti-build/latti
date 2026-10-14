{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The actions of one component, from the unit's projected
-- 'LocalBuildInfo', the component and the inventory of its sources
-- (DESIGN.md §8; PLAN.md, action graph steps 3 and 4). 'componentActions'
-- is what Cabal's @buildComponent@ and @GHC.build@ decided, as a list:
-- autogen, the preprocessing, the compiles, the extra sources, the
-- links, the ABI hash of a store unit's library, and the inplace
-- registration of a per-package build. "Latti.Execute" runs them in that
-- order. A pure function: everything read from the file system is in
-- the 'ComponentSources' ("Latti.Analysis.Sources").
module Latti.Analysis.Component (
    componentActions,
) where

import Latti.Action
import Latti.Analysis.Sources

import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.Package (mkAbiHash)
import Distribution.PackageDescription as PD
import Distribution.Simple.Build (builtinAutogenFiles)
import Distribution.Simple.BuildPaths (autogenComponentModulesDir)
import Distribution.Simple.BuildWay (BuildWay (..))
import Distribution.Simple.Errors (CabalException)
import Distribution.Simple.Flag (Flag)
import Distribution.Simple.GHC (libAbiHashOptions)
import Distribution.Simple.GHC.Build.ExtraSources (extraSourceSteps)
import Distribution.Simple.GHC.Build.Link (getRPaths, linkSteps)
import Distribution.Simple.GHC.Build.Modules (compileSteps)
import Distribution.Simple.GHC.Build.Utils (compilerBuildWay, isHaskell, withDynFLib)
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.PreProcess (Preprocessor (..), preprocessorInvocation)
import Distribution.Simple.Register (abiHashFile, inplaceInstalledPackageInfo)
import Distribution.Types.ComponentLocalBuildInfo (componentIsIndefinite)
import Distribution.Types.ComponentRequestedSpec (ComponentRequestedSpec (..))
import Distribution.Types.ParStrat (ParStrat)
import Distribution.Types.TargetInfo (TargetInfo (..))
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.Path

import Data.Maybe (fromMaybe)
import System.FilePath (dropExtension, replaceExtension)

-- | The component's actions, in order, and the registration a
-- per-package build makes of a library for the components after it.
componentActions ::
    Flag ParStrat ->
    AbsolutePath (Dir Pkg) ->
    -- ^ The package directory, absolute, for the inplace registration
    SymbolicPath Pkg (Dir Dist) ->
    Bool ->
    -- ^ Whether the library's ABI hash is wanted: a store unit's is
    TargetInfo ->
    -- ^ The component as the plan has it
    LocalBuildInfo ->
    ComponentSources ->
    Either CabalException ([Action], Maybe InstalledPackageInfo)
componentActions numJobs pkgDir distPref wantAbiHash target0 lbi ComponentSources{sourcesComponent = comp, sourcesMain, sourcesModules, sourcesPreprocessed} = do
    -- The preprocessing: one action per source, with its hs-boot copy.
    preprocess <- fmap concat . sequence $
        [ do
            invocation <- preprocessorInvocation ppsPreprocessor bi lbi clbi (ppsSourceDir, ppsSourceFile) (coerceSymbolicPath buildTargetDir, stem <.> "hs")
            return $
                Preprocess
                    { ppPreprocessor = ppsPreprocessor
                    , ppSource = ppsSourceDir </> ppsSourceFile
                    , ppOutput = ppOutputOf pps
                    , ppExtraOutputs = if ppsWritesC then [under (stem ++ "_hsc.c"), under (stem ++ "_hsc.h")] else []
                    , ppInvocation = invocation
                    }
                    : [ CopyFile
                        { copyFileFrom = makeSymbolicPath (replaceExtension (getSymbolicPath (ppsSourceDir </> ppsSourceFile)) "hs-boot")
                        , copyFileTo = under (stem <.> "hs-boot")
                        }
                      | ppsHsBoot
                      ]
        | pps@PreprocessedSource{ppsPreprocessor, ppsSourceDir, ppsSourceFile, ppsHsBoot, ppsWritesC} <- sourcesPreprocessed
        , let stem = dropExtension (getSymbolicPath ppsSourceFile)
        ]

    -- The compiles, the extra sources, and the links. C sources are
    -- compiled after the Haskell modules, because they may depend on the
    -- stub headers the modules' compile writes (#842, #3294).
    (compile, buildOpts) <- compileSteps numJobs lbi target hsMainFile sourcesModules buildTargetDir finalModBuildWays
    let (extras, extraSources) = extraSourceSteps nonHsMainFile hscCSources candidates buildTargetDir wantedWays lbi target
        link =
            linkSteps
                lbi
                target
                extraSources
                candidates
                (buildTargetDir, targetDir)
                (wantedWays, buildOpts)
                (extraLibDirs bi, extraLibDirsStatic bi)
                rpaths

    -- A per-package build registers the library in place, so that the
    -- package's executables can depend on it. A per-component build
    -- has nothing to register here: there won't be any subsequent
    -- builds that need to tag us.
    let register = case comp of
            CLib lib
                | not (oneComponentRequested (componentEnabledSpec lbi)) ->
                    -- The in place registration uses the "-inplace"
                    -- suffix, not an ABI hash: a fake hash avoids
                    -- recomputing it every build.
                    Just (inplaceInstalledPackageInfo pkgDir distPref pkg (mkAbiHash "inplace") lib lbi clbi)
            _ -> Nothing
        abiHash =
            [ AbiHash{abiHashOptions = libAbiHashOptions lbi lib clbi, abiHashOutput = abiHashFile lbi clbi}
            | CLib lib <- [comp]
            , wantAbiHash
            ]

    let steps =
            concat
                [ [Autogen{autogenDir = autogenComponentModulesDir lbi clbi, autogenFiles = builtinAutogenFiles pkg lbi clbi}]
                , preprocess
                , [Discover{discoverCandidates = sources, discoverOutput = discovered} | Just (discovered, sources) <- [candidates]]
                , compile
                , extras
                , link
                , abiHash
                , [RegisterInplace ipi | Just ipi <- [register]]
                ]
    return (map (Action (componentLocalName clbi)) steps, register)
  where
    pkg = localPkgDescr lbi
    clbi = targetCLBI target0
    target = TargetInfo{targetCLBI = clbi, targetComponent = comp}
    bi = componentBuildInfo comp
    isLib = case comp of
        CLib{} -> True
        _ -> False

    -- See Note [Build Target Dir vs Target Dir] in Latti.Analysis.Sources
    targetDir :: SymbolicPath Pkg ('Dir Build)
    targetDir = componentBuildDir lbi clbi
    buildTargetDir = buildTargetDirOf lbi clbi isLib
    under :: FilePath -> SymbolicPath Pkg File
    under file = coerceSymbolicPath buildTargetDir </> makeRelativePathEx file
    ppOutputOf PreprocessedSource{ppsSourceFile} = under (dropExtension (getSymbolicPath ppsSourceFile) <.> "hs")

    (hsMainFile, nonHsMainFile) =
        case sourcesMain of
            Just mainFile
                | isHaskell (getSymbolicPath mainFile) -> (Just mainFile, Nothing)
                | otherwise -> (Nothing, Just mainFile)
            Nothing -> (Nothing, Nothing)

    -- The C sources the preprocessors write: hsc2hs's, known from the
    -- source; c2hs's, candidates the 'Discover' action settles.
    hscCSources =
        [ under (dropExtension (getSymbolicPath ppsSourceFile) ++ "_hsc.c")
        | PreprocessedSource{ppsPreprocessor = Hsc2hs, ppsSourceFile, ppsWritesC = True} <- sourcesPreprocessed
        ]
    candidates = case
        [ under (dropExtension (getSymbolicPath ppsSourceFile) ++ ".chs.c")
        | PreprocessedSource{ppsPreprocessor = C2hs, ppsSourceFile} <- sourcesPreprocessed
        ] of
        [] -> Nothing
        sources -> Just (under "discovered", sources)

    -- Ways which are wanted from configuration flags
    wantedWays@(wantedLibWays, wantedFLibWay, wantedExeWay) = buildWays lbi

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
        , Just revDepComp <- [lookupComponent pkg $ componentLocalName revDepCLBI]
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

    -- If not building dynamically, we don't pass any runtime paths.
    rpaths
        | DynWay `elem` wantedModBuildWays = getRPaths lbi target
        | otherwise = mempty

    oneComponentRequested (OneComponentRequestedSpec _) = True
    oneComponentRequested _ = False
