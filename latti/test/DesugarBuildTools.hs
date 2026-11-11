-- | The legacy @build-tools@ field of @Cabal-syntax@'s description,
-- rewritten once, as the package model reads it ("Latti.Package"): what
-- description-differential compares the model's rendering with.
--
-- @build-tools@ names a program; @build-tool-depends@ names an executable
-- of a package. Cabal translates the one into the other wherever it reads
-- them, and each place it does so may see a different list of the
-- package's executables. latti translates each entry once, at the parse,
-- against every executable the description declares, so every later reader
-- sees one answer:
--
-- * an entry that translates moves to 'buildToolDepends', after what the
--   field already lists, as Cabal's @getAllToolDependencies@ orders them;
-- * an entry that does not stays in 'buildTools', which from then on means
--   only a program found on the @PATH@ at configure time, nothing to solve
--   for or build.
module DesugarBuildTools (
    desugarBuildTools,
) where

import Data.Either (partitionEithers)

import Distribution.Compat.Lens (over)
import Distribution.Types.BuildInfo (BuildInfo (..))
import qualified Distribution.Types.BuildInfo.Lens as L
import Distribution.Types.ExeDependency (ExeDependency (..))
import Distribution.Types.GenericPackageDescription (GenericPackageDescription (..))
import Distribution.Types.LegacyExeDependency (LegacyExeDependency (..))
import Distribution.Types.PackageDescription (PackageDescription (..))
import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Types.PackageName (PackageName, mkPackageName)
import Distribution.Types.UnqualComponentName (UnqualComponentName, mkUnqualComponentName)

-- | Rewrite every @build-tools@ entry of every component, in every
-- conditional branch, that names an executable, into @build-tool-depends@.
-- Idempotent: what it leaves in @build-tools@ does not translate.
desugarBuildTools :: GenericPackageDescription -> GenericPackageDescription
desugarBuildTools gpd = over L.traverseBuildInfos rewrite gpd
  where
    self = pkgName (package (packageDescription gpd))
    exes = map fst (condExecutables gpd)
    rewrite bi =
        bi
            { buildToolDepends = buildToolDepends bi ++ known
            , buildTools = unknown
            }
      where
        (unknown, known) =
            partitionEithers [maybe (Left t) Right (desugarBuildTool self exes t) | t <- buildTools bi]

-- | Cabal's @Distribution.Simple.BuildToolDepends.desugarBuildToolSimple@.
-- A name is one of the package's own executables, which wins; or one of
-- eight tools known to be the executable of a package of the same name; or
-- neither, and has no translation.
--
-- The executables are all those the description declares, whatever their
-- conditions and buildability: the list Cabal's configure step sees after
-- @finalizePD@, and the one @pubgrub-cabal@ desugars against.
desugarBuildTool :: PackageName -> [UnqualComponentName] -> LegacyExeDependency -> Maybe ExeDependency
desugarBuildTool self exes (LegacyExeDependency name range)
    | tool `elem` exes = Just (ExeDependency self tool range)
    | name `elem` knownTools = Just (ExeDependency (mkPackageName name) tool range)
    | otherwise = Nothing
  where
    tool = mkUnqualComponentName name
    knownTools =
        [ "hscolour"
        , "haddock"
        , "happy"
        , "alex"
        , "hsc2hs"
        , "c2hs"
        , "cpphs"
        , "hspec-discover"
        ]
