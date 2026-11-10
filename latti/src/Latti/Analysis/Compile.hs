{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The compiles of a component's Haskell modules: one @ghc --make@ per
-- way, or per pair of ways that @-dynamic-too@ builds together, in the
-- order Template Haskell needs. Cabal's @buildHaskellModules@ with its
-- option computation and without its spawns, over 'UnitOptions'.
module Latti.Analysis.Compile (
    compileSteps,
) where

import Latti.Analysis.GhcOptions (componentGhcOptions, profDetailLevelFlag)
import Latti.Analysis.GhcStep (GhcStep (..))
import Latti.Analysis.UnitOptions

import Data.List (sortOn, (\\))
import Data.Maybe (isNothing, maybeToList)
import qualified Data.Set as Set
import Distribution.Compiler (CompilerFlavor (GHC))
import Distribution.ModuleName (ModuleName)
import Distribution.PackageDescription (BuildInfo, hcProfOptions, hcProfSharedOptions, hcSharedOptions, hcStaticOptions)
import Distribution.Simple.BuildWay
import Distribution.Simple.Errors (CabalException (StandaloneBytecodeNotSupportedYet))
import Distribution.Simple.Flag (Flag, pattern Flag, toFlag, pattern NoFlag)
import Distribution.Simple.GHC.Build.Utils (compilerBuildWay, exeMainModuleName, isHaskell, supportsDynamicToo)
import qualified Distribution.Simple.Hpc as Hpc
import Distribution.Simple.Program.GHC
import Distribution.Simple.Setup.Common (extraCompilationArtifacts)
import Distribution.Types.Component (Component (..), componentBuildInfo)
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Types.ParStrat (ParStrat)
import Distribution.Types.TargetInfo (TargetInfo (..))
import Distribution.Utils.NubList (toNubListR)
import Distribution.Utils.Path

{-
Note [Building Haskell Modules accounting for TH]
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

There are multiple ways in which we may want to build our Haskell modules:
  * The static way (-static)
  * The dynamic/shared way (-dynamic)
  * The profiled way (-prof)

For libraries, we may /want/ to build modules in all ways, or in any combination, depending on user options.
For executables, we just /want/ to build the executable in the requested way.

In practice, however, we may /need/ to build modules in additional ways beyonds the ones that were requested.
This can happen because of Template Haskell.

When we're using Template Haskell, we /need/ to additionally build modules with
the used GHC's default/vanilla ABI. This is because the code that TH needs to
run at compile time needs to be the vanilla ABI so it can be loaded up and run
by the compiler. With dynamic-by-default GHC the TH object files loaded at
compile-time need to be .dyn_o instead of .o.

  * If the GHC is dynamic by default, that means we may need to also build
  the dynamic way in addition the wanted way.

  * If the GHC is static by default, we may need to build statically additionally.

Of course, if the /wanted/ way is the way additionally /needed/ for TH, we don't need to do extra work.

If it turns out that in the end we need to build both statically and
dynamically, we want to make use of GHC's -static -dynamic-too capability, which
builds modules in the two ways in a single invocation.

If --dynamic-too is not supported by the GHC, then we need to be careful about
the order in which modules are built. Specifically, we must first build the
modules for TH with the vanilla ABI, and only afterwards the desired
(non-default) ways.

A few examples:

To build an executable with profiling, with a dynamic by default GHC, and TH is used:
  * Build dynamic (needed) objects
  * Build profiled objects

To build a library with profiling and dynamically, with a static by default GHC, and TH is used:
  * Build dynamic (wanted) and static (needed) objects together with --dynamic-too
  * Build profiled objects

To build an executable statically, with a static by default GHC, regardless of whether TH is used:
  * Simply build static objects

-}

-- | The compile actions of the component, in order, and the options each
-- way was, or would be, compiled with: the link of an executable starts
-- from the latter. Fails when a bytecode library is wanted without a
-- native way to attach it to.
compileSteps ::
    Flag ParStrat ->
    -- ^ The parallelism strategy (e.g. num of jobs)
    UnitOptions ->
    TargetInfo ->
    -- ^ The component as built: a test suite or benchmark as an executable
    Maybe (SymbolicPath Pkg File) ->
    -- ^ Optional path to a Haskell Main file to build
    [ModuleName] ->
    -- ^ The Haskell modules to build
    SymbolicPath Pkg ('Dir Artifacts) ->
    -- ^ The path to the build directory for this target
    [BuildWay] ->
    -- ^ The set of needed build ways according to user options
    Either CabalException ([GhcStep], BuildWay -> GhcOptions)
compileSteps numJobs opts target mbMainFile inputModules buildTargetDir neededLibWays
    | withBytecode && not (hasWay StaticWay || hasWay DynWay) =
        Left StandaloneBytecodeNotSupportedYet
    -- If there aren't modules, don't build.
    | isNothing mbMainFile && null inputModules = Right ([], buildOpts)
    | otherwise = Right (concat orderedBuilds, buildOpts)
  where
    -- See Note [Building Haskell Modules accounting for TH]
    clbi = targetCLBI target
    bi = componentBuildInfo (targetComponent target)
    isLib = case targetComponent target of
        CLib{} -> True
        _ -> False
    comp = optCompiler opts
    build = optBuildOptions opts
    neededLibWaysSet = Set.fromList neededLibWays

    withBytecode = withBytecodeLib build

    -- Determine if program coverage should be enabled and if so, what
    -- '-hpcdir' should be.
    isCoverageEnabled = if isLib then libCoverage build else exeCoverage build
    hpcdir way
        | isCoverageEnabled = Flag $ Hpc.mixDir (coerceSymbolicPath $ coerceSymbolicPath buildTargetDir </> extraCompilationArtifacts) way
        | otherwise = mempty

    hsMains = filter (isHaskell . getSymbolicPath) (maybeToList mbMainFile)

    -- The modules the invocation writes objects for: the main module too,
    -- when the main file is Haskell.
    modules = inputModules ++ [exeMainModuleName bi | not (null hsMains)]

    -- The base options, shared by every way.
    baseOpts way =
        componentGhcOptions opts bi clbi buildTargetDir
            `mappend` mempty
                { ghcOptMode = toFlag GhcModeMake
                , -- A library's compile does not link either.
                  ghcOptNoLink = if isLib then NoFlag else toFlag True
                , ghcOptNumJobs = numJobs
                , ghcOptInputModules = toNubListR inputModules
                , ghcOptInputFiles = toNubListR hsMains
                , ghcOptExtra = buildWayExtraHcOptions way bi
                , ghcOptHiSuffix = needsWaySuffixFlag (buildWayInterfaceExtension way) "hi"
                , ghcOptObjSuffix = needsWaySuffixFlag (buildWayObjectExtension "o" way) "o"
                , ghcOptHPCDir = hpcdir (buildWayHpcWay way)
                }
      where
        needsWaySuffixFlag x y = if x == y then NoFlag else toFlag x

    -- Bytecode objects are attached to an existing native way; see
    -- Cabal's doc/internal/bytecode-libraries.md for the companion-way
    -- rules.
    bytecodeToo p = if p then toFlag GhcByteCodeAndObjectCode else NoFlag

    hasWay way = way `Set.member` neededLibWaysSet

    profAuto = profDetailLevelFlag isLib ((if isLib then withProfLibDetail else withProfExeDetail) build)

    -- A library's static compile leaves -static implicit.
    staticOpts =
        (baseOpts StaticWay)
            { ghcOptDynLinkMode = if isLib then NoFlag else toFlag GhcStaticOnly
            , ghcOptObjectMode = bytecodeToo (withBytecode && not (hasWay DynWay))
            }
    dynOpts =
        (baseOpts DynWay)
            { ghcOptDynLinkMode = toFlag GhcDynamicOnly
            , ghcOptFPic = toFlag True
            , ghcOptObjectMode = bytecodeToo withBytecode
            }
    profOpts =
        (baseOpts ProfWay)
            { ghcOptProfilingMode = toFlag True
            , ghcOptProfilingAuto = profAuto
            }
    profDynOpts =
        (baseOpts ProfDynWay)
            { ghcOptDynLinkMode = toFlag GhcDynamicOnly
            , ghcOptFPic = toFlag True
            , ghcOptProfilingMode = toFlag True
            , ghcOptProfilingAuto = profAuto
            }

    -- Options for building both static and dynamic way at the same time, using
    -- the GHC flag -static and -dynamic-too. They are the static way's,
    -- without the shared ways' extra options.
    dynTooOpts =
        (baseOpts StaticWay)
            { ghcOptDynLinkMode = toFlag GhcStaticAndDynamic
            , ghcOptDynHiSuffix = toFlag (buildWayInterfaceExtension DynWay)
            , ghcOptDynObjSuffix = toFlag (buildWayObjectExtension "o" DynWay)
            , ghcOptHPCDir = hpcdir Hpc.Dyn
            , ghcOptObjectMode = bytecodeToo withBytecode
            }

    profDynTooOpts =
        (baseOpts ProfWay)
            { ghcOptDynLinkMode = toFlag GhcStaticAndDynamic
            , ghcOptFPic = toFlag True
            , ghcOptProfilingMode = toFlag True
            , ghcOptProfilingAuto = profAuto
            , ghcOptDynHiSuffix = toFlag (buildWayInterfaceExtension ProfDynWay)
            , ghcOptDynObjSuffix = toFlag (buildWayObjectExtension "o" ProfDynWay)
            , ghcOptHPCDir = hpcdir Hpc.ProfDyn
            }

    -- How each way is compiled, which is also where an executable's
    -- link starts.
    buildOpts way = case way of
        StaticWay -> staticOpts
        DynWay -> dynOpts
        ProfWay -> profOpts
        ProfDynWay -> profDynOpts

    compileWay way = [Compile{compileWays = [way], compileModules = modules, compileOptions = buildOpts way}]

    -- See Note [Building Haskell Modules accounting for TH]

    -- If we need both static and dynamic, use dynamic-too instead of
    -- compiling twice (if we support it)
    useDynamicToo =
        StaticWay `Set.member` neededLibWaysSet
            && DynWay `Set.member` neededLibWaysSet
            && supportsDynamicToo comp
            && null (hcSharedOptions GHC bi)

    useProfDynamicToo =
        ProfWay `Set.member` neededLibWaysSet
            && ProfDynWay `Set.member` neededLibWaysSet
            && supportsDynamicToo comp
            && null (hcSharedOptions GHC bi)

    defaultGhcWay = compilerBuildWay comp

    order w
        | w == defaultGhcWay = 0
        | otherwise = fromEnum w + 1

    -- The ways we'll build, in order: the compiler's own way first, so
    -- that Template Haskell works.
    orderedBuilds :: [[GhcStep]]
    orderedBuilds
        | useProfDynamicToo && useDynamicToo =
            if defaultGhcWay `elem` [ProfDynWay, ProfWay]
                then [buildProfAndProfDynamicToo, buildStaticAndDynamicToo]
                else [buildStaticAndDynamicToo, buildProfAndProfDynamicToo]
        | useProfDynamicToo && not useDynamicToo =
            if defaultGhcWay `elem` [ProfDynWay, ProfWay]
                then
                    [buildProfAndProfDynamicToo]
                        ++ (compileWay <$> neededLibWays \\ [ProfDynWay, ProfWay])
                else
                    (compileWay <$> neededLibWays \\ [ProfDynWay, ProfWay])
                        ++ [buildProfAndProfDynamicToo]
        | useDynamicToo =
            if defaultGhcWay `elem` [StaticWay, DynWay]
                then
                    [buildStaticAndDynamicToo]
                        ++ (compileWay <$> neededLibWays \\ [StaticWay, DynWay])
                else
                    (compileWay <$> neededLibWays \\ [StaticWay, DynWay])
                        ++ [buildStaticAndDynamicToo]
        | otherwise =
            compileWay <$> sortOn order neededLibWays

    -- A dynamic-too pair writes one set of HPC .mix files, which are
    -- copied to the other way's directory.
    buildStaticAndDynamicToo =
        Compile{compileWays = [StaticWay, DynWay], compileModules = modules, compileOptions = dynTooOpts}
            : case (hpcdir Hpc.Dyn, hpcdir Hpc.Vanilla) of
                (Flag dynDir, Flag vanillaDir) -> [CopyDirectory{copyFrom = dynDir, copyTo = vanillaDir}]
                _ -> []

    buildProfAndProfDynamicToo =
        Compile{compileWays = [ProfWay, ProfDynWay], compileModules = modules, compileOptions = profDynTooOpts}
            : case (hpcdir Hpc.ProfDyn, hpcdir Hpc.Prof) of
                (Flag profDynDir, Flag profDir) -> [CopyDirectory{copyFrom = profDynDir, copyTo = profDir}]
                _ -> []

-- | The 'Hpc.Way' of a 'BuildWay'.
buildWayHpcWay :: BuildWay -> Hpc.Way
buildWayHpcWay = \case
    StaticWay -> Hpc.Vanilla
    ProfWay -> Hpc.Prof
    DynWay -> Hpc.Dyn
    ProfDynWay -> Hpc.ProfDyn

-- | A way's extra compiler options from the build info.
buildWayExtraHcOptions :: BuildWay -> BuildInfo -> [String]
buildWayExtraHcOptions = \case
    StaticWay -> hcStaticOptions GHC
    ProfWay -> hcProfOptions GHC
    DynWay -> hcSharedOptions GHC
    ProfDynWay -> hcProfSharedOptions GHC
