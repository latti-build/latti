{-# LANGUAGE NamedFieldPuns #-}

-- | The solver's plan, built from @latti.lock@ without solving.
--
-- The lock is authoritative (@DESIGN.md@ §5): when a project has one, the
-- planner does not run the solver. It takes the packages the lock names,
-- with the flags the lock gives them, and works out the edges between them
-- from their @.cabal@ files, which is what the solver would have recorded.
-- The result is the same 'SolverInstallPlan' the solver produces, so
-- everything downstream (elaboration, unit ids, the build) is unchanged.
--
-- The lock records no edges (@DESIGN.md@ §5); each edge is recovered the way
-- the solver forms it:
--
-- * Each package's description is finalised with its flags, for this
--   compiler and platform; a component's dependencies count only if it is
--   buildable and enabled. Test suites and benchmarks are enabled for local
--   packages and for no others (§6).
-- * A library dependency goes to the locked version of that name that
--   satisfies it, and failing that to a package installed with the
--   compiler. Executable dependencies (@build-tool-depends@, and the legacy
--   @build-tools@ that cabal knows how to translate) go to locked packages
--   only. Dependencies of a package on itself are internal and are not
--   edges.
-- * Packages installed with the compiler come in with their own
--   dependencies, from the package database.
--
-- Only what the project's packages reach is planned; a lock entry nothing
-- reaches is left out, and the lock written back after planning loses it.
-- Anything the lock cannot answer (a dependency with no locked or installed
-- package, a flag it has no value for) means the lock does not fit the
-- project ('Misfit'); an index that disagrees with a pin means the lock or
-- the index is wrong ('PinMismatch').
--
-- The finished plan goes through the same check as a solver result
-- ('validateSolverResult'), so a plan built from a lock meets the same
-- invariants as one the solver built.
--
-- A lock that does not fit is solved around ('resolveAroundLock'), as cargo
-- and uv do: the solver decides what the lock cannot, and every locked
-- package it does not have to move stays where it is.
module Latti.LockedPlan (
    LockProblem (..),
    planFromLock,
    resolveAroundLock,
    canonicalOrder,
) where

import Control.Monad (unless)
import Data.Foldable (toList)
import Data.List (nub, sort, sortBy)
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe)
import qualified Data.Set as Set

import qualified Data.ByteString.Lazy as LBS

import Distribution.Compiler (CompilerInfo (..))
import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.Package (Package (..), UnitId, packageName)
import Distribution.PackageDescription.Configuration (finalizePD)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.BuildToolDepends (getAllToolDependencies)
import qualified Distribution.Simple.PackageIndex as SI
import Distribution.System (Platform)
import Distribution.Types.Component (componentBuildInfo, componentBuildable, componentName)
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.ComponentRequestedSpec (componentEnabled)
import Distribution.Types.Dependency (Dependency (..))
import Distribution.Types.DependencySatisfaction (DependencySatisfaction (Satisfied))
import Distribution.Types.ExeDependency (ExeDependency (..))
import Distribution.Types.Flag (
    FlagAssignment,
    PackageFlag (..),
    lookupFlagAssignment,
    mkFlagAssignment,
    unFlagAssignment,
 )
import Distribution.Types.GenericPackageDescription (GenericPackageDescription (..))
import Distribution.Types.LibraryName (LibraryName)
import Distribution.Types.BuildInfo (BuildInfo (..))
import Distribution.Types.PackageDescription (PackageDescription (..), pkgComponents)
import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Types.PackageName (PackageName)
import Distribution.Types.SetupBuildInfo (SetupBuildInfo (..))
import Distribution.Types.Version (Version)
import Distribution.Types.VersionRange (VersionRange, thisVersion, unionVersionRanges, withinRange)

import Distribution.Client.Dependency (
    DepResolverParams,
    PackageConstraint (..),
    PackagePreference (..),
    PackageProperty (..),
    Progress (..),
    ResolverFailure (..),
    addConstraints,
    addPreferences,
    foldProgress,
    resolveDependencies,
    validateSolverResult,
 )
import Distribution.Solver.Types.ConstraintSource (ConstraintSource (..))
import Distribution.Solver.Types.LabeledPackageConstraint (LabeledPackageConstraint (..))
import Distribution.Solver.Types.PackageConstraint (ConstraintScope (..))
import Distribution.Solver.Types.PkgConfigDb (PkgConfigDb)
import Distribution.Client.SolverInstallPlan (SolverInstallPlan (..))
import qualified Distribution.Client.SolverInstallPlan as SolverInstallPlan
import qualified Distribution.Utils.Graph as Graph
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.PackageSpecifier (PackageSpecifier (..))
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.Solver.Types.InstSolverPackage (InstSolverPackage (..))
import Distribution.Solver.Types.OptionalStanza (
    OptionalStanza (..),
    enableStanzas,
    optStanzaSetFromList,
 )
import qualified Distribution.Solver.Types.PackageIndex as CI
import Distribution.Solver.Types.ResolverPackage (ResolverPackage (..))
import Distribution.Solver.Types.Settings (IndependentGoals (..))
import Distribution.Solver.Types.SolverId (SolverId (..))
import Distribution.Solver.Types.SolverPackage (SolverPackage (..))
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))

import Latti.Lock
import Latti.Locking (cabalRevision, lockFileName)

-- | Why a lock does not give a plan.
data LockProblem
    = -- | The project asks for something the lock does not answer: another
      -- dependency, another bound, another compiler. Solving around the
      -- lock can fix it.
      Misfit String
    | -- | The index disagrees with a pin: the lock or the index is wrong,
      -- and solving would only hide it.
      PinMismatch String
    deriving (Eq, Show)

-- | Build the plan a lock describes.
--
-- The source index is the one the solver would have been given: the index at
-- the lock's index state, with the project's local packages added and the
-- implicit setup dependencies filled in. The roots are the project's
-- packages. Each problem is one line.
planFromLock ::
    Platform ->
    CompilerInfo ->
    SI.InstalledPackageIndex ->
    CI.PackageIndex (SourcePackage PackageLocation) ->
    [PackageSpecifier (SourcePackage PackageLocation)] ->
    Lock ->
    Either [LockProblem] SolverInstallPlan
planFromLock platform cinfo installed sources roots lock = do
    checkHeader
    rootIds <- either (Left . map Misfit) Right (collect (map root roots))
    let (planned, errs) = closure rootIds
    unless (null errs) (Left (nub errs))
    let packages = [Configured p | p <- Map.elems (fst planned)] ++ [PreExisting p | p <- Map.elems (snd planned)]
    canonicalOrder
        <$> foldProgress
            (\_ rest -> rest)
            (Left . map Misfit . lines)
            Right
            (validateSolverResult platform cinfo (IndependentGoals False) packages)
  where
    checkHeader = do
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

    -- The local packages, by name. Their versions come from their .cabal
    -- files, not from the lock: editing a local version does not unlock it.
    locals :: Map.Map PackageName (SourcePackage PackageLocation)
    locals = Map.fromList [(packageName p, p) | SpecificSourcePackage p <- roots]

    -- Every version the plan may use for a name: the locked ones, with
    -- local packages at their current version.
    available :: Map.Map PackageName [Version]
    available =
        Map.union
            (Map.map (\p -> [pkgVersion (packageId p)]) locals)
            ( Map.fromListWith
                (++)
                [(pkgName pid, [pkgVersion pid]) | pid <- Map.keys (lockPackages lock)]
            )

    root :: PackageSpecifier (SourcePackage PackageLocation) -> Either String PackageIdentifier
    root (SpecificSourcePackage p) = Right (packageId p)
    root (NamedPackage name _) = case Map.findWithDefault [] name available of
        [v] -> Right (PackageIdentifier name v)
        [] -> Left ("hackage:" ++ prettyShow name ++ " is a project package, and " ++ lockFileName ++ " does not have it")
        vs -> Left ("hackage:" ++ prettyShow name ++ " is in " ++ lockFileName ++ " at several versions: " ++ unwords (map prettyShow vs))

    -- Walk from the roots. The state is the planned packages, the installed
    -- ones, and the errors found on the way; a package that cannot be
    -- planned is reported and not followed.
    closure ::
        [PackageIdentifier] ->
        ( ( Map.Map PackageIdentifier (SolverPackage PackageLocation)
          , Map.Map UnitId InstSolverPackage
          )
        , [LockProblem]
        )
    closure = go (Map.empty, Map.empty) [] . map (\pid -> PlannedId pid)
      where
        go st errs [] = (st, reverse errs)
        go st@(planned, inst) errs (sid : rest) = case sid of
            PlannedId pid
                | Map.member pid planned -> go st errs rest
                | otherwise -> case configure pid of
                    Left err -> go st (err : errs) rest
                    Right (spkg, deps, depErrs) ->
                        go (Map.insert pid spkg planned, inst) (reverse (map Misfit depErrs) ++ errs) (deps ++ rest)
            PreExistingId _ uid
                | Map.member uid inst -> go st errs rest
                | otherwise -> case SI.lookupUnitId installed uid of
                    Nothing -> go st (Misfit ("the installed unit " ++ prettyShow uid ++ " is missing") : errs) rest
                    Just ipi ->
                        let deps = mapMaybe installedId (IPI.depends ipi)
                            ipkg =
                                InstSolverPackage
                                    { instSolverPkgIPI = ipi
                                    , instSolverPkgLibDeps = CD.fromList [(CD.ComponentLib, deps) | not (null deps)]
                                    , instSolverPkgExeDeps = mempty
                                    }
                         in go (planned, Map.insert uid ipkg inst) errs (deps ++ rest)

    installedId :: UnitId -> Maybe SolverId
    installedId uid = (\ipi -> PreExistingId (packageId ipi) uid) <$> SI.lookupUnitId installed uid

    -- One planned package: its source, flags, stanzas and edges. Errors in
    -- individual dependencies are returned alongside, so that one pass
    -- reports every dependency the lock cannot answer.
    configure ::
        PackageIdentifier ->
        Either LockProblem (SolverPackage PackageLocation, [SolverId], [String])
    configure pid = do
        let local = Map.lookup (pkgName pid) locals
        -- Local packages too are taken from the source index, not from the
        -- roots: the index holds the descriptions the solver would see, with
        -- the implicit setup dependencies filled in.
        srcpkg <- maybe (Left (Misfit (prettyShow pid ++ " is in " ++ lockFileName ++ " but not in the package index at its index state"))) Right $
            CI.lookupPackageId sources pid
        let gpd = srcpkgDescription srcpkg
            entry = case local of
                Just _ -> lookupLocal (pkgName pid)
                Nothing -> Map.lookup pid (lockPackages lock)
        either (Left . PinMismatch) Right (checkPin srcpkg entry)
        either (Left . Misfit) Right $ configureWith pid srcpkg gpd local entry

    configureWith ::
        PackageIdentifier ->
        SourcePackage PackageLocation ->
        GenericPackageDescription ->
        Maybe (SourcePackage PackageLocation) ->
        Maybe LockedPackage ->
        Either String (SolverPackage PackageLocation, [SolverId], [String])
    configureWith pid srcpkg gpd local entry = do
        flags <- flagAssignment pid gpd entry
        let stanzas = case local of
                Just _ ->
                    optStanzaSetFromList $
                        [TestStanzas | not (null (condTestSuites gpd))]
                            ++ [BenchStanzas | not (null (condBenchmarks gpd))]
                Nothing -> mempty
        (pd, _) <-
            either (const (Left ("cannot finalise " ++ prettyShow pid ++ " with the flags in " ++ lockFileName))) Right $
                finalizePD flags (enableStanzas stanzas) (const Satisfied) platform cinfo [] gpd
        let self = pkgName pid
            components =
                [ c
                | c <- pkgComponents pd
                , componentBuildable c
                , componentEnabled (enableStanzas stanzas) c
                ]
            libEdges =
                [ (CD.componentNameToComponent (componentName c), libraryDep pid dep)
                | c <- components
                , dep@(Dependency name _ _) <- targetBuildDepends (componentBuildInfo c)
                , name /= self
                ]
                    ++ [ (CD.ComponentSetup, setupDep pid dep others)
                       | Just sbi <- [setupBuildInfo (packageDescription gpd)]
                       , let setupDeps = [d | d@(Dependency name _ _) <- setupDepends sbi, name /= self]
                       , dep@(Dependency name _ _) <- setupDeps
                       , let others = [d | d@(Dependency n _ _) <- setupDeps, n /= name]
                       ]
            -- The solver desugars legacy build-tools against the
            -- unconfigured description, which lists no executables; so
            -- does this, to find the same tools.
            exeEdges =
                [ (CD.componentNameToComponent (componentName c), exeDep pid dep)
                | c <- components
                , dep@(ExeDependency name _ _) <- getAllToolDependencies (packageDescription gpd) (componentBuildInfo c)
                , name /= self
                ]
            depErrs = [e | (_, Left e) <- libEdges ++ exeEdges]
            libDeps = componentDeps [(comp, ids) | (comp, Right ids) <- libEdges]
            exeDeps = componentDeps [(comp, ids) | (comp, Right ids) <- exeEdges]
            spkg =
                SolverPackage
                    { solverPkgSource = srcpkg
                    , solverPkgFlags = flags
                    , solverPkgStanzas = stanzas
                    , solverPkgLibDeps = libDeps
                    , solverPkgExeDeps = exeDeps
                    }
        pure (spkg, concatMap snd (CD.toList libDeps ++ CD.toList exeDeps), depErrs)

    componentDeps :: [(CD.Component, [SolverId])] -> CD.ComponentDeps [SolverId]
    componentDeps edges =
        CD.fromList [(comp, nub ids) | (comp, ids) <- Map.toList (Map.fromListWith (flip (++)) edges), not (null ids)]

    lookupLocal :: PackageName -> Maybe LockedPackage
    lookupLocal name =
        case [lp | (pid, lp@LockedPackage{lpSource = SourcePath _}) <- Map.toList (lockPackages lock), pkgName pid == name] of
            [lp] -> Just lp
            _ -> Nothing

    -- Every flag the package declares: automatic flags from the lock,
    -- manual flags at their defaults (nothing in the project sets them).
    flagAssignment :: PackageIdentifier -> GenericPackageDescription -> Maybe LockedPackage -> Either String FlagAssignment
    flagAssignment pid gpd entry = do
        let locked = maybe mempty lpFlags entry
            declared = genPackageFlags gpd
            unknown = [n | (n, _) <- unFlagAssignment locked, n `notElem` map flagName declared]
        unless (null unknown) . Left $
            prettyShow pid ++ ": " ++ lockFileName ++ " sets flags the package does not declare: " ++ unwords (map prettyShow unknown)
        mkFlagAssignment
            <$> traverse
                ( \f ->
                    if flagManual f
                        then Right (flagName f, flagDefault f)
                        else case lookupFlagAssignment (flagName f) locked of
                            Just v -> Right (flagName f, v)
                            Nothing ->
                                Left (prettyShow pid ++ ": " ++ lockFileName ++ " has no value for the automatic flag " ++ prettyShow (flagName f))
                )
                declared

    -- A setup dependency. The solver resolves a package's setup
    -- dependencies in a namespace of their own, where it prefers a
    -- package installed with the compiler (a Setup is never a target), so
    -- a Setup that needs Cabal gets the compiler's Cabal even when the
    -- lock has a newer one, which is what keeps Cabal's own dependencies
    -- (process, a Configure package) out of a cycle. Within the namespace
    -- every goal is one instance, so when another setup dependency's
    -- locked closure already brings a version of this name in, that
    -- version it is: Cabal-hooks brings the locked Cabal to a Hooks
    -- package's Setup.
    setupDep :: PackageIdentifier -> Dependency -> [Dependency] -> Either String [SolverId]
    setupDep from dep@(Dependency name range libs) others =
        case [pid | pid <- lockedClosure others, pkgName pid == name] of
            pid : _
                | pkgVersion pid `withinRange` range -> Right [PlannedId pid]
                | otherwise ->
                    Left
                        ( prettyShow from
                            ++ " needs "
                            ++ prettyShow dep
                            ++ " for its Setup, and its other setup dependencies bring in "
                            ++ prettyShow pid
                        )
            [] -> case installedDep from dep name range (toList libs) of
                Right ids -> Right ids
                Left _ -> libraryDep from dep

    -- The locked packages these dependencies reach through the library
    -- dependencies of locked packages: what the solver links a setup
    -- namespace to once it has chosen a locked package in it. Setup
    -- dependencies are not followed (each Setup is its own namespace),
    -- which also keeps this from recursing into 'setupDep'.
    lockedClosure :: [Dependency] -> [PackageIdentifier]
    lockedClosure = go Set.empty . concatMap lockedChoice
      where
        lockedChoice (Dependency name range _) =
            [PackageIdentifier name v | v <- filter (`withinRange` range) (Map.findWithDefault [] name available)]
        go seen [] = Set.toList seen
        go seen (pid : rest)
            | Set.member pid seen = go seen rest
            | otherwise = go (Set.insert pid seen) (concatMap lockedChoice (lockedLibDepends pid) ++ rest)

    -- The build-depends of a locked package's library components, with
    -- its locked flags, for this platform and compiler.
    lockedLibDepends :: PackageIdentifier -> [Dependency]
    lockedLibDepends pid = either (const []) id $ do
        srcpkg <- maybe (Left ()) Right (CI.lookupPackageId sources pid)
        let gpd = srcpkgDescription srcpkg
            entry = case Map.lookup (pkgName pid) locals of
                Just _ -> lookupLocal (pkgName pid)
                Nothing -> Map.lookup pid (lockPackages lock)
        flags <- either (const (Left ())) Right (flagAssignment pid gpd entry)
        (pd, _) <- either (const (Left ())) Right (finalizePD flags (enableStanzas mempty) (const Satisfied) platform cinfo [] gpd)
        pure
            [ dep
            | c <- pkgComponents pd
            , componentBuildable c
            , isLib c
            , dep@(Dependency name _ _) <- targetBuildDepends (componentBuildInfo c)
            , name /= pkgName pid
            ]
      where
        isLib c = case componentName c of
            CLibName _ -> True
            _ -> False

    -- A library dependency: the locked (or local) version that satisfies
    -- it; failing that, a package installed with the compiler.
    libraryDep :: PackageIdentifier -> Dependency -> Either String [SolverId]
    libraryDep from dep@(Dependency name range libs) =
        case filter (`withinRange` range) (Map.findWithDefault [] name available) of
            [v] -> Right [PlannedId (PackageIdentifier name v)]
            [] -> case Map.lookup name available of
                Just vs -> Left (prettyShow from ++ " needs " ++ prettyShow dep ++ ", and " ++ lockFileName ++ " has " ++ unwords [prettyShow (PackageIdentifier name v) | v <- vs])
                Nothing -> installedDep from dep name range (toList libs)
            vs -> Left (prettyShow from ++ " needs " ++ prettyShow dep ++ ", which several locked versions satisfy: " ++ unwords (map prettyShow vs))

    installedDep :: PackageIdentifier -> Dependency -> PackageName -> VersionRange -> [LibraryName] -> Either String [SolverId]
    installedDep from dep name range libs =
        case sortBy (\a b -> compare (fst b) (fst a)) [(v, ipis) | (v, ipis) <- SI.lookupPackageName installed name, v `withinRange` range] of
            (_, ipis) : _ ->
                traverse
                    ( \lib -> case [ipi | ipi <- ipis, IPI.sourceLibName ipi == lib] of
                        ipi : _ -> Right (PreExistingId (packageId ipi) (IPI.installedUnitId ipi))
                        [] -> Left (prettyShow from ++ " needs " ++ prettyShow dep ++ ", and the installed " ++ prettyShow name ++ " lacks that library")
                    )
                    libs
            [] -> Left (prettyShow from ++ " needs " ++ prettyShow dep ++ ", which is neither in " ++ lockFileName ++ " nor installed with the compiler")

    -- An executable dependency: tools are always built, so only a locked
    -- package can provide one.
    exeDep :: PackageIdentifier -> ExeDependency -> Either String [SolverId]
    exeDep from dep@(ExeDependency name _ range) =
        case filter (`withinRange` range) (Map.findWithDefault [] name available) of
            [v] -> Right [PlannedId (PackageIdentifier name v)]
            [] -> Left (prettyShow from ++ " needs the tool " ++ prettyShow dep ++ ", which " ++ lockFileName ++ " does not provide")
            vs -> Left (prettyShow from ++ " needs the tool " ++ prettyShow dep ++ ", which several locked versions satisfy: " ++ unwords (map prettyShow vs))

    collect :: [Either String a] -> Either [String] [a]
    collect xs = case [e | Left e <- xs] of
        [] -> Right [x | Right x <- xs]
        errs -> Left errs

-- | Solve for a project the lock does not fit, moving as little of the lock
-- as the solver allows.
--
-- Every locked package is held: the solver may only take it at its locked
-- version, from source, with its locked automatic flags. Local packages are
-- not held, since their versions come from their @.cabal@ files. When the
-- solver finds no plan, the held packages in its conflict set are released
-- and it runs again. It stops when it finds a plan, or when the conflict set
-- holds no held package: then no change to the lock would help, and the
-- solver's message says why.
--
-- A conflict set also names the packages on the path to a conflict, not
-- only those in it, so a released package is not left free: the solver
-- tries its locked version first, and moves it only if it has to.
--
-- Packages that keep a locked version are checked against their pins, as in
-- 'planFromLock'. Returns the plan and the packages released, in order.
resolveAroundLock ::
    Platform ->
    CompilerInfo ->
    Maybe PkgConfigDb ->
    DepResolverParams ->
    Lock ->
    Progress String String (SolverInstallPlan, [PackageName])
resolveAroundLock platform cinfo pkgConfigDB params lock = go Set.empty
  where
    -- The locked versions and flags of each name, local packages aside.
    locked :: Map.Map PackageName [(Version, FlagAssignment)]
    locked =
        Map.fromListWith
            (++)
            [ (pkgName pid, [(pkgVersion pid, lpFlags lp)])
            | (pid, lp) <- Map.toList (lockPackages lock)
            , not (isPath (lpSource lp))
            ]
    isPath (SourcePath _) = True
    isPath _ = False

    go released =
        foldProgress Step retry done $
            resolveDependencies platform cinfo pkgConfigDB (holding released)
      where
        retry failure
            | Set.null blocking = Fail (resolverFailureMessage failure)
            | otherwise =
                Step
                    ("Releasing from " ++ lockFileName ++ ": " ++ unwords (map prettyShow (Set.toList blocking)))
                    (go (Set.union released blocking))
          where
            blocking = resolverFailureConflict failure `Set.intersection` Map.keysSet (Map.withoutKeys locked released)
        done plan = case pinErrors plan of
            [] -> Done (canonicalOrder plan, Set.toList released)
            errs -> Fail (unlines errs)

    holding released =
        addPreferences
            [PackageVersionPreference name (versions vs) | (name, vs) <- Map.toList (Map.restrictKeys locked released)]
            . addConstraints (concat [hold name vs | (name, vs) <- Map.toList (Map.withoutKeys locked released)])
            $ params

    hold name vs =
        [constrain (PackagePropertyVersion (versions vs)), constrain PackagePropertySource]
            ++ [constrain (PackagePropertyFlags flags) | [flags] <- [nub (map snd vs)], not (null (unFlagAssignment flags))]
      where
        constrain prop = LabeledPackageConstraint (PackageConstraint (ScopeAnyQualifier name) prop) ConstraintSourceLock

    versions :: [(Version, FlagAssignment)] -> VersionRange
    versions = foldr1 unionVersionRanges . map (thisVersion . fst)

    pinErrors plan =
        [ err
        | Configured spkg <- SolverInstallPlan.toList plan
        , let srcpkg = solverPkgSource spkg
        , Just entry@LockedPackage{lpSource = SourceHackage _} <- [Map.lookup (packageId srcpkg) (lockPackages lock)]
        , Left err <- [checkPin srcpkg (Just entry)]
        ]

-- | The index must still have what the lock pinned: the same revision,
-- with the same bytes.
checkPin :: SourcePackage PackageLocation -> Maybe LockedPackage -> Either String ()
checkPin srcpkg entry = case (srcpkgSource srcpkg, lpSource <$> entry) of
    (LocalUnpackedPackage _, _) -> Right ()
    (RepoTarballPackage{}, Just (SourceHackage pin))
        | cabalRevision (srcpkgDescription srcpkg) /= hpRevision pin ->
            Left $
                prettyShow (packageId srcpkg)
                    ++ ": "
                    ++ lockFileName
                    ++ " pins revision "
                    ++ show (hpRevision pin)
                    ++ ", and the index has revision "
                    ++ show (cabalRevision (srcpkgDescription srcpkg))
        | fmap (sha256 . LBS.toStrict) (srcpkgDescrOverride srcpkg) /= Just (hpCabalHash pin) ->
            Left (prettyShow (packageId srcpkg) ++ ": the .cabal file in the index does not match the hash in " ++ lockFileName)
        | otherwise -> Right ()
    (RepoTarballPackage{}, _) ->
        Left (prettyShow (packageId srcpkg) ++ " comes from Hackage, and " ++ lockFileName ++ " says otherwise")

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
