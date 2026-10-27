{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RankNTypes #-}

-- | The compile actions of a component: Cabal's @buildHaskellModules@
-- with its option computation kept and its spawns gone (PLAN.md, action
-- graph step 3). 'compileSteps' is a pure function of the configuration
-- to the list of @ghc --make@ invocations, in order, as 'GhcStep's.
module Distribution.Simple.GHC.Build.Modules
  ( compileSteps
  , BuildWay (..)
  , buildWayObjectExtension
  ) where

import Data.List (sortOn, (\\))
import Data.Maybe (isNothing, maybeToList)
import qualified Data.Set as Set
import Distribution.ModuleName (ModuleName)
import Distribution.Simple.BuildWay
import Distribution.Simple.Compiler
import Distribution.Simple.Errors (CabalException (StandaloneBytecodeNotSupportedYet))
import Distribution.Simple.GHC.Build.Utils
import qualified Distribution.Simple.GHC.Internal as Internal
import qualified Distribution.Simple.Hpc as Hpc
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.Program.GHC
import Distribution.Simple.Setup.Common
import Distribution.Types.BuildInfo
import Distribution.Types.ParStrat
import Distribution.Types.TargetInfo
import Distribution.Utils.NubList
import Distribution.Utils.Path
import Distribution.Simple.GHC.Build.Steps (GhcStep (..))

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
compileSteps
  :: Flag ParStrat
  -- ^ The parallelism strategy (e.g. num of jobs)
  -> LocalBuildInfo
  -> TargetInfo
  -- ^ The component as built: a test suite or benchmark as an executable
  -> Maybe (SymbolicPath Pkg File)
  -- ^ Optional path to a Haskell Main file to build
  -> [ModuleName]
  -- ^ The Haskell modules to build
  -> SymbolicPath Pkg ('Dir Artifacts)
  -- ^ The path to the build directory for this target
  -> [BuildWay]
  -- ^ The set of needed build ways according to user options
  -> Either CabalException ([GhcStep], BuildWay -> GhcOptions)
compileSteps numJobs lbi target mbMainFile inputModules buildTargetDir neededLibWays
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
    comp = compiler lbi
    neededLibWaysSet = Set.fromList neededLibWays

    withBytecode = withBytecodeLib lbi

    -- TODO: do we need to put hs-boot files into place for mutually recursive
    -- modules?  FIX: what about exeName.hi-boot?

    -- Determine if program coverage should be enabled and if so, what
    -- '-hpcdir' should be.
    isCoverageEnabled = if isLib then libCoverage lbi else exeCoverage lbi
    hpcdir way
      | isCoverageEnabled = Flag $ Hpc.mixDir (coerceSymbolicPath $ coerceSymbolicPath buildTargetDir </> extraCompilationArtifacts) way
      | otherwise = mempty

    hsMains = filter (isHaskell . getSymbolicPath) (maybeToList mbMainFile)

    -- The modules the invocation writes objects for: the main module too,
    -- when the main file is Haskell.
    modules = inputModules ++ [exeMainModuleName bi | not (null hsMains)]

    -- We define the base opts which are shared across different build ways
    baseOpts way =
      Internal.componentGhcOptions (toolVerbosity lbi) lbi bi clbi buildTargetDir
        `mappend` mempty
          { ghcOptMode = toFlag GhcModeMake
          , -- Previously we didn't pass -no-link when building libs,
            -- but I think that could result in a bug (e.g. if a lib module is
            -- called Main and exports main). So we really want nolink when
            -- building libs too (TODO).
            ghcOptNoLink = if isLib then NoFlag else toFlag True
          , ghcOptNumJobs = numJobs
          , ghcOptInputModules = toNubListR inputModules
          , ghcOptInputFiles = toNubListR hsMains
          , ghcOptExtra = buildWayExtraHcOptions way GHC bi
          , ghcOptHiSuffix = needsWaySuffixFlag (buildWayInterfaceExtension way) "hi"
          , ghcOptObjSuffix = needsWaySuffixFlag (buildWayObjectExtension "o" way) "o"
          , ghcOptHPCDir = hpcdir (buildWayHpcWay way) -- maybe this should not be passed for vanilla?
          }
      where
        needsWaySuffixFlag x y = if x == y then NoFlag else toFlag x

    -- Bytecode objects are attached to an existing native way; see
    -- doc/internal/bytecode-libraries.md for the companion-way rules.
    bytecodeToo p = if p then toFlag GhcByteCodeAndObjectCode else NoFlag

    hasWay way = way `Set.member` neededLibWaysSet

    -- For libs we don't pass -static when building static, leaving it
    -- implicit. We should just always pass -static, but we don't want to
    -- change behaviour when doing the refactor.
    staticOpts =
      (baseOpts StaticWay)
        { ghcOptDynLinkMode = if isLib then NoFlag else toFlag GhcStaticOnly
        , ghcOptObjectMode = bytecodeToo (withBytecode && not (hasWay DynWay))
        }
    dynOpts =
      (baseOpts DynWay)
        { ghcOptDynLinkMode = toFlag GhcDynamicOnly -- use -dynamic
        , -- TODO: Does it hurt to set -fPIC for executables?
          ghcOptFPic = toFlag True -- use -fPIC
        , ghcOptObjectMode = bytecodeToo withBytecode
        }
    profOpts =
      (baseOpts ProfWay)
        { ghcOptProfilingMode = toFlag True
        , ghcOptProfilingAuto =
            Internal.profDetailLevelFlag
              (if isLib then True else False)
              ((if isLib then withProfLibDetail else withProfExeDetail) lbi)
        }
    profDynOpts =
      (baseOpts ProfDynWay)
        { ghcOptDynLinkMode = toFlag GhcDynamicOnly -- use -dynamic
        , -- TODO: Does it hurt to set -fPIC for executables?
          ghcOptFPic = toFlag True -- use -fPIC
        , ghcOptProfilingMode = toFlag True
        , ghcOptProfilingAuto =
            Internal.profDetailLevelFlag
              (if isLib then True else False)
              ((if isLib then withProfLibDetail else withProfExeDetail) lbi)
        }

    -- Options for building both static and dynamic way at the same time, using
    -- the GHC flag -static and -dynamic-too
    dynTooOpts =
      (baseOpts StaticWay)
        { ghcOptDynLinkMode = toFlag GhcStaticAndDynamic -- use -dynamic-too
        , ghcOptDynHiSuffix = toFlag (buildWayInterfaceExtension DynWay)
        , ghcOptDynObjSuffix = toFlag (buildWayObjectExtension "o" DynWay)
        , ghcOptHPCDir = hpcdir Hpc.Dyn
        , ghcOptObjectMode = bytecodeToo withBytecode
        -- Should we pass hcSharedOpts in the -dynamic-too ghc invocation?
        -- (Note that `baseOtps StaticWay = hcStaticOptions`, not hcSharedOpts)
        }

    profDynTooOpts =
      (baseOpts ProfWay)
        { ghcOptDynLinkMode = toFlag GhcStaticAndDynamic -- use -dynamic-too
        , -- TODO: Does it hurt to set -fPIC for executables?
          ghcOptFPic = toFlag True
        , ghcOptProfilingMode = toFlag True
        , ghcOptProfilingAuto =
            Internal.profDetailLevelFlag
              (if isLib then True else False)
              ((if isLib then withProfLibDetail else withProfExeDetail) lbi)
        , ghcOptDynHiSuffix = toFlag (buildWayInterfaceExtension ProfDynWay)
        , ghcOptDynObjSuffix = toFlag (buildWayObjectExtension "o" ProfDynWay)
        , ghcOptHPCDir = hpcdir Hpc.ProfDyn
        -- Should we pass hcSharedOpts in the -dynamic-too ghc invocation?
        -- (Note that `baseOtps StaticWay = hcStaticOptions`, not hcSharedOpts)
        }

    -- Determines how to build for each way, also serves as the base options
    -- for linking an executable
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

    -- The ways we'll build, in order
    orderedBuilds :: [[GhcStep]]
    orderedBuilds
      -- We need to make sure that the way which is the way the compiler is built
      -- is built first so that Template Haskell works.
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
      -- Otherwise, we need to ensure the defaultGhcWay is built first
      | otherwise =
          compileWay <$> sortOn order neededLibWays

    -- When the vanilla and shared library builds are done in one pass,
    -- only one set of HPC module interfaces are generated. This set
    -- should suffice for both static and dynamically linked executables.
    -- We copy the modules interfaces so they are available under both
    -- ways.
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

-- | Returns the corresponding 'Hpc.Way' for a 'BuildWay'
buildWayHpcWay :: BuildWay -> Hpc.Way
buildWayHpcWay = \case
  StaticWay -> Hpc.Vanilla
  ProfWay -> Hpc.Prof
  DynWay -> Hpc.Dyn
  ProfDynWay -> Hpc.ProfDyn

-- | Returns a function to extract the extra haskell compiler options from a
-- 'BuildInfo' and 'CompilerFlavor'
buildWayExtraHcOptions :: BuildWay -> CompilerFlavor -> BuildInfo -> [String]
buildWayExtraHcOptions = \case
  StaticWay -> hcStaticOptions
  ProfWay -> hcProfOptions
  DynWay -> hcSharedOptions
  ProfDynWay -> hcProfSharedOptions
