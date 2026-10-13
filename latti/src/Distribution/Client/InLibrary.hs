-- | The build phases latti runs in-library, on the 'LocalBuildInfo' that
-- "Latti.Provider" projects from the plan node: Cabal's build, copy,
-- register and test, with no hooks. There is no configure phase: what
-- Cabal's configure computed is a function of the plan and the build
-- environment (DESIGN.md §8), and the only build type that runs
-- in-library is Simple. Configure, Custom and Hooks packages go through
-- a Setup executable (DESIGN.md §3), driven by
-- "Distribution.Client.ProjectBuilding.UnpackedPackage".
module Distribution.Client.InLibrary (
    build,
    copy,
    register,
    test,
)
where

import Distribution.Client.FileMonitor (MonitorFilePath)

import Distribution.Simple.Build (build_setupHooks, builtinPreBuildHooks)
import Distribution.Simple.Install (install_setupHooks)
import qualified Distribution.Simple.PreProcess as Cabal
import qualified Distribution.Simple.Register as Cabal
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Simple.SetupHooks.Internal (noInstallHooks)
import qualified Distribution.Simple.Test as Cabal
import Distribution.Types.BuildType (BuildType (..))
import Distribution.Types.LocalBuildInfo
import Distribution.Verbosity (VerbosityHandles)

build ::
    VerbosityHandles ->
    Cabal.BuildFlags ->
    LocalBuildInfo ->
    [String] ->
    IO [MonitorFilePath]
build verbHandles flags lbi _args =
    build_setupHooks
        (builtinPreBuildHooks Simple, const (return ()))
        verbHandles
        (localPkgDescr lbi)
        lbi
        flags
        Cabal.knownSuffixHandlers

copy ::
    VerbosityHandles ->
    Cabal.CopyFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
copy verbHandles flags lbi _args =
    install_setupHooks noInstallHooks verbHandles (localPkgDescr lbi) lbi flags

test ::
    VerbosityHandles ->
    Cabal.TestFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
test verb flags lbi args =
    Cabal.test args verb (localPkgDescr lbi) lbi flags

register ::
    Cabal.RegisterFlags ->
    LocalBuildInfo ->
    [String] ->
    IO ()
register flags lbi _args = Cabal.register (localPkgDescr lbi) lbi flags
