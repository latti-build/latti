{-# LANGUAGE LambdaCase #-}

-- | The compiles of a component's extra sources, its C, C++, assembler
-- and C-- files: one @ghc -c@ per source and needed way, in the order
-- Cabal compiled them. What Cabal's @buildAllExtraSources@ decides, over
-- the unit's component.
module Latti.Analysis.ExtraSources (
    extraSourceSteps,
    objectFile,
) where

import Latti.Analysis.Ghc
import Latti.Analysis.GhcStep (GhcStep (..))
import Latti.Analysis.Linked (Linked (..))
import Latti.Analysis.Setting
import qualified Latti.Unit as Unit

import Distribution.Simple.BuildWay
import Distribution.Simple.Compiler (DebugInfoLevel (..), OptimisationLevel (..))
import Distribution.Simple.GHC.Build.Utils (isC, isCxx)
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Utils.Generic (isAbsoluteOnAnyPlatform)
import System.FilePath (replaceExtension, (</>))

-- | The compile actions of the component's extra sources, and the
-- sources themselves, in the order their objects go to the link. The C
-- sources the preprocessors write come first among the C sources, as
-- Cabal compiled the extras it found in front of @c-sources@. An
-- indefinite component has none.
extraSourceSteps ::
    Maybe FilePath ->
    -- ^ An optional non-Haskell Main file
    [FilePath] ->
    -- ^ The C sources the preprocessors write beside the preprocessed
    -- modules
    FilePath ->
    -- ^ The build directory for this target
    (Bool -> [BuildWay], BuildWay) ->
    -- ^ Needed build ways
    Setting ->
    Target ->
    ([GhcStep], [FilePath])
extraSourceSteps mbMainFile written buildTargetDir (neededLibWays, neededExeWay) setting target
    | linkedIndefinite l = ([], [])
    | otherwise =
        ( concat
            [ steps (CSource (optimisationFlags setting)) cSourcesWithMain
            , steps (CxxSource (optimisationFlags setting)) cxxSourcesWithMain
            , steps OtherSource asmSources
            , steps OtherSource cmmSources
            ]
        , concat [cSourcesWithMain, cxxSourcesWithMain, asmSources, cmmSources]
        )
  where
    l = targetLinked target
    fields = Unit.componentBuild (targetComponent target)
    asmSources = map spell (Unit.buildAsmSources fields)
    cmmSources = map spell (Unit.buildCmmSources fields)

    -- A program's main file is compiled as one of the extra sources
    -- when it is C or C++.
    cSourcesWithMain = written ++ map spell (Unit.buildCSources fields) ++ mainIf isC
    cxxSourcesWithMain = map spell (Unit.buildCxxSources fields) ++ mainIf isCxx
    mainIf isKind =
        [ main
        | not (isLibrary target)
        , Just main <- [mbMainFile]
        , isKind main
        ]

    steps :: Source -> [FilePath] -> [GhcStep]
    steps kind sources =
        [ CompileExtra
            { extraSource = sourceFile
            , extraWay = way
            , extraInvocation = invocation
            }
        | sourceFile <- sources
        , (way, invocation) <- waysOf (sourceInvocation kind sourceFile)
        ]

    -- What the compile of one extra source is given, its object under
    -- the build directory: Cabal's @sourcesGhcOptions@, with its
    -- @cpp-options@ left out, which apply to Haskell sources only (GHC
    -- ignores -optP for any other, explicitly since 9.10).
    sourceInvocation kind sourceFile =
        (componentInvocation buildTargetDir)
            { ghcMode = Just CompileOne
            , ghcInputFiles = [sourceFile]
            , ghcSource = kind
            }

    -- The ways a source is compiled in, with the invocation of each.
    waysOf :: GhcInvocation -> [(BuildWay, GhcInvocation)]
    waysOf base =
        let
            -- -fPIC is used in case you are using the repl
            -- of a dynamically linked GHC
            vanilla = base{ghcFPic = True}
            prof = vanilla{ghcProfiling = Just Nothing}
            shared = vanilla{ghcDynLink = Just DynamicOnly}
            profShared = vanilla{ghcProfiling = Just Nothing, ghcDynLink = Just DynamicOnly}
            -- Every way's objects go in one directory, so two sources
            -- with one name would collide, as in Cabal.
            oneWay = \case
                StaticWay -> vanilla
                DynWay -> shared
                ProfWay -> prof
                ProfDynWay -> profShared
         in
            if isLibrary target
                then -- A library's extra objects are compiled in every
                -- way it wants, with the way's object suffix.
                    [ (way, invocation)
                    | way <- neededLibWays (linkedIndefinite l)
                    , let invocation = case way of
                            StaticWay -> vanilla
                            DynWay -> shared{ghcObjSuffix = Just "dyn_o"}
                            ProfWay -> prof{ghcObjSuffix = Just "p_o"}
                            ProfDynWay -> profShared{ghcObjSuffix = Just "p_dyn_o"}
                    ]
                else -- A program: its one way.
                    [(neededExeWay, oneWay neededExeWay)]

-- | The C compiler's optimisation and debug flags for the build options.
optimisationFlags :: Setting -> [String]
optimisationFlags setting =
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
    build = settingBuildOptions setting

-- | Where the object of a source is: under the objects' directory for a
-- relative source, by its path there, and beside the source for an
-- absolute one, which is how GHC places it.
objectFile :: FilePath -> String -> FilePath -> FilePath
objectFile odir extension source
    | isAbsoluteOnAnyPlatform object = object
    | otherwise = odir </> object
  where
    object = replaceExtension source extension
