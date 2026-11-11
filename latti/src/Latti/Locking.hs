{-# LANGUAGE NamedFieldPuns #-}

-- | @latti.lock@ and the planner (@DESIGN.md@ §5): what the lock feeds into
-- planning, how a lock is made from a plan, and what happens when the two
-- disagree.
--
-- * __Into planning.__ The lock is authoritative: with a lock, the planner
--   does not solve but builds the plan from it ("Latti.LockedPlan"), reading
--   the index at the lock's index state ('lockTotalIndexState') and taking
--   the tarball hashes from the lock ('lockSourceHashes'). When the lock
--   does not fit the project, the solver resolves around it, unless
--   @--locked@ forbids it ('LockUse').
-- * __Out of planning__ ('lockFromPlan'). One entry per package built from
--   source, workspace packages included; packages that come with the compiler are
--   pinned by the compiler and left out.
-- * __Comparing__ ('lockChanges'). The changes between the old lock and the
--   new one, one line each, for @--locked@ to refuse and for the normal
--   path to report. With a lock that fits, the only change planning can
--   make is to drop entries the project no longer reaches; with one that
--   does not, solving around it changes what moved.
--
-- The solver ("Latti.Solve") resolves for one platform, the one latti runs
-- on, so a lock it writes declares that platform only, and a lock that
-- does not cover the platform latti runs on does not fit the project.
-- Universal resolution across the declared platforms is M3's (@PLAN.md@).
module Latti.Locking (
    LockUse (..),
    usedLock,
    lockUseKey,
    lockFileName,
    readLockFile,
    lockTotalIndexState,
    lockSourceHashes,
    lockFromPlan,
    lockChanges,
    writeLockFile,
) where

import qualified Data.ByteString as BS
import qualified Data.ByteString.Base16 as Base16
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as LBS
import Control.Monad (foldM)
import Data.List (intercalate)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe)
import qualified Data.Set as Set
import System.Directory (doesFileExist)
import System.FilePath (isRelative, makeRelative, normalise, splitDirectories, (</>))
import Text.Read (readMaybe)

import Distribution.Package (Package (..))
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (compilerId)
import Distribution.Types.Flag (
    FlagAssignment,
    PackageFlag (..),
    mkFlagAssignment,
    showFlagAssignment,
    unFlagAssignment,
 )
import Distribution.Types.GenericPackageDescription (GenericPackageDescription (..))
import Distribution.Types.PackageDescription (PackageDescription (..))
import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Utils.Generic (writeFileAtomic)

import Distribution.Client.HashValue (hashValueFromBytes, showHashValue)
import Distribution.Client.PackageHash (PackageSourceHash)
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.IndexUtils.IndexState (
    RepoIndexState (..),
    TotalIndexState,
    lookupIndexState,
    makeTotalIndexState,
 )
import Distribution.Client.IndexUtils.Timestamp (Timestamp (NoTimestamp))
import Distribution.Client.ProjectPlanning.Types (
    ElaboratedConfiguredPackage,
    ElaboratedInstallPlan,
    ElaboratedSharedConfig (..),
    elabFlagAssignment,
    elabGPkgDescription,
    elabPkgDescriptionOverride,
    elabPkgSourceHash,
    elabPkgSourceLocation,
 )
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.Repo (repoName)
import Distribution.Client.Types.RepoName (RepoName (..))

import Latti.Lock
import Latti.Namespace (Namespace (..), Namespaces, renderNamespace)

-- | The lock's file name, in the project root.
lockFileName :: FilePath
lockFileName = "latti.lock"

-- | The one package repository latti reads (see @defaultProjectConfig@);
-- the lock's @hackage@ source and its index state refer to it.
hackageRepoName :: RepoName
hackageRepoName = RepoName "hackage.haskell.org"

-------------------------------------------------------------------------------
-- Reading and writing
-------------------------------------------------------------------------------

-- | Read the lock in the project root, if there is one. A lock that does not
-- read is an error, with every problem listed; it is never silently
-- replaced.
readLockFile :: FilePath -> IO (Either String (Maybe Lock))
readLockFile root = do
    let path = root </> lockFileName
    exists <- doesFileExist path
    if not exists
        then pure (Right Nothing)
        else do
            bytes <- BS.readFile path
            pure $ case parseLock bytes of
                Right lock -> Right (Just lock)
                Left errs -> Left (unlines (map (renderLockError path) errs))

-- | Write the lock to the project root, atomically.
writeLockFile :: FilePath -> Lock -> IO ()
writeLockFile root = writeFileAtomic (root </> lockFileName) . LBS.fromStrict . renderLock

-------------------------------------------------------------------------------
-- Into planning
-------------------------------------------------------------------------------

-- | How planning uses the lock.
data LockUse
    = -- | There is no lock: solve.
      NoLock
    | -- | Plan from the lock. If it does not fit the project, solve around
      -- it, holding every locked package the solver does not have to move.
      LockOrResolve Lock
    | -- | Plan from the lock, or fail (@--locked@).
      LockOnly Lock

-- | The lock planning reads, if any.
usedLock :: LockUse -> Maybe Lock
usedLock NoLock = Nothing
usedLock (LockOrResolve lock) = Just lock
usedLock (LockOnly lock) = Just lock

-- | A 'LockUse' as a key: the lock's bytes, and whether it may be solved
-- around. Nothing uses it.
lockUseKey :: LockUse -> Maybe (Bool, BS.ByteString)
lockUseKey NoLock = Nothing
lockUseKey (LockOrResolve lock) = Just (True, renderLock lock)
lockUseKey (LockOnly lock) = Just (False, renderLock lock)

-- | The index state to read the package index at: the lock's, for the one
-- repository. 'Nothing' when the lock read no index.
lockTotalIndexState :: Lock -> Maybe TotalIndexState
lockTotalIndexState lock
    | lockIndexState lock == NoTimestamp = Nothing
    | otherwise =
        Just (makeTotalIndexState IndexStateHead (Map.singleton hackageRepoName (IndexStateTime (lockIndexState lock))))

-- | The tarball hashes the lock pins, for the packages that have one.
-- These, not the index, give the source hashes that unit ids are made from.
lockSourceHashes :: Lock -> Map.Map PackageIdentifier PackageSourceHash
lockSourceHashes lock =
    Map.fromList
        [ (pid, hashValueFromBytes (sha256Bytes hash))
        | (pid, LockedPackage{lpSource}) <- Map.toList (lockPackages lock)
        , Just hash <- [tarballHash lpSource]
        ]
  where
    tarballHash (SourceHackage pin) = Just (hpTarballHash pin)
    tarballHash (SourceTarball _ hash) = Just hash
    tarballHash _ = Nothing

-------------------------------------------------------------------------------
-- Out of planning
-------------------------------------------------------------------------------

-- | The lock for a plan. Takes the project root, the elaborated plan, the
-- namespaces planning reached each package in, the shared configuration
-- and the index state planning reports. Fails, naming the package, if a
-- package lacks what its pin needs; that would be a bug in the planner,
-- not a user error.
lockFromPlan ::
    FilePath ->
    ElaboratedInstallPlan ->
    Namespaces ->
    ElaboratedSharedConfig ->
    TotalIndexState ->
    Either String Lock
lockFromPlan root plan namespaces ElaboratedSharedConfig{pkgConfigCompiler, pkgConfigPlatform} totalIndexState = do
    entries <- traverse entry [elab | InstallPlan.Configured elab <- InstallPlan.toList plan]
    packages <- foldM insert Map.empty entries
    pure
        Lock
            { lockCompiler = compilerId pkgConfigCompiler
            , lockPlatforms = [pkgConfigPlatform]
            , lockIndexState = case lookupIndexState hackageRepoName totalIndexState of
                IndexStateTime ts -> ts
                IndexStateHead -> NoTimestamp
            , lockPackages = packages
            }
  where
    -- A package is split into several units (one per component); they all
    -- share its source and flags. A plan may still configure
    -- one package twice (as a setup dependency, say); the lock has room for
    -- one assignment per version.
    insert m (pid, lp) = case Map.lookup pid m of
        Nothing -> Right (Map.insert pid lp m)
        Just lp'
            | lp' == lp -> Right m
            | otherwise ->
                Left $
                    "cannot lock "
                        ++ prettyShow pid
                        ++ ": the plan configures it twice, with flags "
                        ++ showFlagAssignment (lpFlags lp')
                        ++ " and "
                        ++ showFlagAssignment (lpFlags lp)

    entry :: ElaboratedConfiguredPackage -> Either String (PackageIdentifier, LockedPackage)
    entry elab = do
        src <- lockedSource root elab
        pure
            ( packageId elab
            , LockedPackage src (automaticFlags elab) (Map.findWithDefault (Set.singleton MainPlan) (packageId elab) namespaces)
            )

lockedSource :: FilePath -> ElaboratedConfiguredPackage -> Either String LockedSource
lockedSource root elab = case elabPkgSourceLocation elab of
    LocalUnpackedPackage dir -> Right (SourcePath (projectRelative root dir))
    RepoTarballPackage repo _ -> do
        checkRepo repo
        cabalText <- maybe (missing "its .cabal file from the index") Right (elabPkgDescriptionOverride elab)
        sourceHash <- maybe (missing "its tarball hash") Right (elabPkgSourceHash elab)
        tarballHash <-
            maybe (missing "a SHA-256 tarball hash") Right $
                either (const Nothing) sha256FromBytes (Base16.decode (B8.pack (showHashValue sourceHash)))
        Right . SourceHackage $
            HackagePin
                { hpRevision = revisionOf elab
                , hpCabalHash = sha256 (LBS.toStrict cabalText)
                , hpTarballHash = tarballHash
                }
  where
    missing what = Left ("cannot lock " ++ prettyShow (packageId elab) ++ ": the plan lacks " ++ what)
    checkRepo repo
        | repoName repo == hackageRepoName = Right ()
        | otherwise = Left ("cannot lock " ++ prettyShow (packageId elab) ++ ": unknown repository " ++ unRepoName (repoName repo))

-- | The metadata revision of a planned package's @.cabal@ file, from the
-- @x-revision@ field Hackage adds to a revised file. A file without it is
-- revision 0.
--
-- This and 'automaticFlags' are what the lock reads of a planned
-- package's file. A plan node carries @Cabal-syntax@'s description of it,
-- not the package model ("Distribution.Client.ProjectPlanning.Types"), so
-- they read the description, as the model reads the same fields
-- ('Latti.Package.packageRevision', 'Latti.Package.packageFlags').
revisionOf :: ElaboratedConfiguredPackage -> Int
revisionOf =
    fromMaybe 0
        . (readMaybe =<<)
        . lookup "x-revision"
        . customFieldsPD
        . packageDescription
        . elabGPkgDescription

-- | The flags the solver chose: the assignment restricted to the flags the
-- package declares automatic. Manual flags are not the resolution's choice.
automaticFlags :: ElaboratedConfiguredPackage -> FlagAssignment
automaticFlags elab =
    mkFlagAssignment
        [ (name, value)
        | (name, value) <- unFlagAssignment (elabFlagAssignment elab)
        , name `elem` automatic
        ]
  where
    automatic = [flagName f | f <- genPackageFlags (elabGPkgDescription elab), not (flagManual f)]

-- | A workspace package's directory, relative to the project root, with @/@ as
-- the separator on every platform and @.@ for the root itself.
projectRelative :: FilePath -> FilePath -> FilePath
projectRelative root dir =
    case splitDirectories relative of
        [] -> "."
        parts -> intercalate "/" (filter (/= ".") parts `orElse` ["."])
  where
    relative
        | isRelative dir = normalise dir
        | otherwise = makeRelative (normalise root) (normalise dir)
    orElse [] d = d
    orElse xs _ = xs

-------------------------------------------------------------------------------
-- Comparing
-------------------------------------------------------------------------------

-- | What differs from the old lock to the new one, one line per change:
-- header fields first, then packages by name. A package whose only change
-- is its version is one line (@~ text 2.1.1 -> 2.1.2@). Empty when nothing
-- differs.
lockChanges :: Lock -> Lock -> [String]
lockChanges old new =
    header "compiler" (prettyShow (lockCompiler old)) (prettyShow (lockCompiler new))
        ++ header "platforms" (platforms old) (platforms new)
        ++ header "index-state" (prettyShow (lockIndexState old)) (prettyShow (lockIndexState new))
        ++ concatMap package (Map.keys (Map.union (byName old) (byName new)))
  where
    platforms = intercalate ", " . map prettyShow . lockPlatforms
    header name a b
        | a == b = []
        | otherwise = [name ++ ": " ++ orNone a ++ " -> " ++ orNone b]
    orNone s = if null s then "(none)" else s

    byName lock =
        Map.fromListWith
            (flip (++))
            [(pkgName pid, [(pkgVersion pid, lp)]) | (pid, lp) <- Map.toList (lockPackages lock)]

    package name = case (Map.findWithDefault [] name (byName old), Map.findWithDefault [] name (byName new)) of
        ([(va, a)], [(vb, b)]) -> changed (va /= vb) (prettyShow name ++ " " ++ prettyShow va ++ versionChange va vb) a b
        (as, bs) ->
            [ "- " ++ prettyShow name ++ " " ++ prettyShow v
            | (v, _) <- as
            , v `notElem` map fst bs
            ]
                ++ [ "+ " ++ prettyShow name ++ " " ++ prettyShow v
                   | (v, _) <- bs
                   , v `notElem` map fst as
                   ]
                ++ concat
                    [ changed False (prettyShow name ++ " " ++ prettyShow v) a b
                    | (v, a) <- as
                    , Just b <- [lookup v bs]
                    ]
    versionChange va vb
        | va == vb = ""
        | otherwise = " -> " ++ prettyShow vb

    -- One line for a package present in both locks, if anything changed. A
    -- new version has a new pin, so a pin is reported only when the version
    -- stayed.
    changed moved label a b
        | not moved && null details = []
        | otherwise = ["~ " ++ label ++ concatMap (", " ++) details]
      where
        details =
            [ change
            | lpSource a /= lpSource b
            , Just change <- [sourceChange]
            ]
                ++ [ "flags " ++ showFlags (lpFlags a) ++ " -> " ++ showFlags (lpFlags b)
                   | lpFlags a /= lpFlags b
                   ]
                ++ [ "for " ++ showFor (lpFor a) ++ " -> " ++ showFor (lpFor b)
                   | lpFor a /= lpFor b
                   ]
        sourceChange
            | moved && sourceKind (lpSource a) == sourceKind (lpSource b) = Nothing
            | showSource (lpSource a) == showSource (lpSource b) = Just "pin changed"
            | otherwise = Just ("source " ++ showSource (lpSource a) ++ " -> " ++ showSource (lpSource b))
    sourceKind :: LockedSource -> Int
    sourceKind (SourcePath _) = 0
    sourceKind (SourceHackage _) = 1
    sourceKind (SourceGit _ _) = 2
    sourceKind (SourceTarball _ _) = 3
    showFlags f = orNone (showFlagAssignment f)
    showFor = intercalate "; " . map renderNamespace . Set.toAscList
    showSource (SourcePath p) = "path " ++ p
    showSource (SourceHackage pin) = "hackage revision " ++ show (hpRevision pin)
    showSource (SourceGit url c) = "git " ++ url ++ " " ++ gitCommitHex c
    showSource (SourceTarball url _) = "url " ++ url
