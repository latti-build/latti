{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE PatternSynonyms #-}

-- | The compiles of a component's Haskell modules: one @ghc --make@ per
-- way, or per pair of ways that @-dynamic-too@ builds together, in the
-- order Template Haskell needs. What Cabal's @buildHaskellModules@
-- decides, over the unit's component.
module Latti.Analysis.Compile (
    compileSteps,
    mainModuleName,
) where

import Latti.Analysis.Ghc
import Latti.Analysis.GhcStep (GhcStep (..))
import Latti.Analysis.Setting
import qualified Latti.Unit as Unit

import Control.Monad (msum)
import Data.Char (isLower, isUpper)
import Data.List (sortOn, (\\))
import Data.Maybe (fromMaybe, isNothing, maybeToList)
import qualified Data.Set as Set
import Distribution.ModuleName (ModuleName)
import qualified Distribution.ModuleName as ModuleName
import Distribution.Simple.BuildWay
import Distribution.Simple.Errors (CabalException (StandaloneBytecodeNotSupportedYet))
import Distribution.Simple.Flag (Flag)
import Distribution.Simple.GHC.Build.Utils (compilerBuildWay, isHaskell, supportsDynamicToo)
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Types.ParStrat (ParStrat)
import Distribution.Utils.Generic (ordNubRight)
import System.FilePath ((</>))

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

-- | The compile actions of the component, in order, and the invocation
-- each way was, or would be, compiled with: the link of a program
-- starts from the latter. Fails when a bytecode library is wanted
-- without a native way to attach it to.
compileSteps ::
    Flag ParStrat ->
    -- ^ The parallelism strategy (e.g. num of jobs)
    Setting ->
    Target ->
    Maybe FilePath ->
    -- ^ Optional path to a Haskell Main file to build
    [ModuleName] ->
    -- ^ The Haskell modules to build
    FilePath ->
    -- ^ The path to the build directory for this target
    [BuildWay] ->
    -- ^ The set of needed build ways according to user options
    Either CabalException ([GhcStep], BuildWay -> GhcInvocation)
compileSteps numJobs setting target mbMainFile inputModules buildTargetDir neededLibWays
    | withBytecode && not (hasWay StaticWay || hasWay DynWay) =
        Left StandaloneBytecodeNotSupportedYet
    -- If there aren't modules, don't build.
    | isNothing mbMainFile && null inputModules = Right ([], buildInvocation)
    | otherwise = Right (concat orderedBuilds, buildInvocation)
  where
    -- See Note [Building Haskell Modules accounting for TH]
    fields = Unit.componentBuild (targetComponent target)
    isLib = isLibrary target
    comp = settingCompiler setting
    build = settingBuildOptions setting
    neededLibWaysSet = Set.fromList neededLibWays

    withBytecode = withBytecodeLib build

    -- Determine if program coverage should be enabled and if so, what
    -- '-hpcdir' should be.
    isCoverageEnabled = if isLib then libCoverage build else exeCoverage build
    hpcdir way
        | isCoverageEnabled = Just (buildTargetDir </> "extra-compilation-artifacts" </> ("hpc" </> way) </> "mix")
        | otherwise = Nothing

    hsMains = filter isHaskell (maybeToList mbMainFile)

    -- The modules the invocation writes objects for: the main module too,
    -- when the main file is Haskell.
    modules = inputModules ++ [mainModuleName fields | not (null hsMains)]

    -- What every way shares.
    baseInvocation way =
        (componentInvocation buildTargetDir)
            { ghcMode = Just Make
            , -- A library's compile does not link either.
              ghcNoLink = not isLib
            , ghcJobs = numJobs
            , ghcInputModules = ordNubRight inputModules
            , ghcInputFiles = ordNubRight hsMains
            , ghcExtra = wayOptions way fields
            , ghcHiSuffix = waySuffix (buildWayInterfaceExtension way) "hi"
            , ghcObjSuffix = waySuffix (buildWayObjectExtension "o" way) "o"
            , ghcHpcDir = hpcdir (hpcWay way)
            }
      where
        waySuffix x y = if x == y then Nothing else Just x

    hasWay way = way `Set.member` neededLibWaysSet

    annotated = profAuto isLib ((if isLib then withProfLibDetail else withProfExeDetail) build)

    -- A library's static compile leaves -static implicit. Bytecode
    -- objects are attached to an existing native way; see Cabal's
    -- doc/internal/bytecode-libraries.md for the companion-way rules.
    staticInvocation =
        (baseInvocation StaticWay)
            { ghcDynLink = if isLib then Nothing else Just StaticOnly
            , ghcBytecodeToo = withBytecode && not (hasWay DynWay)
            }
    dynInvocation =
        (baseInvocation DynWay)
            { ghcDynLink = Just DynamicOnly
            , ghcFPic = True
            , ghcBytecodeToo = withBytecode
            }
    profInvocation =
        (baseInvocation ProfWay)
            { ghcProfiling = Just annotated
            }
    profDynInvocation =
        (baseInvocation ProfDynWay)
            { ghcDynLink = Just DynamicOnly
            , ghcFPic = True
            , ghcProfiling = Just annotated
            }

    -- Both the static and the dynamic way at once, with -static and
    -- -dynamic-too: the static way's, without the shared ways' extra
    -- options.
    dynTooInvocation =
        (baseInvocation StaticWay)
            { ghcDynLink = Just StaticAndDynamic
            , ghcDynHiSuffix = Just (buildWayInterfaceExtension DynWay)
            , ghcDynObjSuffix = Just (buildWayObjectExtension "o" DynWay)
            , ghcHpcDir = hpcdir "dyn"
            , ghcBytecodeToo = withBytecode
            }

    profDynTooInvocation =
        (baseInvocation ProfWay)
            { ghcDynLink = Just StaticAndDynamic
            , ghcFPic = True
            , ghcProfiling = Just annotated
            , ghcDynHiSuffix = Just (buildWayInterfaceExtension ProfDynWay)
            , ghcDynObjSuffix = Just (buildWayObjectExtension "o" ProfDynWay)
            , ghcHpcDir = hpcdir "prof_dyn"
            }

    -- How each way is compiled, which is also where a program's link
    -- starts.
    buildInvocation way = case way of
        StaticWay -> staticInvocation
        DynWay -> dynInvocation
        ProfWay -> profInvocation
        ProfDynWay -> profDynInvocation

    compileWay way = [Compile{compileWays = [way], compileModules = modules, compileInvocation = buildInvocation way}]

    -- See Note [Building Haskell Modules accounting for TH]

    -- If we need both static and dynamic, use dynamic-too instead of
    -- compiling twice (if we support it)
    useDynamicToo =
        StaticWay `Set.member` neededLibWaysSet
            && DynWay `Set.member` neededLibWaysSet
            && supportsDynamicToo comp
            && null (Unit.buildGhcSharedOptions fields)

    useProfDynamicToo =
        ProfWay `Set.member` neededLibWaysSet
            && ProfDynWay `Set.member` neededLibWaysSet
            && supportsDynamicToo comp
            && null (Unit.buildGhcSharedOptions fields)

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
        Compile{compileWays = [StaticWay, DynWay], compileModules = modules, compileInvocation = dynTooInvocation}
            : case (hpcdir "dyn", hpcdir "vanilla") of
                (Just dynDir, Just vanillaDir) -> [CopyDirectory{copyFrom = dynDir, copyTo = vanillaDir}]
                _ -> []

    buildProfAndProfDynamicToo =
        Compile{compileWays = [ProfWay, ProfDynWay], compileModules = modules, compileInvocation = profDynTooInvocation}
            : case (hpcdir "prof_dyn", hpcdir "prof") of
                (Just profDynDir, Just profDir) -> [CopyDirectory{copyFrom = profDynDir, copyTo = profDir}]
                _ -> []

-- | The directory of a way's HPC files.
hpcWay :: BuildWay -> String
hpcWay = \case
    StaticWay -> "vanilla"
    ProfWay -> "prof"
    DynWay -> "dyn"
    ProfDynWay -> "prof_dyn"

-- | A way's own compiler options. There is no field for the static
-- way's.
wayOptions :: BuildWay -> Unit.Build -> [String]
wayOptions = \case
    StaticWay -> const []
    ProfWay -> Unit.buildGhcProfOptions
    DynWay -> Unit.buildGhcSharedOptions
    ProfDynWay -> Unit.buildGhcProfSharedOptions

-- | A program's main module: @Main@, or what the last @-main-is@ of its
-- @ghc-options@ names. GHC honours the last occurrence, and an argument
-- that names only a function leaves the module as it was.
mainModuleName :: Unit.Build -> ModuleName
mainModuleName fields =
    fromMaybe ModuleName.main (msum (reverse (map decodeMainIs (mainIsArguments (Unit.buildGhcOptions fields)))))
  where
    mainIsArguments [] = []
    mainIsArguments ("-main-is" : arg : rest) = arg : mainIsArguments rest
    mainIsArguments (_ : rest) = mainIsArguments rest

-- | The module an argument of @-main-is@ names, if it names one. As
-- GHC's @DynFlags.setMainIs@ reads it, and deliberately no better.
decodeMainIs :: String -> Maybe ModuleName
decodeMainIs arg
    -- The arg looked like "Foo.Bar.baz"
    | startsWith isLower function = Just (ModuleName.fromString modu)
    -- The arg looked like "Foo" or "Foo.Bar"
    | startsWith isUpper arg = Just (ModuleName.fromString arg)
    -- The arg looked like "baz"
    | otherwise = Nothing
  where
    startsWith p s = any p (take 1 s)
    (modu, function) = splitLast arg
    -- At the last dot: what is before it, and what is after.
    splitLast s = case break (== '.') (reverse s) of
        (_, []) -> (s, [])
        (after, _ : before) -> (reverse before, reverse after)
