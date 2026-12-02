-- | Setup.hs script policy
--
-- How a package's Setup is handled is decided here, from its description:
-- Simple and Configure packages build in-library, Custom and Hooks
-- packages through a Setup executable compiled against their own
-- @custom-setup@ stanza's @setup-depends@ (DESIGN.md §3). latti adds no
-- setup dependencies of its own: a Custom or Hooks package without the
-- stanza is rejected once the plan is known ('checkCustomSetup'). The
-- Cabal version a Setup executable speaks is the one the resolution has
-- in its setup closure ('packageSetupScriptSpecVersion').
--
-- @since 3.12.0.0
module Distribution.Client.ProjectPlanning.SetupPolicy (
    packageSetupScriptStyle,
    checkCustomSetup,
    packageSetupScriptSpecVersion,
)
where

import Distribution.Pretty (prettyShow)

import Distribution.Client.ProjectPlanning.Types (SetupScriptStyle (..))
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))
import Distribution.Solver.Types.ComponentDeps (ComponentDeps)
import qualified Distribution.Solver.Types.ComponentDeps as CD

import Distribution.CabalSpecVersion

import Distribution.Package
import Distribution.PackageDescription

import Distribution.Simple.Utils
import Distribution.Version

import Data.List (find)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Latti.Package as Model
import Latti.Resolved (Ref, ResolvedPackage (..), ResolvedPlan (..), libraryClosure, refPackageId)

-- | Work out the 'SetupScriptStyle' given the package description.
--
-- @since 3.12.0.0
packageSetupScriptStyle :: PackageDescription -> SetupScriptStyle
packageSetupScriptStyle pkg
    | buildType pkg `elem` [Custom, Hooks] = SetupCustomExplicitDeps
    | otherwise = SetupNonCustomInternalLib

-- | The packages of a plan that need a Setup executable and do not say
-- what to compile it against: a Custom or Hooks package without a
-- @custom-setup@ stanza. Empty when there are none, otherwise the lines
-- of the error. From @cabal-version: 1.24@ on, the parser already refuses
-- such a package; this catches the older ones. Only the packages the plan
-- chose are checked: the index has hundreds of them, and one only matters
-- when it is used.
checkCustomSetup :: ResolvedPlan -> [String]
checkCustomSetup plan
    | null missing = []
    | otherwise =
        "These packages have no custom-setup stanza, so nothing says what their Setup is compiled against:"
            : [ "  " ++ prettyShow pid ++ " (build-type: " ++ show build ++ ")"
              | (pid, build) <- missing
              ]
            ++ [ "latti adds no setup dependencies of its own. Add the stanza to each, for example"
               , "  custom-setup"
               , "    setup-depends: base, Cabal"
               , "with Cabal-hooks in place of Cabal for build-type: Hooks, or constrain the"
               , "package to a version that has one."
               ]
  where
    -- The build type and the stanza are the package model's: the
    -- constructors of 'Model.BuildType' are spelled as @build-type:@ is.
    missing =
        [ (packageId src, build)
        | src <- map resolvedSource (Map.elems (planBuilt plan))
        , let model = srcpkgModel src
              build = Model.packageBuildType model
        , build `elem` [Model.Custom, Model.Hooks]
        , Nothing <- [Model.packageSetupDepends model]
        ]

-- | Work out which version of the Cabal we will be using to talk to the
-- Setup.hs interface for this package.
--
-- In-library it is the Cabal latti carries; through a Setup executable,
-- the one the resolution has in the library closure of the package's
-- setup dependencies.
--
-- @since 3.12.0.0
packageSetupScriptSpecVersion ::
    SetupScriptStyle ->
    PackageDescription ->
    ResolvedPlan ->
    ComponentDeps [Ref] ->
    Version
-- We're going to be using the internal Cabal library, so the spec version of
-- that is simply the version of the Cabal code latti carries.
packageSetupScriptSpecVersion SetupNonCustomInternalLib _ _ _ =
    cabalVersion
-- In all other cases we have a look at what version of the Cabal lib the
-- resolution has. Or if it didn't depend on Cabal at all (which is very rare)
-- then we look at the .cabal file to see what spec version it declares.
-- The closure has one version of Cabal ("Latti.Resolved", 'planProblems').
packageSetupScriptSpecVersion _ pkg plan deps =
    case find ((cabalPkgname ==) . packageName) setupLibDeps of
        Just dep -> packageVersion dep
        Nothing -> mkVersion (cabalSpecMinimumLibraryVersion (specVersion pkg))
  where
    setupLibDeps =
        map refPackageId (Set.toList (libraryClosure plan (CD.setupDeps deps)))

cabalPkgname :: PackageName
cabalPkgname = mkPackageName "Cabal"
