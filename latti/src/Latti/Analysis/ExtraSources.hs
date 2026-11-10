{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}

-- | The compiles of a component's extra sources, its C, C++,
-- JavaScript, assembler and C-- files: one @ghc -c@ per source and
-- needed way, in the order Cabal compiled them. Cabal's
-- @buildAllExtraSources@ with its option computation and without its
-- spawns, over 'UnitOptions'.
module Latti.Analysis.ExtraSources (
    extraSourceSteps,
) where

import Latti.Analysis.GhcOptions (cSourceGhcOptions, cxxSourceGhcOptions, sourceGhcOptions)
import Latti.Analysis.GhcStep (GhcStep (..))
import Latti.Analysis.UnitOptions

import Distribution.PackageDescription (BuildInfo (..))
import Distribution.Simple.BuildWay
import Distribution.Simple.Flag (toFlag)
import Distribution.Simple.GHC.Build.Utils (isC, isCxx, withDynFLib)
import Distribution.Simple.Program.GHC
import Distribution.System (Arch (JavaScript), Platform (..))
import Distribution.Types.Component (Component (..), componentBuildInfo)
import Distribution.Types.ComponentLocalBuildInfo (ComponentLocalBuildInfo, componentIsIndefinite)
import Distribution.Types.TargetInfo (TargetInfo (..))
import Distribution.Utils.Path

-- | The compile actions of the component's extra sources, and the
-- sources themselves, in the order their objects go to the link. The C
-- sources the preprocessors write come first among the C sources, as
-- Cabal compiled the extras it found in front of @c-sources@. An
-- indefinite component has none.
extraSourceSteps ::
    Maybe (SymbolicPath Pkg File) ->
    -- ^ An optional non-Haskell Main file
    [SymbolicPath Pkg File] ->
    -- ^ The C sources the preprocessors write beside the preprocessed
    -- modules
    SymbolicPath Pkg (Dir Artifacts) ->
    -- ^ The build directory for this target
    (Bool -> [BuildWay], Bool -> BuildWay, BuildWay) ->
    -- ^ Needed build ways
    UnitOptions ->
    TargetInfo ->
    -- ^ The component as built
    ([GhcStep], [SymbolicPath Pkg File])
extraSourceSteps mbMainFile written buildTargetDir (neededLibWays, neededFLibWay, neededExeWay) opts target
    | componentIsIndefinite clbi = ([], [])
    | otherwise =
        ( concat
            [ steps cSourceGhcOptions cSourcesWithMain
            , steps cxxSourceGhcOptions cxxSourcesWithMain
            , steps sourceGhcOptions jsSourcesIfSupported
            , steps sourceGhcOptions (asmSources bi)
            , steps sourceGhcOptions (cmmSources bi)
            ]
        , concat [written ++ cSources bi ++ mainIf isC, cxxSourcesWithMain, jsSourcesIfSupported, asmSources bi, cmmSources bi]
        )
  where
    component = targetComponent target
    clbi = targetCLBI target
    bi = componentBuildInfo component
    Platform hostArch _ = optPlatform opts

    -- An executable's main file is compiled as one of the extra sources
    -- when it is C or C++.
    cSourcesWithMain = written ++ cSources bi ++ mainIf isC
    cxxSourcesWithMain = cxxSources bi ++ mainIf isCxx
    mainIf isKind = case component of
        CExe{}
            | Just main <- mbMainFile
            , isKind (getSymbolicPath main) ->
                [main]
        _otherwise -> []

    -- JS files are C-like with GHC's JS backend: they are "compiled"
    -- into `.o` files (renamed with a header). This is a difference
    -- from GHCJS, for which we only pass the JS files at link time.
    jsSourcesIfSupported
        | hostArch == JavaScript = jsSources bi
        | otherwise = []

    steps ::
        (UnitOptions -> BuildInfo -> ComponentLocalBuildInfo -> SymbolicPath Pkg (Dir Artifacts) -> SymbolicPath Pkg File -> GhcOptions) ->
        [SymbolicPath Pkg File] ->
        [GhcStep]
    steps sourceOptions sources =
        [ CompileExtra
            { extraSource = sourceFile
            , extraWay = way
            , extraOptions = wayOpts
            }
        | sourceFile <- sources
        , (way, wayOpts) <- waysOf (sourceOptions opts bi clbi buildTargetDir sourceFile)
        ]

    -- The ways a source is compiled in, with the options of each.
    waysOf :: GhcOptions -> [(BuildWay, GhcOptions)]
    waysOf baseSrcOpts =
        let
            -- -fPIC is used in case you are using the repl
            -- of a dynamically linked GHC
            vanillaSrcOpts = baseSrcOpts{ghcOptFPic = toFlag True}
            profSrcOpts =
                vanillaSrcOpts
                    `mappend` mempty
                        { ghcOptProfilingMode = toFlag True
                        }
            sharedSrcOpts =
                vanillaSrcOpts
                    `mappend` mempty
                        { ghcOptFPic = toFlag True
                        , ghcOptDynLinkMode = toFlag GhcDynamicOnly
                        }
            profSharedSrcOpts =
                vanillaSrcOpts
                    `mappend` mempty
                        { ghcOptProfilingMode = toFlag True
                        , ghcOptFPic = toFlag True
                        , ghcOptDynLinkMode = toFlag GhcDynamicOnly
                        }
            -- Every way's objects go in one directory, so two sources
            -- with one name would collide, as in Cabal.
            oneWay = \case
                StaticWay -> vanillaSrcOpts
                DynWay -> sharedSrcOpts
                ProfWay -> profSrcOpts
                ProfDynWay -> profSharedSrcOpts
         in
            case component of
                -- A library's extra objects are compiled in every way it
                -- wants, with the way's object suffix.
                CLib _lib ->
                    [ (way, wayOpts)
                    | way <- neededLibWays (componentIsIndefinite clbi)
                    , let wayOpts = case way of
                            StaticWay -> vanillaSrcOpts
                            DynWay -> sharedSrcOpts{ghcOptObjSuffix = toFlag "dyn_o"}
                            ProfWay -> profSrcOpts{ghcOptObjSuffix = toFlag "p_o"}
                            ProfDynWay -> profSharedSrcOpts{ghcOptObjSuffix = toFlag "p_dyn_o"}
                    ]
                CFLib flib ->
                    let way = neededFLibWay (withDynFLib flib) in [(way, oneWay way)]
                -- An executable, test suite or benchmark: its one way.
                _exeLike -> [(neededExeWay, oneWay neededExeWay)]
