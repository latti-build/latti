-- | The configured unit ("Latti.Unit") of a node of the inherited
-- planner's plan. cabal-install's planner works on a node of its own,
-- 'ElaboratedConfiguredPackage', assembled in layers as it resolves,
-- configures, links and prunes (latti/README.md, "The plan node");
-- 'plannedUnit' reads the unit off a finished one. This is where
-- planning ends: nothing past it holds the planner's node.
module Latti.Unit.Planned (
    plannedUnits,
) where

import qualified Data.Set as Set

import qualified Distribution.Client.InstallPlan as InstallPlan
import qualified Distribution.Utils.Graph as Graph

import Distribution.Backpack.ModuleShape (ModuleShape (..))
import Distribution.Client.ProjectPlanning.Types
import Distribution.Package (packageId)
import qualified Distribution.PackageDescription as PD
import Distribution.Types.UnqualComponentName (mkUnqualComponentName)
import Distribution.Utils.Graph (nodeNeighbors)

import Latti.Unit (Backpack (..), Parts (..), Profile (..), Scope (..), TestSettings (..), Unit (..), UnitPlan)
import qualified Latti.Unit as Unit
import Latti.Unit.Model (componentsWith, packagePath, text)
import qualified Latti.Package as Model
import Latti.PackageDescription (Configured (..), ConfiguredPackage (..), cabalSpecVersion, renderPackagePath, requiredPrograms)

-- | The configured target graph of the planner's plan: every node its
-- unit, with the same edges.
plannedUnits :: ElaboratedInstallPlan -> UnitPlan
plannedUnits plan = InstallPlan.new (Graph.fromDistinctList (map planned (InstallPlan.toList plan)))
  where
    planned (InstallPlan.PreExisting ipi) = InstallPlan.PreExisting ipi
    planned (InstallPlan.Configured elab) = InstallPlan.Configured (plannedUnit elab)
    planned (InstallPlan.Installed elab) = InstallPlan.Installed (plannedUnit elab)

-- | The unit of a plan node.
plannedUnit :: ElaboratedConfiguredPackage -> Unit
plannedUnit elab =
    Unit
        { unitId = elabUnitId elab
        , unitComponentId = elabComponentId elab
        , unitPackageId = packageId elab
        , unitScope = scope
        , unitFlags = elabFlagAssignment elab
        , unitFlagDefaults = elabFlagDefaults elab
        , unitBackpack =
            Backpack
                { backpackInstantiation = elabInstantiatedWith elab
                , backpackRequirements = elabLinkedInstantiatedWith elab
                , backpackIncludes = case elabPkgOrComp elab of
                    ElabComponent comp -> compLinkedLibDependencies comp
                    ElabPackage _ -> []
                , backpackOrder = case elabPkgOrComp elab of
                    ElabComponent comp -> compOrderLibDependencies comp
                    ElabPackage _ -> []
                , backpackOpen = not (Set.null (modShapeRequires (elabModuleShape elab)))
                }
        , unitWorkspace = elabLocalToProject elab
        , unitLocation = elabPkgSourceLocation elab
        , unitSourceHash = elabPkgSourceHash elab
        , unitCabalFile = elabPkgDescriptionOverride elab
        , unitModel = cfgConfigured cfg
        , unitComponents = componentsWith (\_ fields -> fields) (packageId elab) profile scope (cfgConfigured cfg)
        , unitBuildType = case Model.packageBuildType model of
            Model.Simple -> PD.Simple
            Model.Configure -> PD.Configure
            Model.Custom -> PD.Custom
            Model.Hooks -> PD.Hooks
            Model.Make -> PD.Make
        , unitSpecVersion = cabalSpecVersion model
        , unitRevision = Model.packageRevision model
        , unitHasLibrary =
            any
                (Model.buildable . Model.componentBuildFields . configuredComponent)
                (maybe [] pure (configuredLibrary (cfgConfigured cfg)) ++ map snd (configuredSublibraries (cfgConfigured cfg)))
        , unitExecutables = [mkUnqualComponentName (text n) | (Model.ComponentName n, _) <- configuredExecutables (cfgConfigured cfg)]
        , unitDataFiles = map renderPackagePath (Model.packageDataFiles model)
        , unitDataDir = packagePath (packageId elab) (Model.packageDataDir model)
        , unitSynopsis = text (Model.packageSynopsis model)
        , unitCopyright = text (Model.packageCopyright model)
        , unitHomepage = text (Model.packageHomepage model)
        , unitRequiredPrograms = requiredPrograms (elabEnabledSpec elab) (cfgConfigured cfg)
        , unitDescription = elabPkgDescription elab
        , unitAvailable = elabEnabledSpec elab
        , unitStanzasRequested = elabStanzasRequested elab
        , unitStanzasAvailable = elabStanzasAvailable elab
        , unitCanonical = elabIsCanonical elab
        , unitThroughSetup = case elabSetupScriptStyle elab of
            SetupCustomExplicitDeps -> True
            SetupNonCustomInternalLib -> False
        , unitCabalVersion = elabSetupScriptCliVersion elab
        , unitProfile = profile
        , unitLibraries = elabLibDependencies elab
        , unitTools = elabExeDependencies elab
        , unitSetupLibraries = elabSetupDependencies elab
        , unitNeighbours = nodeNeighbors elab
        , unitTargets =
            Unit.Targets
                { Unit.buildTargets = map component (elabBuildTargets elab)
                , Unit.testTargets = map component (elabTestTargets elab)
                , Unit.benchTargets = map component (elabBenchTargets elab)
                }
        , unitRegisters = elabRequiresRegistration elab
        }
  where
    cfg = elabConfiguration elab
    model = configuredPackage (cfgConfigured cfg)

    profile =
        Profile
            { profileBuildOptions = cfgBuildOptions cfg
            , profileDumpBuildInfo = cfgDumpBuildInfo cfg
            , profileProgramPaths = cfgProgramPaths cfg
            , profileProgramArgs = cfgProgramArgs cfg
            , profileProgramPathExtra = cfgProgramPathExtra cfg
            , profileConfigureArgs = cfgConfigureScriptArgs cfg
            , profileExtraLibDirs = cfgExtraLibDirs cfg
            , profileExtraLibDirsStatic = cfgExtraLibDirsStatic cfg
            , profileExtraFrameworkDirs = cfgExtraFrameworkDirs cfg
            , profileExtraIncludeDirs = cfgExtraIncludeDirs cfg
            , profileProgPrefix = cfgProgPrefix cfg
            , profileProgSuffix = cfgProgSuffix cfg
            , profileTests =
                TestSettings
                    { testsMachineLog = cfgTestMachineLog cfg
                    , testsHumanLog = cfgTestHumanLog cfg
                    , testsShowDetails = cfgTestShowDetails cfg
                    , testsKeepTix = cfgTestKeepTix cfg
                    , testsWrapper = cfgTestWrapper cfg
                    , testsFailWhenNone = cfgTestFailWhenNoTestSuites cfg
                    , testsOptions = cfgTestTestOptions cfg
                    }
            }

    -- A plan node that is a component always names it: the Setup
    -- component of a package is no node (the planner's
    -- @setupComponent@).
    scope = case elabPkgOrComp elab of
        ElabComponent comp -> case compComponentName comp of
            Just cname -> OneComponent cname
            Nothing -> error ("plannedUnit: the unit " ++ show (elabUnitId elab) ++ " is a Setup component")
        ElabPackage pkg ->
            WholePackage
                Parts
                    { partLibraries = pkgLibDependencies pkg
                    , partTools = pkgExeDependencies pkg
                    , partStanzas = elabStanzasEnabled elab
                    , partSelfLibrary = pkgDependsOnSelfLib pkg
                    }

    -- latti's target syntax names whole components only
    -- ("Latti.Targets").
    component (ComponentTarget cname _) = cname
