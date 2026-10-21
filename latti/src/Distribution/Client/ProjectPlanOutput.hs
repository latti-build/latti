{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | @plan.json@: the plan as cabal-install writes it. The project status
-- that followed it here (the up-to-date cache, the @.ghc.environment@
-- file) went with cabal-install's builder (2026-10-21): the engine's
-- traces say what is up to date ("Latti.Build"), and the environment is
-- @latti run@'s ("Latti.Run").
module Distribution.Client.ProjectPlanOutput (
    -- * Plan output
    writePlanExternalRepresentation,
    encodePlanAsJson,
) where

import Distribution.Client.HashValue (hashValue, showHashValue)
import Distribution.Client.ProjectPlanning.Types
import Latti.ConcretePlan
import Distribution.Client.Types.ConfiguredId (confInstId)
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.Repo (RemoteRepo (..), Repo (..))
import Distribution.Client.Version (cabalInstallVersion)

import qualified Distribution.Client.InstallPlan as InstallPlan
import qualified Distribution.Client.Utils.Json as J

import qualified Distribution.Solver.Types.ComponentDeps as ComponentDeps

import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Simple.BuildPaths (
    buildInfoPref,
    dllExtension,
 )
import Distribution.Simple.Compiler
import Distribution.Simple.Utils
import Distribution.System
import Distribution.Types.Version (
    mkVersion,
 )
import Distribution.Utils.Path hiding (
    (<.>),
    (</>),
 )

import Distribution.Pretty (Pretty (..), prettyShow)

import Control.Monad ((<=<))

import qualified Data.ByteString.Builder as BB

import System.FilePath

import Data.Maybe (fromMaybe)
import Distribution.Client.Utils (readMaybe)

-----------------------------------------------------------------------------
-- Writing plan.json files
--

-- | Write out a representation of the install plan, with the paths of
-- its units, to the given file.
--
-- This is for the benefit of debugging and external tools like editors.
writePlanExternalRepresentation ::
    FilePath ->
    ElaboratedSharedConfig ->
    ConcreteInstallPlan ->
    IO ()
writePlanExternalRepresentation planFile shared plan =
    writeFileAtomic planFile
        $ BB.toLazyByteString
            . J.encodeToBuilder
        $ encodePlanAsJson shared plan (const [])

-- | Renders a subset of the elaborated install plan in a semi-stable JSON
-- format, each unit's object extended with the fields the function
-- gives it (@latti plan@ adds the unit's edges, "Latti.Export.Json").
encodePlanAsJson :: ElaboratedSharedConfig -> ConcreteInstallPlan -> (ConcreteUnit -> [J.Pair]) -> J.Value
encodePlanAsJson elaboratedSharedConfig plan extension =
    -- TODO: [nice to have] include all of the sharedPackageConfig and all of
    --      the parts of the elaboratedInstallPlan
    J.object
        [ "cabal-version" J..= jdisplay cabalInstallVersion
        , "cabal-lib-version" J..= jdisplay cabalVersion
        , "compiler-id"
            J..= (J.String . showCompilerId . pkgConfigCompiler)
                elaboratedSharedConfig
        , "compiler-abi" J..= jdisplay (compilerAbiTag (pkgConfigCompiler elaboratedSharedConfig))
        , "os" J..= jdisplay os
        , "arch" J..= jdisplay arch
        , "install-plan" J..= installPlanToJ plan
        ]
  where
    plat :: Platform
    plat@(Platform arch os) = pkgConfigPlatform elaboratedSharedConfig

    installPlanToJ :: ConcreteInstallPlan -> [J.Value]
    installPlanToJ = map planPackageToJ . InstallPlan.toList

    planPackageToJ :: ConcretePlanPackage -> J.Value
    planPackageToJ pkg =
        case pkg of
            InstallPlan.PreExisting ipi -> installedPackageInfoToJ ipi
            InstallPlan.Configured unit -> elaboratedPackageToJ False unit
            InstallPlan.Installed unit -> elaboratedPackageToJ True unit
    -- Note that the plan.json currently only uses the elaborated plan,
    -- not the improved plan. So we will not get the Installed state for
    -- that case, but the code supports it in case we want to use this
    -- later in some use case where we want the status of the build.

    installedPackageInfoToJ :: InstalledPackageInfo -> J.Value
    installedPackageInfoToJ ipi =
        -- Pre-existing packages lack configuration information such as their flag
        -- settings or non-lib components. We only get pre-existing packages for
        -- the global/core packages however, so this isn't generally a problem.
        -- So these packages are never local to the project.
        --
        J.object
            [ "type" J..= J.String "pre-existing"
            , "id" J..= (jdisplay . installedUnitId) ipi
            , "pkg-name" J..= (jdisplay . pkgName . packageId) ipi
            , "pkg-version" J..= (jdisplay . pkgVersion . packageId) ipi
            , "depends" J..= map jdisplay (installedDepends ipi)
            ]

    elaboratedPackageToJ :: Bool -> ConcreteUnit -> J.Value
    elaboratedPackageToJ isInstalled unit@ConcreteUnit{unitPlan = elab} =
        J.object $
            [ "type"
                J..= J.String
                    ( if isInstalled
                        then "installed"
                        else "configured"
                    )
            , "id" J..= (jdisplay . installedUnitId) elab
            , "pkg-name" J..= (jdisplay . pkgName . packageId) elab
            , "pkg-version" J..= (jdisplay . pkgVersion . packageId) elab
            , -- The `x-revision` field is a feature of repos (not cabal itself),
              -- but it's needed for external tools to unambiguously fetch
              -- packages without having to use index-state and go through
              -- the whole repo index, so we include it in the plan file.
              "pkg-revision" J..= J.Number (elaboratedPackageToRevision elab)
            , "flags"
                J..= J.object
                    [ PD.unFlagName fn J..= v
                    | (fn, v) <- PD.unFlagAssignment (elabFlagAssignment elab)
                    ]
            , "style" J..= J.String (if elabLocalToProject elab then "local" else "inplace")
            , "pkg-src" J..= packageLocationToJ (elabPkgSourceLocation elab)
            ]
                ++ [ "pkg-cabal-sha256" J..= J.String (showHashValue hash)
                   | Just hash <- [fmap hashValue (elabPkgDescriptionOverride elab)]
                   ]
                ++ [ "pkg-src-sha256" J..= J.String (showHashValue hash)
                   | Just hash <- [elabPkgSourceHash elab]
                   ]
                ++ ["dist-dir" J..= J.String dist_dir, buildInfoFileLocation]
                ++ case elabPkgOrComp elab of
                    ElabPackage pkg ->
                        let components =
                                J.object $
                                    [ comp2str c
                                        J..= J.object
                                            ( [ "depends" J..= map (jdisplay . confInstId) ldeps
                                              , "exe-depends" J..= map (jdisplay . confInstId) edeps
                                              ]
                                                ++ bin_file c
                                            )
                                    | (c, (ldeps, edeps)) <-
                                        ComponentDeps.toList $
                                            ComponentDeps.zip
                                                (pkgLibDependencies pkg)
                                                (pkgExeDependencies pkg)
                                    ]
                         in ["components" J..= components]
                    ElabComponent comp ->
                        [ "depends" J..= map (jdisplay . confInstId) (elabLibDependencies elab)
                        , "exe-depends" J..= map jdisplay (elabExeDependencies elab)
                        , "component-name" J..= J.String (comp2str (compSolverName comp))
                        ]
                            ++ bin_file (compSolverName comp)
                ++ extension unit
      where
        -- \| Only add build-info file location if the Setup.hs CLI
        -- is recent enough to be able to generate build info files.
        -- Otherwise, write 'null'.
        --
        -- Consumers of `plan.json` can use the nullability of this file location
        -- to indicate that the given component uses `build-type: Custom`
        -- with an old lib:Cabal version.
        buildInfoFileLocation :: J.Pair
        buildInfoFileLocation
            | elabSetupScriptCliVersion elab < mkVersion [3, 7, 0, 0] =
                "build-info" J..= J.Null
            | otherwise =
                "build-info" J..= J.String (getSymbolicPath $ buildInfoPref $ makeSymbolicPath dist_dir)

        packageLocationToJ :: PackageLocation -> J.Value
        packageLocationToJ pkgloc =
            case pkgloc of
                LocalUnpackedPackage local ->
                    J.object
                        [ "type" J..= J.String "local"
                        , "path" J..= J.String local
                        ]
                RepoTarballPackage repo _ ->
                    J.object
                        [ "type" J..= J.String "repo-tar"
                        , "repo" J..= repoToJ repo
                        ]

        repoToJ :: Repo -> J.Value
        repoToJ repo =
            case repo of
                RepoLocalNoIndex{..} ->
                    J.object
                        [ "type" J..= J.String "local-repo-no-index"
                        , "path" J..= J.String repoLocalDir
                        ]
                RepoSecure{..} ->
                    J.object
                        [ "type" J..= J.String "secure-repo"
                        , "uri" J..= J.String (show (remoteRepoURI repoRemote))
                        ]

        elaboratedPackageToRevision :: ElaboratedConfiguredPackage -> Double
        elaboratedPackageToRevision =
            fromMaybe 0
                . (readMaybe <=< lookup "x-revision")
                . PD.customFieldsPD
                . elabPkgDescription

        dist_dir :: FilePath
        dist_dir = unitBuildDirectory unit

        bin_file :: ComponentDeps.Component -> [J.Pair]
        bin_file c = case c of
            ComponentDeps.ComponentExe s -> bin_file' (PD.CExeName s)
            ComponentDeps.ComponentTest s -> bin_file' (PD.CTestName s)
            ComponentDeps.ComponentBench s -> bin_file' (PD.CBenchName s)
            ComponentDeps.ComponentFLib s -> flib_file' s
            _ -> []
        bin_file' name = ["bin-file" J..= J.String (unitExecutable unit name)]

        flib_file' :: Pretty a => a -> [J.Pair]
        flib_file' s =
            ["bin-file" J..= J.String bin]
          where
            bin = dist_dir </> "build" </> prettyShow s </> ("lib" ++ prettyShow s) <.> dllExtension plat

    comp2str :: ComponentDeps.Component -> String
    comp2str = prettyShow

    jdisplay :: Pretty a => a -> J.Value
    jdisplay = J.String . prettyShow

