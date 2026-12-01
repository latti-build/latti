{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The solver's plan, built from a resolution: from @latti.lock@, or from
-- what "Latti.Solve" decided.
--
-- The lock is authoritative (@DESIGN.md@ §5): when a project has one, the
-- planner does not run the solver. It takes the packages the lock names,
-- with the flags the lock gives them, and works out the edges between them
-- from their @.cabal@ files. The solver's answer is the same kind of thing,
-- a version and automatic flags per package and the namespaces each is in,
-- and its plan is built the same way, so the two paths cannot disagree.
-- The result is a 'SolverInstallPlan', so everything downstream
-- (elaboration, unit ids, the build) is unchanged.
--
-- The lock records no edges (@DESIGN.md@ §5); each edge is recovered as
-- follows:
--
-- * Each package's model is configured with its flags, for this compiler
--   and platform ("Latti.PackageDescription"); a component's dependencies
--   count only if it is buildable and enabled. Test suites and benchmarks are enabled for the
--   workspace packages at a path and for no others (§6).
-- * A resolution has a package's automatic flags. Its manual flags are
--   not a resolution's to choose: each is at its default unless a
--   constraint of the project sets it ('manualFlags'), so they are read
--   from the project every time a plan is made.
-- * Every package is reached in a namespace (§5): the workspace
--   packages in the main plan; a package's library dependencies in the
--   package's own namespace; its setup dependencies in the namespace of its
--   setup dependencies, and its build tools in the namespace of its tools
--   ("Latti.Namespace"). An edge goes to the version of that name the
--   resolution has in that namespace (§5).
-- * A library or setup dependency the resolution has no package for, in
--   that namespace, goes to a package installed with the compiler. Build
--   tools are always built, so only the resolution can provide one.
--   Dependencies of a package on itself are internal and are not edges.
-- * Packages installed with the compiler come in with their own
--   dependencies, from the package database.
--
-- Only what the project's packages reach is planned; an entry nothing
-- reaches is left out, and the lock written back after planning loses it.
-- Anything the resolution cannot answer (a dependency with no package, a
-- flag it has no value for) means it does not fit the project ('Misfit'),
-- and so does a constraint of the project that a package of the plan made
-- from a lock does not meet: a locked one ('unmetConstraints'), or one
-- installed with the compiler ('unmetByInstalled'). An index that
-- disagrees with a pin means the lock or the index is wrong
-- ('PinMismatch').
--
-- The finished plan goes through the same check as a solver result
-- ('validateSolverResult'), so a plan built here meets the same
-- invariants as one the solver's resolution gave.
module Latti.LockedPlan (
    LockProblem (..),
    Resolution (..),
    Choice (..),
    planFromLock,
    planFromResolution,
    resolutionFromLock,
    unmetConstraints,
    unmetByInstalled,
    manualFlags,
    checkPin,
    canonicalOrder,
) where

import Control.Monad (unless)
import Data.Binary (Binary)
import GHC.Generics (Generic)
import Data.Foldable (toList)
import Data.List (nub, sort, sortBy)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Set (Set)
import qualified Data.Set as Set

import qualified Data.ByteString.Lazy as LBS

import Distribution.Compiler (CompilerInfo (..))
import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.Package (Package (..), UnitId, packageName)
import Distribution.Pretty (prettyShow)
import qualified Distribution.Simple.PackageIndex as SI
import Distribution.System (Platform)
import Distribution.Types.Component (componentBuildInfo, componentBuildable, componentName)
import Distribution.Types.ComponentRequestedSpec (componentEnabled)
import Distribution.Types.Dependency (Dependency (..))
import Distribution.Types.ExeDependency (ExeDependency (..))
import Distribution.Types.Flag (
    FlagAssignment,
    FlagName,
    lookupFlagAssignment,
    mkFlagAssignment,
    showFlagAssignment,
    unFlagAssignment,
 )
import Distribution.Types.LibraryName (LibraryName)
import Distribution.Types.BuildInfo (BuildInfo (..))
import Distribution.Types.PackageDescription (PackageDescription (..), pkgComponents)
import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Types.PackageName (PackageName)
import Distribution.Types.SetupBuildInfo (SetupBuildInfo (..))
import Distribution.Types.Version (Version)
import Distribution.Types.VersionRange (VersionRange, withinRange)

import Distribution.Client.Dependency (
    foldProgress,
    validateSolverResult,
 )
import Distribution.Client.SolverInstallPlan (SolverInstallPlan (..))
import qualified Distribution.Client.SolverInstallPlan as SolverInstallPlan
import qualified Distribution.Utils.Graph as Graph
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.PackageSpecifier (PackageSpecifier (..))
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.Solver.Types.InstSolverPackage (InstSolverPackage (..))
import Distribution.Solver.Types.LabeledPackageConstraint (LabeledPackageConstraint (..))
import Distribution.Solver.Types.OptionalStanza (
    OptionalStanza (..),
    enableStanzas,
    optStanzaSetFromList,
 )
import Distribution.Solver.Types.PackageConstraint (PackageConstraint (..), PackageProperty (..), scopeToPackageName)
import qualified Distribution.Solver.Types.PackageIndex as CI
import Distribution.Solver.Types.ResolverPackage (ResolverPackage (..))
import Distribution.Solver.Types.SolverId (SolverId (..))
import Distribution.Solver.Types.SolverPackage (SolverPackage (..))
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))

import Latti.Component (renderComponent)
import Latti.Lock
import Latti.Locking (lockFileName)
import Latti.Namespace (Namespace (..), Namespaces, renderNamespace, setupNamespace, toolsNamespace)
import qualified Latti.Package as Model
import Latti.Package.Solver (cabalFlagName)
import Latti.PackageDescription (configuredDescription)

-- | Why a resolution does not give a plan.
data LockProblem
    = -- | The project asks for something the resolution does not answer:
      -- another dependency, another bound, another compiler. Solving
      -- around the lock can fix it.
      Misfit String
    | -- | The index disagrees with a pin: the lock or the index is wrong,
      -- and solving would only hide it.
      PinMismatch String
    deriving (Eq, Show, Generic, Binary)

-- | What a resolution decided for one package: its automatic flags and the
-- namespaces it is in.
data Choice = Choice
    { choiceFlags :: FlagAssignment
    , choiceFor :: Set Namespace
    }
    deriving (Eq, Show, Generic, Binary)

-- | A resolution: the packages from a source other than the project, by
-- name and version, and the project's own packages, by name, since their
-- versions come from their @.cabal@ files and editing one does not unlock
-- it.
data Resolution = Resolution
    { resPackages :: Map.Map PackageIdentifier Choice
    , resLocals :: Map.Map PackageName Choice
    }
    deriving (Eq, Show, Generic, Binary)

-- | The resolution a lock records. A workspace package at a path listed
-- more than once is left out, so that its flags are reported missing.
resolutionFromLock :: Lock -> Resolution
resolutionFromLock lock =
    Resolution
        { resPackages =
            Map.fromList
                [ (pid, choice lp)
                | (pid, lp) <- Map.toList (lockPackages lock)
                , not (isPath (lpSource lp))
                ]
        , resLocals =
            Map.mapMaybe single $
                Map.fromListWith
                    (++)
                    [ (pkgName pid, [choice lp])
                    | (pid, lp) <- Map.toList (lockPackages lock)
                    , isPath (lpSource lp)
                    ]
        }
  where
    choice lp = Choice (lpFlags lp) (lpFor lp)
    isPath (SourcePath _) = True
    isPath _ = False
    single [c] = Just c
    single _ = Nothing

-- | Build the plan a lock describes.
--
-- The source index is the one the solver would have been given: the index at
-- the lock's index state, with the workspace packages at a path added and
-- bounds relaxed as the project asks. The roots are the project's
-- packages, and the constraints the ones the solver would have been
-- given. Each problem is one line.
planFromLock ::
    Platform ->
    CompilerInfo ->
    SI.InstalledPackageIndex ->
    CI.PackageIndex (SourcePackage PackageLocation) ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    [LabeledPackageConstraint] ->
    Lock ->
    Either [LockProblem] (SolverInstallPlan, Namespaces)
planFromLock platform cinfo installed sources roots constraints lock = do
    unless (compilerInfoId cinfo == lockCompiler lock) . Left . map Misfit $
        [ lockFileName
            ++ " is for "
            ++ prettyShow (lockCompiler lock)
            ++ ", and the compiler is "
            ++ prettyShow (compilerInfoId cinfo)
        ]
    unless (platform `elem` lockPlatforms lock) . Left . map Misfit $
        [ lockFileName
            ++ " covers "
            ++ unwords (map prettyShow (lockPlatforms lock))
            ++ ", not "
            ++ prettyShow platform
        ]
    -- The constraints the lock does not meet and what the plan lacks are
    -- reported together: one run of the solver answers both. The packages
    -- the plan takes installed are known once there is a plan, and are
    -- checked then.
    let unmet = unmetConstraints constraints [packageId p | SpecificSourcePackage p <- roots] lock
    case planFromResolution platform cinfo installed sources roots constraints (checkPin lock) (resolutionFromLock lock) of
        Left problems -> Left (map Misfit unmet ++ problems)
        Right planned@(plan, reached) -> case unmet ++ unmetByInstalled constraints (installedInMain plan reached) of
            [] -> Right planned
            lines' -> Left (map Misfit lines')

-- | The constraints of the project that a lock does not meet, one line
-- each (@DESIGN.md@ §5).
--
-- A constraint is read as the solver reads it ("Latti.Solve"): it names a
-- package, its scope is not read, and it applies to the main plan. So it
-- is checked against the package of that name the lock has in the main
-- plan, or against the workspace package at a path of that name, whose
-- version is the one given here, from its @.cabal@ file, and whose flags
-- are the lock's.
--
-- A lock records the packages built from source and their automatic
-- flags, so that is what can fail to meet a constraint: a version outside
-- the range, an automatic flag with the other value, or being built from
-- source at all when the constraint asks for an installed package. A
-- constraint on a manual flag is no mismatch: the lock has no value for
-- the flag, and the plan takes it from the constraint ('manualFlags').
-- One on a flag the package does not declare is not checked here. A
-- package the plan takes installed has no lock entry, and is checked once
-- the plan is made ('unmetByInstalled').
unmetConstraints :: [LabeledPackageConstraint] -> [PackageIdentifier] -> Lock -> [String]
unmetConstraints constraints workspace lock =
    nub
        [ line
        | LabeledPackageConstraint (PackageConstraint scope prop) _ <- constraints
        , let name = scopeToPackageName scope
        , (pid, flags) <- Map.findWithDefault [] name inMain
        , line <- unmet name prop pid flags
        ]
  where
    -- What the main plan has for a name: the workspace package at a path,
    -- which shadows the index, or else the lock's entries.
    inMain :: Map.Map PackageName [(PackageIdentifier, FlagAssignment)]
    inMain =
        Map.union
            ( Map.fromList
                [ (pkgName pid, [(pid, maybe mempty choiceFlags (Map.lookup (pkgName pid) (resLocals resolution)))])
                | pid <- workspace
                ]
            )
            ( Map.fromListWith
                (flip (++))
                [ (pkgName pid, [(pid, choiceFlags c)])
                | (pid, c) <- Map.toList (resPackages resolution)
                , MainPlan `Set.member` choiceFor c
                ]
            )
    resolution = resolutionFromLock lock

    unmet name prop pid flags = case prop of
        PackagePropertyVersion range
            | pkgVersion pid `withinRange` range -> []
            | otherwise -> [constrains name (prettyShow range) ++ mainHas pid]
        PackagePropertyFlags asked ->
            [ constrains name (showFlagAssignment (mkFlagAssignment [(f, b)]))
                ++ prettyShow pid
                ++ " is locked with "
                ++ showFlagAssignment (mkFlagAssignment [(f, locked)])
            | (f, b) <- unFlagAssignment asked
            , Just locked <- [lookupFlagAssignment f flags]
            , locked /= b
            ]
        PackagePropertyInstalled -> [fromSource name pid]
        PackagePropertyInstalledSpecificUnitId _ -> [fromSource name pid]
        PackagePropertySource -> []
        PackagePropertyStanzas _ -> []

    fromSource name pid = constrains name "installed" ++ mainHas pid ++ " from source"

-- | The constraints of the project that a package the main plan takes
-- installed with the compiler does not meet, one line each (@DESIGN.md@
-- §5), given those packages.
--
-- A constraint is read as the solver reads it, as 'unmetConstraints' does
-- for the lock's packages. To the solver a range on a name limits the
-- installed package as it does a release, and @source@ rules the
-- installed package out; so an installed package fails to meet a
-- constraint by a version outside the range, or by being installed at
-- all. It has no flags to compare.
unmetByInstalled :: [LabeledPackageConstraint] -> [PackageIdentifier] -> [String]
unmetByInstalled constraints installedIds =
    nub
        [ line
        | LabeledPackageConstraint (PackageConstraint scope prop) _ <- constraints
        , let name = scopeToPackageName scope
        , pid <- installedIds
        , pkgName pid == name
        , line <- unmet name prop pid
        ]
  where
    unmet name prop pid = case prop of
        PackagePropertyVersion range
            | pkgVersion pid `withinRange` range -> []
            | otherwise -> [constrains name (prettyShow range) ++ mainHas pid ++ installedWithCompiler]
        PackagePropertySource -> [constrains name "source" ++ mainHas pid ++ installedWithCompiler]
        PackagePropertyInstalled -> []
        PackagePropertyInstalledSpecificUnitId _ -> []
        PackagePropertyFlags _ -> []
        PackagePropertyStanzas _ -> []
    installedWithCompiler = ", installed with the compiler"

-- | How a line about a constraint starts, and how it names what the main
-- plan has.
constrains :: PackageName -> String -> String
constrains name what = "the project constrains " ++ prettyShow name ++ " " ++ what ++ ", and "

mainHas :: PackageIdentifier -> String
mainHas pid = renderNamespace MainPlan ++ " has " ++ prettyShow pid

-- | The packages installed with the compiler that the main plan uses, by
-- name and version, sorted: those a package of the main plan depends on,
-- and those they depend on in turn. What a package's Setup depends on is
-- in the Setup's namespace, and a tool is always built.
installedInMain :: SolverInstallPlan -> Namespaces -> [PackageIdentifier]
installedInMain plan reached =
    Set.toList (Set.fromList [IPI.sourcePackageId (instSolverPkgIPI p) | p <- Map.elems (go Map.empty direct)])
  where
    packages = SolverInstallPlan.toList plan
    units = Map.fromList [(IPI.installedUnitId (instSolverPkgIPI p), p) | PreExisting p <- packages]
    direct =
        [ uid
        | Configured p <- packages
        , MainPlan `Set.member` Map.findWithDefault Set.empty (packageId (solverPkgSource p)) reached
        , PreExistingId _ uid <- CD.nonSetupDeps (solverPkgLibDeps p)
        ]
    go seen [] = seen
    go seen (uid : rest) = case Map.lookup uid units of
        Just p
            | Map.notMember uid seen ->
                go (Map.insert uid p seen) ([d | PreExistingId _ d <- concatMap snd (CD.toList (instSolverPkgLibDeps p))] ++ rest)
        _ -> go seen rest

-- | The manual flags of a package, as the project sets them: each one the
-- package declares, at the value the constraints give it, or at its
-- default when none names it. A flag constrained both ways has no value,
-- which is a line saying so.
--
-- The constraints are the ones that apply to the package: a constraint is
-- for the main plan (@DESIGN.md@ §5), so they are the project's for the
-- package of that name the main plan has, and none for another version of
-- it that only a Setup or a tool reaches. The solver reads a release with
-- the same values ("Latti.Solve"), so the dependencies it resolved are
-- the ones the plan finds.
manualFlags :: [LabeledPackageConstraint] -> PackageIdentifier -> Model.Package -> Either String [(FlagName, Bool)]
manualFlags constraints pid model =
    traverse
        ( \f ->
            let name = cabalFlagName (Model.flagName f)
             in case nub [b | (n, b) <- asked, n == name] of
                    [] -> Right (name, Model.flagDefault f)
                    [b] -> Right (name, b)
                    _ ->
                        Left $
                            "the project constrains "
                                ++ prettyShow (pkgName pid)
                                ++ " "
                                ++ showFlagAssignment (mkFlagAssignment [(name, True)])
                                ++ " and "
                                ++ showFlagAssignment (mkFlagAssignment [(name, False)])
                                ++ ", and "
                                ++ prettyShow pid
                                ++ " has one value for a manual flag"
        )
        [f | f <- Model.packageFlags model, Model.flagManual f]
  where
    asked =
        [ fb
        | LabeledPackageConstraint (PackageConstraint scope (PackagePropertyFlags flags)) _ <- constraints
        , scopeToPackageName scope == pkgName pid
        , fb <- unFlagAssignment flags
        ]

-- | Build the plan of a resolution. The constraints are the project's,
-- read for the manual flags of the main plan's packages ('manualFlags');
-- what else they ask is the resolution's to have met. Each source package
-- is first given to the pin check, which is 'checkPin' for a lock.
planFromResolution ::
    Platform ->
    CompilerInfo ->
    SI.InstalledPackageIndex ->
    CI.PackageIndex (SourcePackage PackageLocation) ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    [LabeledPackageConstraint] ->
    (SourcePackage PackageLocation -> Either String ()) ->
    Resolution ->
    Either [LockProblem] (SolverInstallPlan, Namespaces)
planFromResolution platform cinfo installed sources roots constraints pinCheck resolution = do
    rootIds <- either (Left . map Misfit) Right (collect (map root roots))
    let (planned, reached, errs) = closure rootIds
    unless (null errs) (Left (nub errs))
    let packages = [Configured p | p <- Map.elems (fst planned)] ++ [PreExisting p | p <- Map.elems (snd planned)]
    plan <-
        foldProgress
            (\_ rest -> rest)
            (Left . map Misfit . lines)
            Right
            (validateSolverResult platform cinfo packages)
    pure (canonicalOrder plan, reached)
  where
    -- The workspace packages at a path, by name. Their versions come
    -- from their .cabal files, not from the resolution.
    locals :: Map.Map PackageName (SourcePackage PackageLocation)
    locals = Map.fromList [(packageName p, p) | SpecificSourcePackage p <- roots]

    -- Every version each namespace has for a name: the resolution's, with
    -- workspace packages at a path at their current version.
    available :: Map.Map Namespace (Map.Map PackageName [Version])
    available =
        Map.unionsWith
            (Map.unionWith (++))
            ( [ Map.singleton ns (Map.singleton (pkgName pid) [pkgVersion pid])
              | (pid, c) <- Map.toList (resPackages resolution)
              , ns <- Set.toList (choiceFor c)
              ]
                ++ [ Map.singleton ns (Map.singleton name [pkgVersion (packageId p)])
                   | (name, p) <- Map.toList locals
                   , ns <- Set.toList (maybe (Set.singleton MainPlan) choiceFor (Map.lookup name (resLocals resolution)))
                   ]
            )

    versionsIn :: Namespace -> PackageName -> Maybe [Version]
    versionsIn ns name = Map.lookup name =<< Map.lookup ns available

    root :: PackageSpecifier (SourcePackage PackageLocation) -> Either String PackageIdentifier
    root (SpecificSourcePackage p) = Right (packageId p)
    root (NamedPackage name _) = case fromMaybe [] (versionsIn MainPlan name) of
        [v] -> Right (PackageIdentifier name v)
        [] -> Left ("hackage:" ++ prettyShow name ++ " is a project package, and the resolution does not have it")
        vs -> Left ("hackage:" ++ prettyShow name ++ " is in the resolution at several versions: " ++ unwords (map prettyShow vs))

    -- Walk from the roots. The state is the planned packages, the installed
    -- ones, the namespaces each planned package was reached in, and the
    -- errors found on the way; a package that cannot be planned is
    -- reported and not followed. A package reached in a second namespace
    -- is configured again there, and must come out the same.
    closure ::
        [PackageIdentifier] ->
        ( ( Map.Map PackageIdentifier (SolverPackage PackageLocation)
          , Map.Map UnitId InstSolverPackage
          )
        , Namespaces
        , [LockProblem]
        )
    closure = go (Map.empty, Map.empty) Map.empty [] . map (\pid -> (PlannedId pid, MainPlan))
      where
        go st reached errs [] = (st, reached, reverse errs)
        go st@(planned, inst) reached errs ((sid, ns) : rest) = case sid of
            PlannedId pid
                | Set.member ns (Map.findWithDefault Set.empty pid reached) -> go st reached errs rest
                | otherwise -> case configure pid ns of
                    Left err -> go st reached (err : errs) rest
                    Right (spkg, deps, depErrs)
                        | Just earlier <- Map.lookup pid planned
                        , earlier /= spkg ->
                            go st reached (Misfit (twice pid ns) : errs) rest
                        | otherwise ->
                            go
                                (Map.insert pid spkg planned, inst)
                                (Map.insertWith Set.union pid (Set.singleton ns) reached)
                                (reverse (map Misfit depErrs) ++ errs)
                                (deps ++ rest)
            PreExistingId _ uid
                | Map.member uid inst -> go st reached errs rest
                | otherwise -> case SI.lookupUnitId installed uid of
                    Nothing -> go st reached (Misfit ("the installed unit " ++ prettyShow uid ++ " is missing") : errs) rest
                    Just ipi ->
                        let deps = mapMaybe installedId (IPI.depends ipi)
                            ipkg =
                                InstSolverPackage
                                    { instSolverPkgIPI = ipi
                                    , instSolverPkgLibDeps = CD.fromList [(CD.ComponentLib, deps) | not (null deps)]
                                    , instSolverPkgExeDeps = mempty
                                    }
                         in go (planned, Map.insert uid ipkg inst) reached errs ([(d, ns) | d <- deps] ++ rest)

        twice pid ns =
            prettyShow pid
                ++ " gets other dependencies in "
                ++ renderNamespace ns
                ++ " than elsewhere in the plan, and one package can be configured only once"

    installedId :: UnitId -> Maybe SolverId
    installedId uid = (\ipi -> PreExistingId (packageId ipi) uid) <$> SI.lookupUnitId installed uid

    -- One planned package, reached in a namespace: its source, flags,
    -- stanzas, and its edges with the namespace each leads into. Errors in
    -- individual dependencies are returned alongside, so that one pass
    -- reports every dependency the resolution cannot answer.
    configure ::
        PackageIdentifier ->
        Namespace ->
        Either LockProblem (SolverPackage PackageLocation, [(SolverId, Namespace)], [String])
    configure pid ns = do
        let local = Map.lookup (pkgName pid) locals
        -- Local packages too are taken from the source index, not from the
        -- roots: the index holds the models the solver would see, with
        -- bounds relaxed as the project asks.
        srcpkg <- maybe (Left (Misfit (prettyShow pid ++ " is in the resolution but not in the package index at its index state"))) Right $
            CI.lookupPackageId sources pid
        let choice = case local of
                Just _ -> Map.lookup (pkgName pid) (resLocals resolution)
                Nothing -> Map.lookup pid (resPackages resolution)
        either (Left . PinMismatch) Right (pinCheck srcpkg)
        either (Left . Misfit) Right $ configureWith pid ns srcpkg (srcpkgModel srcpkg) local choice

    configureWith ::
        PackageIdentifier ->
        Namespace ->
        SourcePackage PackageLocation ->
        Model.Package ->
        Maybe (SourcePackage PackageLocation) ->
        Maybe Choice ->
        Either String (SolverPackage PackageLocation, [(SolverId, Namespace)], [String])
    configureWith pid ns srcpkg model local choice = do
        flags <- flagAssignment pid model choice
        let stanzas = case local of
                Just _ ->
                    optStanzaSetFromList $
                        [TestStanzas | not (null (Model.packageTestSuites model))]
                            ++ [BenchStanzas | not (null (Model.packageBenchmarks model))]
                Nothing -> mempty
        pd <-
            either (\e -> Left ("cannot configure " ++ prettyShow pid ++ " with the flags in the resolution:\n" ++ e)) Right $
                configuredDescription platform (compilerInfoId cinfo) flags model
        let self = pkgName pid
            setupNs = setupNamespace pd
            toolsNs = toolsNamespace pd (enableStanzas stanzas)
            components =
                [ c
                | c <- pkgComponents pd
                , componentBuildable c
                , componentEnabled (enableStanzas stanzas) c
                ]
            libEdges =
                [ (CD.componentNameToComponent (componentName c), tagged ns (libraryDep ns (depender c) dep))
                | c <- components
                , dep@(Dependency name _ _) <- targetBuildDepends (componentBuildInfo c)
                , name /= self
                ]
                    ++ [ (CD.ComponentSetup, tagged sns (setupDep sns (prettyShow pid) dep))
                       | Just sbi <- [setupBuildInfo pd]
                       , Just sns <- [setupNs]
                       , dep@(Dependency name _ _) <- setupDepends sbi
                       , name /= self
                       ]
            exeEdges =
                [ (CD.componentNameToComponent (componentName c), tagged tns (exeDep tns (depender c) dep))
                | Just tns <- [toolsNs]
                , c <- components
                , dep@(ExeDependency name _ _) <- buildToolDepends (componentBuildInfo c)
                , name /= self
                ]
            depErrs = [e | (_, Left e) <- libEdges ++ exeEdges]
            libDeps = componentDeps [(comp, map fst ids) | (comp, Right ids) <- libEdges]
            exeDeps = componentDeps [(comp, map fst ids) | (comp, Right ids) <- exeEdges]
            spkg =
                SolverPackage
                    { solverPkgSource = srcpkg
                    , solverPkgFlags = flags
                    , solverPkgStanzas = stanzas
                    , solverPkgLibDeps = libDeps
                    , solverPkgExeDeps = exeDeps
                    }
        pure (spkg, nub (concat [ids | (_, Right ids) <- libEdges ++ exeEdges]), depErrs)
      where
        tagged n = fmap (map (\sid -> (sid, n)))
        -- Who needs a dependency, in a message. A workspace package's
        -- components all count (DESIGN.md §6), so the message names the
        -- one that asks, a test suite included, in the target syntax. A
        -- dependency's are its library and executables, and its version
        -- is what matters.
        depender c = case local of
            Just _ -> renderComponent (pkgName pid) (componentName c)
            Nothing -> prettyShow pid

    componentDeps :: [(CD.Component, [SolverId])] -> CD.ComponentDeps [SolverId]
    componentDeps edges =
        CD.fromList [(comp, nub ids) | (comp, ids) <- Map.toList (Map.fromListWith (flip (++)) edges), not (null ids)]

    -- Every flag the package declares: automatic flags from the
    -- resolution, manual flags from the project's constraints when the
    -- package is the main plan's, as a workspace package is, and at
    -- their defaults when it is not.
    flagAssignment :: PackageIdentifier -> Model.Package -> Maybe Choice -> Either String FlagAssignment
    flagAssignment pid model choice = do
        let chosen = maybe mempty choiceFlags choice
            declared = [(cabalFlagName (Model.flagName f), f) | f <- Model.packageFlags model]
            unknown = [n | (n, _) <- unFlagAssignment chosen, n `notElem` map fst declared]
            inMain = Map.member (pkgName pid) locals || maybe False (Set.member MainPlan . choiceFor) choice
        unless (null unknown) . Left $
            prettyShow pid ++ ": the resolution sets flags the package does not declare: " ++ unwords (map prettyShow unknown)
        manual <- manualFlags (if inMain then constraints else []) pid model
        mkFlagAssignment
            <$> traverse
                ( \(name, f) ->
                    if Model.flagManual f
                        then Right (name, fromMaybe (Model.flagDefault f) (lookup name manual))
                        else case lookupFlagAssignment name chosen of
                            Just v -> Right (name, v)
                            Nothing ->
                                Left (prettyShow pid ++ ": the resolution has no value for the automatic flag " ++ prettyShow name)
                )
                declared

    -- A library dependency, in the namespace of its depender: the version
    -- the namespace has; failing that, a package installed with the
    -- compiler.
    libraryDep :: Namespace -> String -> Dependency -> Either String [SolverId]
    libraryDep ns from dep@(Dependency name range libs) =
        case versionsIn ns name of
            Nothing -> installedDep from dep name range (toList libs)
            Just vs -> case filter (`withinRange` range) vs of
                [v] -> Right [PlannedId (PackageIdentifier name v)]
                [] -> Left (from ++ " needs " ++ prettyShow dep ++ ", and " ++ renderNamespace ns ++ " has " ++ unwords [prettyShow (PackageIdentifier name v) | v <- vs])
                _ -> Left (from ++ " needs " ++ prettyShow dep ++ ", which several versions in " ++ renderNamespace ns ++ " satisfy: " ++ unwords (map prettyShow vs))

    -- A setup dependency, in the namespace of the package's setup
    -- dependencies. When the compiler's installed packages satisfy every
    -- one of them, that namespace is not solved and has no packages, and
    -- each goes to an installed package.
    setupDep :: Namespace -> String -> Dependency -> Either String [SolverId]
    setupDep = libraryDep

    installedDep :: String -> Dependency -> PackageName -> VersionRange -> [LibraryName] -> Either String [SolverId]
    installedDep from dep name range libs =
        case sortBy (\a b -> compare (fst b) (fst a)) [(v, ipis) | (v, ipis) <- SI.lookupPackageName installed name, v `withinRange` range] of
            (_, ipis) : _ ->
                traverse
                    ( \lib -> case [ipi | ipi <- ipis, IPI.sourceLibName ipi == lib] of
                        ipi : _ -> Right (PreExistingId (packageId ipi) (IPI.installedUnitId ipi))
                        [] -> Left (from ++ " needs " ++ prettyShow dep ++ ", and the installed " ++ prettyShow name ++ " lacks that library")
                    )
                    libs
            [] -> Left (from ++ " needs " ++ prettyShow dep ++ ", which is neither in the resolution nor installed with the compiler")

    -- An executable dependency, in the namespace of the package's tools:
    -- tools are always built, so only the resolution can provide one.
    exeDep :: Namespace -> String -> ExeDependency -> Either String [SolverId]
    exeDep ns from dep@(ExeDependency name _ range) =
        case filter (`withinRange` range) (fromMaybe [] (versionsIn ns name)) of
            [v] -> Right [PlannedId (PackageIdentifier name v)]
            [] -> Left (from ++ " needs the tool " ++ prettyShow dep ++ ", which the resolution does not provide in " ++ renderNamespace ns)
            vs -> Left (from ++ " needs the tool " ++ prettyShow dep ++ ", which several versions in " ++ renderNamespace ns ++ " satisfy: " ++ unwords (map prettyShow vs))

    collect :: [Either String a] -> Either [String] [a]
    collect xs = case [e | Left e <- xs] of
        [] -> Right [x | Right x <- xs]
        errs -> Left errs

-- | The index must still have what the lock pinned: the same revision,
-- with the same bytes. A package the lock does not name, and a workspace
-- package at a path, has nothing to check. Nor has one the lock names at
-- a path: it was a workspace package at a path and has left the project, the solver took the same version
-- from the index in its place, and the lock pinned nothing of it.
checkPin :: Lock -> SourcePackage PackageLocation -> Either String ()
checkPin lock srcpkg = case (srcpkgSource srcpkg, lpSource <$> Map.lookup (packageId srcpkg) (lockPackages lock)) of
    (LocalUnpackedPackage _, _) -> Right ()
    (RepoTarballPackage{}, Just (SourcePath _)) -> Right ()
    (RepoTarballPackage{}, Just (SourceHackage pin))
        | Model.packageRevision (srcpkgModel srcpkg) /= hpRevision pin ->
            Left $
                prettyShow (packageId srcpkg)
                    ++ ": "
                    ++ lockFileName
                    ++ " pins revision "
                    ++ show (hpRevision pin)
                    ++ ", and the index has revision "
                    ++ show (Model.packageRevision (srcpkgModel srcpkg))
        | fmap (sha256 . LBS.toStrict) (srcpkgDescrOverride srcpkg) /= Just (hpCabalHash pin) ->
            Left (prettyShow (packageId srcpkg) ++ ": the .cabal file in the index does not match the hash in " ++ lockFileName)
        | otherwise -> Right ()
    (RepoTarballPackage{}, Just _) ->
        Left (prettyShow (packageId srcpkg) ++ " comes from Hackage, and " ++ lockFileName ++ " says otherwise")
    _ -> Right ()

-- | Sort every dependency list of a plan. The solver lists a package's
-- dependencies in an order that comes from its search, which a plan built
-- from a lock cannot reproduce; the order matters, because the configure
-- arguments of a package built through @Setup@ follow it, and a different
-- order reads as a changed configuration. Both paths are put in this order,
-- so the same lock gives the same plan whether it was just solved or read.
canonicalOrder :: SolverInstallPlan -> SolverInstallPlan
canonicalOrder plan =
    plan{planIndex = Graph.fromDistinctList (map canonical (SolverInstallPlan.toList plan))}
  where
    canonical (Configured spkg) =
        Configured
            spkg
                { solverPkgLibDeps = fmap sort (solverPkgLibDeps spkg)
                , solverPkgExeDeps = fmap sort (solverPkgExeDeps spkg)
                }
    canonical (PreExisting ipkg) =
        PreExisting
            ipkg
                { instSolverPkgLibDeps = fmap sort (instSolverPkgLibDeps ipkg)
                , instSolverPkgExeDeps = fmap sort (instSolverPkgExeDeps ipkg)
                }
