{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RankNTypes #-}

-- | The compile actions of a component's extra sources, its C, C++,
-- JavaScript, assembler and C-- files: Cabal's @buildAllExtraSources@
-- with its option computation kept and its spawns gone (PLAN.md, action
-- graph step 3). 'extraSourceSteps' is a pure function to one 'GhcStep' per
-- source and needed way, in the order Cabal compiled them.
module Distribution.Simple.GHC.Build.ExtraSources
  ( extraSourceSteps
  ) where

import Distribution.Simple.Flag
import qualified Distribution.Simple.GHC.Internal as Internal
import Distribution.Simple.Program.GHC

import Distribution.Types.BuildInfo
import Distribution.Types.Component
import Distribution.Types.TargetInfo

import Distribution.Simple.BuildWay
import Distribution.Simple.GHC.Build.Utils
import Distribution.Simple.LocalBuildInfo
import Distribution.System (Arch (JavaScript), Platform (..))
import Distribution.Types.ComponentLocalBuildInfo
import Distribution.Utils.Path
import Distribution.Simple.GHC.Build.Steps (GhcStep (..))

-- | The compile actions of the component's extra sources, and the
-- sources themselves, candidates apart, in the order their objects go to
-- the link. The C sources the preprocessors write come first among the
-- C sources, as Cabal compiled the extras it found in front of
-- @c-sources@. An indefinite component has none.
extraSourceSteps
  :: Maybe (SymbolicPath Pkg File)
  -- ^ An optional non-Haskell Main file
  -> [SymbolicPath Pkg File]
  -- ^ The C sources @hsc2hs@ writes beside the preprocessed modules
  -> Maybe (SymbolicPath Pkg File, [SymbolicPath Pkg File])
  -- ^ The candidate C sources @c2hs@ may write, and the 'Discover'
  -- output that says which it did
  -> SymbolicPath Pkg (Dir Artifacts)
  -- ^ The build directory for this target
  -> (Bool -> [BuildWay], Bool -> BuildWay, BuildWay)
  -- ^ Needed build ways
  -> LocalBuildInfo
  -> TargetInfo
  -- ^ The component as built
  -> ([GhcStep], [SymbolicPath Pkg File])
extraSourceSteps mbMainFile written candidates buildTargetDir (neededLibWays, neededFLibWay, neededExeWay) lbi target
  | componentIsIndefinite clbi = ([], [])
  | otherwise =
      ( concat
          [ steps (Internal.splitCandCxxOptions Internal.CcProgram) cSourcesWithMain
          , steps (Internal.splitCandCxxOptions Internal.CxxProgram) cxxSourcesWithMain
          , steps Internal.sourcesGhcOptions jsSourcesIfSupported
          , steps Internal.sourcesGhcOptions (asmSources bi)
          , steps Internal.sourcesGhcOptions (cmmSources bi)
          ]
      , concat [written ++ cSources bi ++ mainIf isC, cxxSourcesWithMain, jsSourcesIfSupported, asmSources bi, cmmSources bi]
      )
  where
    component = targetComponent target
    clbi = targetCLBI target
    bi = componentBuildInfo component
    Platform hostArch _ = hostPlatform lbi

    -- An executable's main file is compiled as one of the extra sources
    -- when it is C or C++.
    cSourcesWithMain = candidateSources ++ written ++ cSources bi ++ mainIf isC
    candidateSources = maybe [] snd candidates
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

    steps componentSourceGhcOptions sources =
      [ CompileExtra
          { extraSource = sourceFile
          , extraWay = way
          , extraCandidate = case candidates of
              Just (discovered, candidateSrcs) | sourceFile `elem` candidateSrcs -> Just discovered
              _ -> Nothing
          , extraOptions = opts
          }
      | sourceFile <- sources
      , (way, opts) <- waysOf (componentSourceGhcOptions (toolVerbosity lbi) lbi bi clbi buildTargetDir sourceFile)
      ]

    -- The ways a source is compiled in, with the options of each.
    waysOf :: GhcOptions -> [(BuildWay, GhcOptions)]
    waysOf baseSrcOpts =
      let
        vanillaSrcOpts =
          -- -fPIC is used in case you are using the repl
          -- of a dynamically linked GHC
          baseSrcOpts{ghcOptFPic = toFlag True}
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
        -- TODO: Placing all Haskell, C, & C++ objects in a single directory
        --       Has the potential for file collisions. In general we would
        --       consider this a user error. However, we should strive to
        --       add a warning if this occurs.
        oneWay = \case
          StaticWay -> vanillaSrcOpts
          DynWay -> sharedSrcOpts
          ProfWay -> profSrcOpts
          ProfDynWay -> profSharedSrcOpts
       in
        case component of
          -- For libraries, we compile extra objects in the four ways: vanilla, shared, profiled and profiled shared.
          -- We suffix shared objects with `.dyn_o`, profiled ones with `.p_o` and profiled shared ones with `.p_dyn_o`.
          CLib _lib ->
            [ (way, opts)
            | way <- neededLibWays (componentIsIndefinite clbi)
            , let opts = case way of
                    StaticWay -> vanillaSrcOpts
                    DynWay -> sharedSrcOpts{ghcOptObjSuffix = toFlag "dyn_o"}
                    ProfWay -> profSrcOpts{ghcOptObjSuffix = toFlag "p_o"}
                    ProfDynWay -> profSharedSrcOpts{ghcOptObjSuffix = toFlag "p_dyn_o"}
            ]
          CFLib flib ->
            let way = neededFLibWay (withDynFLib flib) in [(way, oneWay way)]
          -- For the remaining component types (Exec, Test, Bench), we also
          -- determine with which options to build the objects (vanilla vs shared vs
          -- profiled), but predicate is the same for the three kinds.
          _exeLike -> [(neededExeWay, oneWay neededExeWay)]
