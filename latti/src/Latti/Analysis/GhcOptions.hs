{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE DataKinds #-}

-- | A component's base GHC options, the ones every invocation over it
-- starts from: its build info's options, its unit id and dependencies,
-- the unit's db stack, directories and build options. The compiles, the
-- extra sources' compiles and the links add to them
-- ("Latti.Analysis.Compile", "Latti.Analysis.ExtraSources",
-- "Latti.Analysis.Link"). Cabal's @linkGhcOptions@, @componentGhcOptions@
-- and @sourcesGhcOptions@, over 'UnitOptions' in place of a
-- @LocalBuildInfo@, flag for flag.
module Latti.Analysis.GhcOptions (
    linkGhcOptions,
    componentGhcOptions,
    cSourceGhcOptions,
    cxxSourceGhcOptions,
    sourceGhcOptions,
    profDetailLevelFlag,
) where

import Latti.Analysis.UnitOptions

import qualified Data.Map as Map
import Data.Maybe (fromMaybe, mapMaybe)
import Distribution.Compiler (CompilerFlavor (GHC))
import Distribution.PackageDescription (BuildInfo (..), hcOptions, usedExtensions)
import Distribution.Simple.BuildPaths (cppHeaderName)
import Distribution.Simple.Compiler (Compiler, OptimisationLevel (..), DebugInfoLevel (..), compilerCompatVersion, compilerExtensions)
import Distribution.Simple.Flag (Flag, maybeToFlag, toFlag, pattern NoFlag)
import Distribution.Simple.GHC.ImplInfo (flagHie, flagWarnMissingHomeModules, getImplInfo, unitIdForExes)
import Distribution.Simple.GHC.Internal (ghcOptionsSince, mkGhcOptPackages, profDetailLevelFlag)
import Distribution.Simple.Program.GHC
import Distribution.Simple.Setup.Common (extraCompilationArtifacts)
import Distribution.Types.ComponentLocalBuildInfo (ComponentLocalBuildInfo (..), componentIsIndefinite)
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Types.UnitId (unUnitId)
import Distribution.Utils.NubList (NubListR, toNubListR)
import Distribution.Utils.Path
import Distribution.Verbosity (VerbosityLevel (..))
import Distribution.Version (Version, mkVersion)
import Language.Haskell.Extension (Language (Haskell98))

-- | What every GHC invocation over the component is given, a link
-- included: Cabal's @linkGhcOptions@.
linkGhcOptions :: UnitOptions -> BuildInfo -> ComponentLocalBuildInfo -> GhcOptions
linkGhcOptions opts bi clbi =
    mempty
        { -- Respect -v0, but don't crank up verbosity on GHC if
          -- Cabal verbosity is requested. For that, use --ghc-option=-v instead!
          ghcOptVerbosity = toFlag (min (optToolVerbosity opts) Normal)
        , ghcOptCcOptions = ccOptions bi
        , ghcOptCxxOptions = cxxOptions bi
        , ghcOptAsmOptions = asmOptions bi
        , ghcOptLinkOptions = ldOptions bi
        , ghcOptCppOptions = cppOptions bi
        , ghcOptJSppOptions = jsppOptions bi
        , ghcOptExtra = hcOptions GHC bi <> cmmOptions bi
        , ghcOptCabal = toFlag True
        , ghcOptThisUnitId = case clbi of
            LibComponentLocalBuildInfo{componentCompatPackageKey = pk} ->
                toFlag pk
            _ | not (unitIdForExes implInfo) -> mempty
            ExeComponentLocalBuildInfo{componentUnitId = uid} ->
                toFlag (unUnitId uid)
            TestComponentLocalBuildInfo{componentUnitId = uid} ->
                toFlag (unUnitId uid)
            BenchComponentLocalBuildInfo{componentUnitId = uid} ->
                toFlag (unUnitId uid)
            FLibComponentLocalBuildInfo{componentUnitId = uid} ->
                toFlag (unUnitId uid)
        , ghcOptThisComponentId = case clbi of
            LibComponentLocalBuildInfo
                { componentComponentId = cid
                , componentInstantiatedWith = insts
                } ->
                    if null insts
                        then mempty
                        else toFlag cid
            _ -> mempty
        , ghcOptInstantiatedWith = case clbi of
            LibComponentLocalBuildInfo{componentInstantiatedWith = insts} ->
                insts
            _ -> []
        , ghcOptNoCode = toFlag $ componentIsIndefinite clbi
        , ghcOptHideAllPackages = toFlag True
        , ghcOptWarnMissingHomeModules = toFlag $ flagWarnMissingHomeModules implInfo
        , ghcOptPackageDBs = optPackageDBs opts
        , ghcOptPackages = toNubListR $ mkGhcOptPackages mempty clbi
        , ghcOptSplitSections = toFlag (splitSections build)
        , ghcOptSplitObjs = toFlag (splitObjs build)
        , ghcOptSourcePathClear = toFlag True
        , ghcOptCppIncludes =
            toNubListR [coerceSymbolicPath (componentAutogenDirectory opts clbi </> makeRelativePathEx cppHeaderName)]
        , ghcOptFfiIncludes = toNubListR $ map getSymbolicPath $ includes bi
        , ghcOptOptimisation = toGhcOptimisation (withOptimization build)
        , ghcOptDebugInfo = toFlag (withDebugInfo build)
        , ghcOptLanguage = toFlag (fromMaybe Haskell98 (defaultLanguage bi))
        , -- Unsupported extensions have already been checked by configure
          ghcOptExtensions = toNubListR $ usedExtensions bi
        , ghcOptExtensionMap = Map.fromList . compilerExtensions $ comp
        , -- Use -pgmc to ensure that Cabal always passes cc-options, ld-options to GHC (#4435, #9801)
          -- We can only do this on GHC >= 9.4, as we need https://gitlab.haskell.org/ghc/ghc/-/merge_requests/6949
          -- Without that GHC MR, this change would cause GHC to never pass -no-pie when linking,
          -- which can cause breakage depending on the C toolchain use. We would have to appropriately
          -- pass -pgmc-supports-no-pie as appropriate to avoid this regression.
          ghcOptCcProgram =
            ghcOptionsSince (mkVersion [9, 4]) comp (maybeToFlag (optCCompiler opts))
        , -- The assumption that the C++ compiler is part of the toolchain is only since ghc-9.4.
          ghcOptGppProgram =
            ghcOptionsSince (mkVersion [9, 4]) comp (maybeToFlag (optCxxCompiler opts))
        }
  where
    comp = optCompiler opts
    implInfo = getImplInfo comp
    build = optBuildOptions opts

-- | What a compile of the component's modules is given, with its
-- outputs under @odir@: Cabal's @componentGhcOptions@.
componentGhcOptions :: UnitOptions -> BuildInfo -> ComponentLocalBuildInfo -> SymbolicPath Pkg (Dir build) -> GhcOptions
componentGhcOptions opts bi clbi odir =
    (linkGhcOptions opts bi clbi)
        { ghcOptSourcePath =
            toNubListR $
                hsSourceDirs bi
                    ++ [coerceSymbolicPath odir]
                    ++ [componentAutogenDirectory opts clbi]
                    ++ [packageAutogenDirectory opts]
        , ghcOptCppIncludePath = includePaths opts bi clbi odir
        , ghcOptObjDir = toFlag $ coerceSymbolicPath odir
        , ghcOptHiDir = toFlag $ coerceSymbolicPath odir
        , ghcOptHieDir =
            if flagHie (getImplInfo (optCompiler opts))
                then toFlag (coerceSymbolicPath odir </> (extraCompilationArtifacts </> makeRelativePathEx "hie"))
                else NoFlag
        , ghcOptStubDir = toFlag $ coerceSymbolicPath odir
        , ghcOptOutputDir = toFlag $ coerceSymbolicPath odir
        , ghcOptBytecodeDir = toFlag $ coerceSymbolicPath odir
        }

-- | The CPP include path: the generated header's directories, the
-- output directory, the package's include directories, and each of
-- those again under the build directory, where a configure script may
-- have written headers.
includePaths :: UnitOptions -> BuildInfo -> ComponentLocalBuildInfo -> SymbolicPath Pkg p -> NubListR (SymbolicPath Pkg (Dir Include))
includePaths opts bi clbi odir =
    toNubListR $
        [ coerceSymbolicPath $ componentAutogenDirectory opts clbi
        , coerceSymbolicPath $ packageAutogenDirectory opts
        , coerceSymbolicPath odir
        ]
            ++ includeDirs bi
            ++ [ buildDirectory opts </> dir
               | dir <- mapMaybe (symbolicPathRelative_maybe . unsafeCoerceSymbolicPath) $ includeDirs bi
               ]

-- | What the compile of one extra source is given, its object under
-- @odir@: Cabal's @sourcesGhcOptions@. A C or C++ source takes
-- 'cSourceGhcOptions' or 'cxxSourceGhcOptions' instead.
sourceGhcOptions :: UnitOptions -> BuildInfo -> ComponentLocalBuildInfo -> SymbolicPath Pkg (Dir Artifacts) -> SymbolicPath Pkg File -> GhcOptions
sourceGhcOptions opts bi clbi odir filename =
    (componentGhcOptions opts bi clbi odir)
        { ghcOptVerbosity = toFlag (min (optToolVerbosity opts) Normal)
        , ghcOptMode = toFlag GhcModeCompile
        , ghcOptInputFiles = toNubListR [filename]
        , ghcOptObjDir = toFlag odir
        , ghcOptPackages = toNubListR $ mkGhcOptPackages mempty clbi
        , -- cpp-options apply only to .hs files; GHC ignores -optP for non-Haskell
          -- files (and since 9.10 this behavior is explicit/enforced)
          ghcOptCppOptions = []
        }

-- | A C source's compile, Cabal's @splitCandCxxOptions CcProgram@: the
-- C compiler named, and the C++ options replaced by the optimisation and
-- debug flags followed by the @cxx-options@ (none before GHC 8.10, which
-- passes both through @-optc@). The C options stay the @cc-options@
-- alone, so the optimisation flags go where a C compile does not read
-- them, as in Cabal.
cSourceGhcOptions :: UnitOptions -> BuildInfo -> ComponentLocalBuildInfo -> SymbolicPath Pkg (Dir Artifacts) -> SymbolicPath Pkg File -> GhcOptions
cSourceGhcOptions opts bi clbi odir filename =
    base
        { -- C++ compiler options: GHC >= 8.10 requires -optcxx, older requires -optc
          -- we want to be able to support cxx-options and cc-options separately
          -- https://gitlab.haskell.org/ghc/ghc/-/issues/16477
          ghcOptCxxOptions = ghcOptionsSince (mkVersion [8, 10]) comp (optimizationCFlags opts ++ cxxOptions bi)
        , -- We pass -pgmc to ensure that GHC respects cc-options and
          -- ld-options (#4435, #9801), for C and C++ sources only; see
          -- Cabal's splitCandCxxOptions.
          ghcOptCcProgram = maybeToFlag (optCCompiler opts)
        }
  where
    base = sourceGhcOptions opts bi clbi odir filename
    comp = optCompiler opts

-- | A C++ source's compile, Cabal's @splitCandCxxOptions CxxProgram@:
-- the C++ compiler named, and the C options replaced by the optimisation
-- and debug flags followed by the @cc-options@ (none before GHC 8.10).
-- The C++ options stay the @cxx-options@ alone, as in Cabal.
cxxSourceGhcOptions :: UnitOptions -> BuildInfo -> ComponentLocalBuildInfo -> SymbolicPath Pkg (Dir Artifacts) -> SymbolicPath Pkg File -> GhcOptions
cxxSourceGhcOptions opts bi clbi odir filename =
    base
        { -- C compiler options: GHC >= 8.10 requires -optcxx, older requires -optc
          -- we want to be able to support cxx-options and cc-options separately
          -- https://gitlab.haskell.org/ghc/ghc/-/issues/16477
          ghcOptCcOptions = ghcOptionsSince (mkVersion [8, 10]) comp (optimizationCFlags opts ++ ccOptions bi)
        , -- We explicitly pass the C++ compiler via -pgmcxx because GHC >= 9.4
          -- does not automatically detect it from the toolchain. Without this GHC
          -- falls back to a gcc as a C++ compiler (#11805).
          ghcOptGppProgram = ghcOptionsSince (mkVersion [9, 4]) comp (maybeToFlag (optCxxCompiler opts))
        , -- For GHC < 9.4, which does not support -pgmcxx, the C++
          -- compiler goes in as -pgmc (#11805).
          ghcOptCcProgram = ghcOptionsBefore (mkVersion [9, 4]) comp (maybeToFlag (optCxxCompiler opts))
        }
  where
    base = sourceGhcOptions opts bi clbi odir filename
    comp = optCompiler opts

-- | The C compiler's optimisation and debug flags for the build options.
optimizationCFlags :: UnitOptions -> [String]
optimizationCFlags opts =
    ( case withOptimization build of
        -- see --disable-optimization
        NoOptimisation -> []
        -- '*-options: -O[n]' is generally not needed. When building with
        -- optimisations Cabal automatically adds '-O2' for * code. Setting it
        -- yourself interferes with the --disable-optimization flag.
        -- see https://github.com/haskell/cabal/pull/8250
        NormalOptimisation -> ["-O2"]
        -- see --enable-optimization
        MaximumOptimisation -> ["-O2"]
    )
        ++ ( case withDebugInfo build of
                NoDebugInfo -> []
                MinimalDebugInfo -> ["-g1"]
                NormalDebugInfo -> ["-g"]
                MaximalDebugInfo -> ["-g3"]
           )
  where
    build = optBuildOptions opts

-- | Options only for a GHC older than the version.
ghcOptionsBefore :: Monoid a => Version -> Compiler -> a -> a
ghcOptionsBefore ver comp defOptions =
    case compilerCompatVersion GHC comp of
        Just v
            | v < ver -> defOptions
            | otherwise -> mempty
        Nothing -> mempty

toGhcOptimisation :: OptimisationLevel -> Flag GhcOptimisation
toGhcOptimisation NoOptimisation = mempty
toGhcOptimisation NormalOptimisation = toFlag GhcNormalOptimisation
toGhcOptimisation MaximumOptimisation = toFlag GhcMaximumOptimisation
