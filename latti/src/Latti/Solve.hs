-- | Resolution with PubGrub (@DESIGN.md@ §5), through @pubgrub-cabal@.
--
-- The answer is a 'Resolution': a version and an assignment of automatic
-- flags per package, and the namespaces each package is in. It is not a
-- plan; "Latti.LockedPlan" builds the plan from it, as it does from a
-- lock, so solving and reading a lock end in the same place.
--
-- One solve per namespace (@DESIGN.md@ §5):
--
-- * __The main plan__ is one solve, with the project's packages as its
--   roots (their test suites and benchmarks included, §6) and the
--   project's @constraints:@.
-- * __Setup dependencies and build tools__ are not goals of the main
--   plan. Each distinct requirement set ("Latti.Namespace") that a package
--   of the resolution has is a solve of its own: a set of setup
--   dependencies only when the compiler's installed packages do not
--   satisfy it, a set of build tools always, since tools are built. Such a
--   solve prefers the versions and flags the main plan chose, and a
--   preference cannot make it fail. Packages it adds have namespaces of
--   their own, solved in turn.
--
-- Releases are read from the package models the index gives the planner
-- (@DESIGN.md@ §2), converted at the solver's boundary
-- ("Latti.Package.Solver"), with the workspace packages at a path
-- shadowing the index: a name that is one has the workspace's version and
-- no other. Where the derived index ("Latti.DerivedIndex") has a release,
-- its stored form is read instead, and the release is then never parsed.
-- The namespaces a package needs are read from its model, configured for
-- the flags the solver chose. Packages installed with the compiler are
-- instances of their own, and those that cannot be reinstalled have no
-- other.
--
-- A manual flag is not the solver's to choose: it reads a release with
-- each manual flag at one value, the flag's default or the one a
-- constraint of the project gives it ('manualFlags', which the plan reads
-- too). A constraint is for the main plan, so the main solve reads every
-- release so, and a namespace's solve the release the main plan chose,
-- which is the same package there.
--
-- The host platform only, as cabal-install's solver; universal resolution
-- follows (TASK-29 of the backlog).
module Latti.Solve (
    World (..),
    solve,
    resolveAroundLock,
) where

import Colog.Core (LogAction (..))
import Control.Exception (toException)
import Control.Monad (foldM)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.List (intercalate, nub)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Set (Set)
import qualified Data.Set as Set
import qualified Data.Text as T

import Distribution.Compiler (CompilerInfo (..))
import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.Package (Package (..), packageName)
import Distribution.Pretty (prettyShow)
import qualified Distribution.Simple.PackageIndex as SI
import Distribution.System (Platform)
import Distribution.Types.Dependency (Dependency (..))
import Distribution.Types.ExeDependency (ExeDependency (..))
import Distribution.Types.Flag (
    FlagAssignment,
    lookupFlagAssignment,
    mkFlagAssignment,
    unFlagAssignment,
 )
import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Types.PackageName (PackageName)
import Distribution.Types.PkgconfigDependency (PkgconfigDependency (..))
import Distribution.Types.Version (Version)
import Distribution.Types.VersionRange (withinRange)

import qualified PubGrub
import PubGrub.Cabal (Flag (Flag), Var, flagConstraint, foldFlags, request, varPackage)
import PubGrub.Cabal.Flatten (FlagModel (..), PkgConfigPresent, StoredRelease (..), allStanzas, noStanzas)
import PubGrub.Cabal.InstanceSet (InstanceSet (..), sourceInstances)
import PubGrub.Cabal.Installed (InstalledDb, InstalledPkg (..), mkInstalledDb)
import PubGrub.Cabal.Provider (
    ParseError (..),
    Preference,
    ReleaseSource (..),
    constrainTo,
    mkExpand,
    releaseOfStored,
    widenTo,
 )
import PubGrub.Cabal.Report (reportConflict, reportHeadline)
import PubGrub.Cabal.Value (Resolved (..))
import qualified PubGrub.Cabal.Version as V
import qualified PubGrub.Cabal.VersionSet as VS

import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.PackageSpecifier (PackageSpecifier (..))
import Distribution.Solver.Types.LabeledPackageConstraint (LabeledPackageConstraint (..))
import Distribution.Solver.Types.OptionalStanza (OptionalStanza (..), enableStanzas, optStanzaSetFromList)
import Distribution.Solver.Types.PackageConstraint (PackageConstraint (..), PackageProperty (..), scopeToPackageName)
import qualified Distribution.Solver.Types.PackageIndex as CI
import Distribution.Solver.Types.PkgConfigDb (PkgConfigDb, pkgConfigPkgIsPresent)
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))

import Latti.DerivedIndex (StoredLookup (..))
import Latti.Lock (Lock (..), LockedPackage (..), LockedSource (..))
import Latti.LockedPlan (Choice (..), Resolution (..), manualFlags)
import Latti.Logger (Logger, logDebug, logInfo)
import Latti.Namespace (Namespace (..), renderNamespace, setupNamespace, toolsNamespace)
import qualified Latti.Package as Model
import Latti.Package.Solver (cabalFlagName, toStoredRelease)
import Latti.PackageDescription (configuredDescription)

-- | What a solve reads.
data World = World
    { wPlatform :: Platform
    , wCompiler :: CompilerInfo
    , wPkgConfig :: Maybe PkgConfigDb
    -- ^ 'Nothing' when there is no @pkg-config@; every @pkgconfig-depends@
    -- then fails, as it does for cabal-install's solver
    , wInstalled :: SI.InstalledPackageIndex
    , wSources :: CI.PackageIndex (SourcePackage PackageLocation)
    -- ^ the index at its index state, with the project's packages added
    -- and bounds relaxed as the project asks
    , wRoots :: [PackageSpecifier (SourcePackage PackageLocation)]
    -- ^ the project's packages
    , wConstraints :: [LabeledPackageConstraint]
    -- ^ the project's @constraints:@, which apply to the main plan
    , wStored :: StoredLookup
    -- ^ the derived index, which answers for a release of 'wSources' in
    -- place of parsing its model
    }

-- | Packages held at their locked versions: by name, the version and its
-- automatic flags.
type Held = Map.Map PackageName (Version, FlagAssignment)

-- | Resolve the project.
solve :: Logger -> World -> IO (Either String Resolution)
solve logger world = do
    env <- newEnv world
    main <- solveMain logger env Map.empty Map.empty
    case main of
        Left (msg, _) -> pure (Left msg)
        Right chosen -> solveNamespaces logger env (\_ _ -> Nothing) chosen

-- | Resolve a project the lock does not fit, moving as little of the lock
-- as the solver allows (@DESIGN.md@ §5).
--
-- Every package the lock has in the main plan is held: the solver may only
-- take it at its locked version, from source, with its locked automatic
-- flags. Workspace packages at a path are not held, since their versions come from their
-- @.cabal@ files. When the solver finds no plan, the held packages in its
-- conflict set are released and it runs again. It stops when it finds a
-- plan, or when the conflict set holds no held package: then no change to
-- the lock would help, and the solver's proof says why.
--
-- A conflict set also names the packages on the path to a conflict, not
-- only those in it, so a released package is not left free: the solver
-- prefers its locked version, and moves it only if it has to. The other
-- namespaces prefer their locked versions, then the main plan's.
--
-- Returns the resolution and the packages released, in order. Pins are
-- not checked here; planning checks those of the packages that kept their
-- locked version.
resolveAroundLock :: Logger -> World -> Lock -> IO (Either String (Resolution, [PackageName]))
resolveAroundLock logger world lock = do
    env <- newEnv world
    let go released = do
            let held = Map.withoutKeys locked released
                preferred = Map.restrictKeys locked released
            main <- solveMain logger env held preferred
            case main of
                Right chosen -> pure (Right (chosen, Set.toList released))
                Left (msg, conflict)
                    | Set.null blocking -> pure (Left msg)
                    | otherwise -> do
                        logInfo logger ("Releasing from the lock: " ++ unwords (map prettyShow (Set.toList blocking)))
                        go (Set.union released blocking)
                  where
                    blocking = conflict `Set.intersection` Map.keysSet held
    result <- go Set.empty
    case result of
        Left msg -> pure (Left msg)
        Right (chosen, released) ->
            fmap (\r -> (r, released)) <$> solveNamespaces logger env lockedIn chosen
  where
    -- The main plan's locked packages, workspace packages at a path aside. A name locked at
    -- several versions in the main plan cannot be held; it is left free.
    locked :: Held
    locked =
        Map.mapMaybe single $
            Map.fromListWith
                (++)
                [ (pkgName pid, [(pkgVersion pid, lpFlags lp)])
                | (pid, lp) <- Map.toList (lockPackages lock)
                , not (isPath (lpSource lp))
                , MainPlan `Set.member` lpFor lp
                ]
    single [x] = Just x
    single _ = Nothing
    isPath (SourcePath _) = True
    isPath _ = False

    lockedIn ns name =
        listToMaybe
            [ (pkgVersion pid, lpFlags lp)
            | (pid, lp) <- Map.toList (lockPackages lock)
            , pkgName pid == name
            , ns `Set.member` lpFor lp
            ]

-------------------------------------------------------------------------------
-- The world, as the provider reads it
-------------------------------------------------------------------------------

data Env = Env
    { envWorld :: World
    , envInstalledDb :: InstalledDb
    , envSource :: (PackageName -> V.Version -> Bool) -> ReleaseSource IO
    -- ^ the releases, for a solve that is told which of them the
    -- project's constraints apply to: all of them in the main plan, and
    -- in another namespace the ones the main plan chose
    , envLocals :: Map.Map PackageName (SourcePackage PackageLocation)
    , envPackage :: PackageName -> V.Version -> Maybe (SourcePackage PackageLocation)
    -- ^ the release a solver version stands for; versions compare with
    -- trailing zeros insignificant there, so this is the way back to the
    -- version as the index spells it
    , envReads :: IO (Int, Int, Int)
    -- ^ how many releases have been reduced so far, how many of those the
    -- derived index answered for, and how many reads were answered from
    -- those reduced
    }

newEnv :: World -> IO Env
newEnv world = do
    memo <- newIORef Map.empty
    repeats <- newIORef (0 :: Int)
    let readRelease constrained name v = do
            let key = (name, v, constrained name v)
            seen <- readIORef memo
            case Map.lookup key seen of
                Just r -> modifyIORef' repeats (+ 1) >> pure r
                Nothing -> do
                    r <- case package name v of
                        Nothing ->
                            pure (Left (ParseException (toException (userError (prettyShow name ++ " has no release " ++ T.unpack (PubGrub.pretty v))))))
                        Just srcpkg -> do
                            -- The stored form, where the derived index has
                            -- it; the model, which parses, where not.
                            stored <- lookupStored (wStored world) srcpkg
                            let sr = fromMaybe (toStoredRelease (srcpkgModel srcpkg)) stored
                                sr' = if constrained name v then withManualFlags world srcpkg sr else sr
                            pure (Right (releaseOfStored FlagPackages (stanzas name) (wPlatform world) (wCompiler world) present sr'))
                    modifyIORef' memo (Map.insert key r)
                    pure r
    pure
        Env
            { envWorld = world
            , envInstalledDb = installedDb
            , envSource = \constrained ->
                ReleaseSource
                    { rsVersionsOf = \name -> maybe Set.empty Map.keysSet (Map.lookup name releases)
                    , rsReadRelease = readRelease constrained
                    }
            , envLocals = locals
            , envPackage = package
            , envReads = (,,) <$> (Map.size <$> readIORef memo) <*> storedServed (wStored world) <*> readIORef repeats
            }
  where
    -- A workspace package at a path, as the source index has it: with its
    -- bounds relaxed as the project asks (@allow-newer:@, @allow-older:@),
    -- like every release there. The specifier holds it as its .cabal
    -- file was read.
    locals =
        Map.fromList
            [ (packageName p, fromMaybe p (CI.lookupPackageId (wSources world) (packageId p)))
            | SpecificSourcePackage p <- wRoots world
            ]

    stanzas name = if Map.member name locals then allStanzas else noStanzas

    -- Every release of every name, by the solver's version, built for a
    -- name the first time the solver asks about it. A workspace package
    -- at a path shadows the index. Where two releases are one solver version (1.2
    -- and 1.2.0), the newer is kept.
    releases :: Map.Map PackageName (Map.Map V.Version (SourcePackage PackageLocation))
    releases =
        Map.union
            (Map.map (\p -> Map.singleton (V.fromCabalVersion (pkgVersion (packageId p))) p) locals)
            ( Map.fromList
                [ (packageName p0, Map.fromListWith newer [(V.fromCabalVersion (pkgVersion (packageId p)), p) | p <- ps])
                | ps@(p0 : _) <- CI.allPackagesByName (wSources world)
                ]
            )
    newer a b = if packageId a >= packageId b then a else b

    package name v = Map.lookup v =<< Map.lookup name releases

    present :: PkgConfigPresent
    present (PkgconfigDependency n range) = maybe False (\db -> pkgConfigPkgIsPresent db n range) (wPkgConfig world)

    installedDb =
        mkInstalledDb
            [ InstalledPkg (IPI.installedUnitId ipi) n v (IPI.depends ipi)
            | ipi <- SI.allPackages (wInstalled world)
            , let PackageIdentifier n v = IPI.sourcePackageId ipi
            ]

-- | A release as the solver reads it when the project's constraints apply
-- to it: the solver reads a manual flag at the default the release
-- declares, so the value a constraint gives the flag is put there. A flag
-- constrained both ways is left as it is; the package cannot be
-- configured, and 'solveNamespaces' says so if the solver chooses it.
withManualFlags :: World -> SourcePackage PackageLocation -> StoredRelease -> StoredRelease
withManualFlags world srcpkg sr = case manualFlags (wConstraints world) (packageId srcpkg) (srcpkgModel srcpkg) of
    Left _ -> sr
    Right manual -> sr{srFlags = [(f, fromMaybe d (lookup f manual)) | (f, d) <- srFlags sr]}

-------------------------------------------------------------------------------
-- One solve
-------------------------------------------------------------------------------

-- | Solve one namespace from its seeds, reading the releases the
-- predicate names as the project constrains them. A failure is the proof,
-- and the names in its conflict set.
solveWith ::
    Logger ->
    Env ->
    (PackageName -> V.Version -> Bool) ->
    Preference ->
    [PubGrub.Incompatibility Var] ->
    IO (Either (String, Set PackageName) (Map.Map PackageName Resolved))
solveWith logger env constrained preference seeds = do
    let provider = PubGrub.Provider (mkExpand textLog preference (envInstalledDb env) (envSource env constrained))
    counts <- newIORef (0 :: Int, 0 :: Int)
    let count (PubGrub.Chose _ _) = modifyIORef' counts (\(d, c) -> (d + 1, c))
        count (PubGrub.Conflict _) = modifyIORef' counts (\(d, c) -> (d, c + 1))
        count _ = pure ()
    result <- PubGrub.solve (LogAction count) provider seeds
    (decisions, conflicts) <- readIORef counts
    (reduced, stored, repeated) <- envReads env
    logDebug logger $
        show decisions
            ++ " decisions, "
            ++ show conflicts
            ++ " conflicts; reduced "
            ++ show reduced
            ++ " releases so far, "
            ++ show stored
            ++ " of them from the derived index, and served "
            ++ show repeated
            ++ " repeat reads"
    pure $ case result of
        Right decided -> Right (foldFlags decided)
        Left (PubGrub.NoSolution inc) ->
            Left
                ( T.unpack (reportHeadline inc) ++ "\n" ++ T.unpack (reportConflict inc)
                , Set.map varPackage (PubGrub.conflictSet inc)
                )
        Left (PubGrub.NoSatisfier var _) ->
            Left ("the solver lost track of " ++ T.unpack (PubGrub.pretty var) ++ "; this is a bug in the solver", Set.empty)
        -- A seed that is not a request or a constraint, or a value the
        -- provider chose outside the set it was offered: bugs in this
        -- module or in pubgrub-cabal, not verdicts on the project.
        Left (PubGrub.BadSeed inc) ->
            Left
                ( "the solver refused a seed about "
                    ++ unwords (map prettyShow (Set.toList (Set.map varPackage (PubGrub.conflictSet inc))))
                    ++ "; this is a bug in latti"
                , Set.empty
                )
        Left (PubGrub.BadValue var _ _) ->
            Left ("the provider chose a value for " ++ T.unpack (PubGrub.pretty var) ++ " outside the set it was offered; this is a bug in latti", Set.empty)
  where
    textLog = LogAction (logDebug logger . T.unpack)

-- | The main plan: the project's packages, the project's constraints, the
-- held packages and the preferred ones. The answer is the source packages
-- chosen, each with every automatic flag it declares.
solveMain :: Logger -> Env -> Held -> Held -> IO (Either (String, Set PackageName) (Map.Map PackageIdentifier FlagAssignment))
solveMain logger env held preferred = do
    logDebug logger ("Solving the main plan, holding " ++ show (Map.size held) ++ " locked packages")
    fmap (sourcePackages env) <$> solveWith logger env (\_ _ -> True) (fromHeld env preferred) seeds
  where
    world = envWorld env
    db = envInstalledDb env
    seeds =
        [ request (packageName p) (sourceInstances (VS.singletonVersionSet (V.fromCabalVersion (pkgVersion (packageId p)))))
        | p <- Map.elems (envLocals env)
        ]
            ++ [request name (widenTo db name VS.fullVersionSet) | NamedPackage name _ <- wRoots world]
            ++ concatMap constraintSeeds (wConstraints world)
            ++ concat [hold name v flags | (name, (v, flags)) <- Map.toList held]

    hold name v flags =
        constrainTo db name (sourceInstances (VS.singletonVersionSet (V.fromCabalVersion v)))
            : [ flagConstraint name (Flag f (Model.flagDefault f')) b
              | Just srcpkg <- [envPackage env name (V.fromCabalVersion v)]
              , f' <- Model.packageFlags (srcpkgModel srcpkg)
              , not (Model.flagManual f')
              , let f = cabalFlagName (Model.flagName f')
              , Just b <- [lookupFlagAssignment f flags]
              ]

    -- A constraint names a package; its scope is not read, and it applies
    -- to the main plan only. A flag's variable is keyed by its declared
    -- default, which a constraint does not know, so both are constrained.
    -- A manual flag has no variable, and what constrains one is read
    -- where the release is ('withManualFlags').
    constraintSeeds (LabeledPackageConstraint (PackageConstraint scope prop) _) =
        let name = scopeToPackageName scope
         in case prop of
                PackagePropertyVersion range -> [constrainTo db name (widenTo db name (VS.fromVersionRange range))]
                PackagePropertyInstalled -> [constrainTo db name (installedOnly name)]
                PackagePropertyInstalledSpecificUnitId _ -> [constrainTo db name (installedOnly name)]
                PackagePropertySource -> [constrainTo db name (sourceInstances VS.fullVersionSet)]
                PackagePropertyFlags flags ->
                    [flagConstraint name (Flag f d) b | (f, b) <- unFlagAssignment flags, d <- [False, True]]
                PackagePropertyStanzas _ -> []

    installedOnly name = (widenTo db name VS.fullVersionSet){isSource = VS.emptyVersionSet}

-- | A preference for each package held: its version and flags.
fromHeld :: Env -> Held -> Preference
fromHeld _ held name = (\(v, flags) -> (V.fromCabalVersion v, Map.fromList (unFlagAssignment flags))) <$> Map.lookup name held

-- | The source packages of an answer, at the versions the index spells,
-- each with every automatic flag it declares: one the solver did not
-- decide is at its default.
sourcePackages :: Env -> Map.Map PackageName Resolved -> Map.Map PackageIdentifier FlagAssignment
sourcePackages env resolved =
    Map.fromList
        [ (packageId srcpkg, complete srcpkg flags)
        | (name, Built v flags) <- Map.toList resolved
        , Just srcpkg <- [envPackage env name v]
        ]
  where
    complete srcpkg flags =
        mkFlagAssignment
            [ (name, fromMaybe (Model.flagDefault f) (lookupFlagAssignment name flags))
            | f <- Model.packageFlags (srcpkgModel srcpkg)
            , not (Model.flagManual f)
            , let name = cabalFlagName (Model.flagName f)
            ]

-------------------------------------------------------------------------------
-- The other namespaces
-------------------------------------------------------------------------------

-- | Solve the namespaces the main plan's packages need, and those their
-- packages need in turn, until none is left. @lockedIn@ gives a
-- namespace's locked version of a name, which is preferred over the main
-- plan's.
solveNamespaces ::
    Logger ->
    Env ->
    (Namespace -> PackageName -> Maybe (Version, FlagAssignment)) ->
    Map.Map PackageIdentifier FlagAssignment ->
    IO (Either String Resolution)
solveNamespaces logger env lockedIn main = do
    let start = Map.map (\flags -> Choice flags (Set.singleton MainPlan)) main
    result <- go start Set.empty (Map.keys main)
    pure (resolution <$> result)
  where
    world = envWorld env
    db = envInstalledDb env
    mainByName = Map.fromList [(pkgName pid, (pkgVersion pid, flags)) | (pid, flags) <- Map.toList main]

    -- The releases the project's constraints apply to in a namespace's
    -- solve: the ones the main plan chose.
    inMain name v = fmap (V.fromCabalVersion . fst) (Map.lookup name mainByName) == Just v

    -- The packages chosen so far, the namespaces solved, and the packages
    -- whose own namespaces are still to be looked at.
    go chosen _ [] = pure (Right chosen)
    go chosen solved (pid : rest) = case namespacesOf pid (chosen Map.! pid) of
        Left err -> pure (Left err)
        Right nss -> do
            let new = [ns | ns <- nss, ns `Set.notMember` solved, needsSolve ns]
            step <- foldM (solveOne pid) (Right (chosen, [])) new
            case step of
                Left err -> pure (Left err)
                Right (chosen', added) -> go chosen' (Set.union solved (Set.fromList new)) (rest ++ added)

    solveOne _ (Left err) _ = pure (Left err)
    solveOne owner (Right (chosen, added)) ns = do
        logDebug logger ("Solving " ++ renderNamespace ns)
        answer <- solveWith logger env inMain (preferenceIn ns) (seedsOf ns)
        pure $ case answer of
            Left (msg, _) ->
                Left ("Cannot resolve " ++ renderNamespace ns ++ ", which " ++ prettyShow owner ++ " needs:\n" ++ msg)
            Right resolved -> foldM (place ns) (chosen, added) (Map.toList (sourcePackages env resolved))

    -- A package of a namespace solve joins the resolution, or gains the
    -- namespace if it is there already. The lock has one flag assignment
    -- per package, so the solves must agree on it.
    place ns (chosen, added) (pid, flags) = case Map.lookup pid chosen of
        Nothing -> Right (Map.insert pid (Choice flags (Set.singleton ns)) chosen, added ++ [pid])
        Just c
            | choiceFlags c == flags -> Right (Map.insert pid c{choiceFor = Set.insert ns (choiceFor c)} chosen, added)
            | otherwise ->
                Left
                    ( prettyShow pid
                        ++ " is resolved with different flags in "
                        ++ renderNamespace ns
                        ++ " and in "
                        ++ intercalate ", " (map renderNamespace (Set.toList (choiceFor c)))
                    )

    -- The namespaces a package's Setup and tools are resolved in, from its
    -- model configured for the flags the solver chose.
    namespacesOf pid choice = case envPackage env (pkgName pid) (V.fromCabalVersion (pkgVersion pid)) of
        Nothing -> Left (prettyShow pid ++ " is not in the package index")
        Just srcpkg -> do
            let model = srcpkgModel srcpkg
                local = Map.member (pkgName pid) (envLocals env)
                stanzas
                    | local =
                        optStanzaSetFromList $
                            [TestStanzas | not (null (Model.packageTestSuites model))]
                                ++ [BenchStanzas | not (null (Model.packageBenchmarks model))]
                    | otherwise = mempty
            -- The flags the solver chose are the automatic ones; the
            -- manual ones are the project's for a package of the main
            -- plan, and at their defaults for another.
            manual <- manualFlags (if MainPlan `Set.member` choiceFor choice then wConstraints world else []) pid model
            let flags = choiceFlags choice <> mkFlagAssignment manual
            pd <-
                either (\e -> Left ("cannot configure " ++ prettyShow pid ++ " with the flags the solver chose:\n" ++ e)) Right $
                    configuredDescription (wPlatform world) (compilerInfoId (wCompiler world)) flags model
            pure
                ( maybe [] pure (setupNamespace pd)
                    ++ maybe [] pure (toolsNamespace pd (enableStanzas stanzas))
                )

    -- A set of setup dependencies the installed packages satisfy is not
    -- solved: each goes to an installed package. Tools are always built.
    needsSolve (SetupOf deps) = not (all installedSatisfies deps)
    needsSolve _ = True

    installedSatisfies (Dependency name range _) =
        any (\(v, _) -> v `withinRange` range) (SI.lookupPackageName (wInstalled world) name)

    seedsOf (SetupOf deps) = [request name (widenTo db name (VS.fromVersionRange range)) | Dependency name range _ <- deps]
    seedsOf (ToolsOf tools) =
        [request name (sourceInstances (VS.fromVersionRange range)) | (name, range) <- nub [(n, r) | ExeDependency n _ r <- tools]]
    seedsOf MainPlan = []

    preferenceIn ns name =
        (\(v, flags) -> (V.fromCabalVersion v, Map.fromList (unFlagAssignment flags)))
            <$> maybe (Map.lookup name mainByName) Just (lockedIn ns name)

    resolution chosen =
        Resolution
            { resPackages = Map.filterWithKey (\pid _ -> Map.notMember (pkgName pid) (envLocals env)) chosen
            , resLocals = Map.fromList [(pkgName pid, c) | (pid, c) <- Map.toList chosen, Map.member (pkgName pid) (envLocals env)]
            }
