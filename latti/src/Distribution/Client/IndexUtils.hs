{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}

-- |
-- Module      :  Distribution.Client.IndexUtils
-- Copyright   :  (c) Duncan Coutts 2008
-- License     :  BSD-like
--
-- Stability   :  provisional
-- Portability :  portable
--
-- Extra utils related to the package indexes.
module Distribution.Client.IndexUtils (
    getIndexFileAge,
    getInstalledPackages,
    indexBaseName,
    Configure.getInstalledPackagesMonitorFiles,
    getSourcePackages,
    getSourcePackagesMonitorFiles,
    TotalIndexState,
    getSourcePackagesAtIndexState,
    ActiveRepos,
    filterSkippedActiveRepos,
    applyStrategy,
    addIndex,
    deprecationAwareStrategy,
    Index (..),
    RepoIndexState (..),
    PackageEntry (..),
    updateRepoIndexCache,
    readIndexCache,
    Cache (..),
    IndexCacheEntry (..),
    indexFile,
    cacheFile,
    updatePackageIndexCacheFile,
    writeIndexTimestamp,
    currentIndexTimestamp,

    -- * preferred-versions utilities
    preferredVersions,
    isPreferredVersions,
    parsePreferredVersionsWarnings,
    PreferredVersionsParseError (..),
) where

import System.Directory (createDirectoryIfMissing)
import Distribution.Parsec (eitherParsec, simpleParsec)
import Distribution.Pretty (prettyShow)

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Index as Tar
import Distribution.Client.IndexUtils.ActiveRepos
import Distribution.Client.IndexUtils.IndexState
import Distribution.Client.IndexUtils.Timestamp
import Distribution.Client.Types.PackageLocation
    ( PackageLocation(..) )
import Distribution.Client.Types.Repo
    ( Repo(..),
      LocalRepo(..),
      RemoteRepo(..),
      repoName,
      isRepoRemote )
import Distribution.Client.Types.RepoName ( RepoName(..) )
import Distribution.Client.Types.SourcePackageDb
    ( SourcePackageDb(..) )
import Latti.BuildTools (desugarBuildTools)
import Latti.Logger (Logger, logDebug, logWarn, quieter)

import Distribution.Client.GlobalFlags (
    RepoContext (..),
 )
import Distribution.Client.ProjectConfig (
    CabalFileParseError,
    readSourcePackageCabalFile',
 )
import Distribution.Package (
    Package (..),
    PackageId,
    PackageIdentifier (..),
    packageName,
 )
import Distribution.PackageDescription (
    GenericPackageDescription (..),
    PackageDescription (..),
    emptyPackageDescription,
 )
import Distribution.Simple.Compiler
import qualified Distribution.Simple.Configure as Configure (
    getInstalledPackages,
    getInstalledPackagesMonitorFiles,
 )
import Distribution.Simple.PackageIndex (InstalledPackageIndex)
import Distribution.Simple.Program (
    ProgramDb,
 )
import Distribution.Simple.Utils (
    dieWithException, fromUTF8LBS
   )
import Distribution.Types.Dependency
import Distribution.Types.PackageName (PackageName)
import Distribution.Version (
    Version,
    VersionRange,
    intersectVersionRanges,
    mkVersion,
 )

import Distribution.PackageDescription.Flat (
    parseGenericPackageDescription,
    parseGenericPackageDescriptionMaybe,
 )
import qualified Distribution.PackageDescription.Flat as PackageDesc.Parse

import Distribution.Solver.Types.PackageIndex (PackageIndex)
import qualified Distribution.Solver.Types.PackageIndex as PackageIndex
import Distribution.Solver.Types.SourcePackage

import qualified Codec.Compression.GZip as GZip
import Control.Exception
import qualified Data.ByteString.Char8 as BSS
import Data.ByteString.Lazy (ByteString)
import qualified Data.ByteString.Lazy as BS
import Data.Either (
    partitionEithers,
    rights,
 )
import Data.List (isPrefixOf, isSuffixOf, stripPrefix)
import qualified Data.Map as Map
import qualified Data.Set as Set
import Data.Time (diffUTCTime, getCurrentTime)
import Data.Time.Clock.POSIX (posixDayLength)
import Distribution.Utils.Generic (fstOf3)
import Distribution.Utils.ModTime (getModTime)
import Distribution.Utils.Structured (Structured (..), nominalStructure, structuredDecodeFileOrFail, structuredEncodeFile)
import System.Directory (doesFileExist, getModificationTime, listDirectory)
import System.FilePath (
    takeDirectory,
    takeFileName,
    (<.>),
    (</>),
 )
import qualified System.FilePath as FilePath
import System.IO
import System.IO.Error (isDoesNotExistError)
import System.IO.Unsafe (unsafeInterleaveIO)

import Control.DeepSeq (NFData (..), force)
import Control.Exception.Safe (catchIO)
import Control.Monad (unless, when)
import Data.Binary (Binary (..), Word32)
import Data.Foldable (for_)
import Data.Map.Strict (Map)
import Data.Maybe (catMaybes, fromMaybe, isNothing)
import Data.Traversable (for)
import Data.Word (Word8)
import Distribution.Client.Errors
import GHC.Generics (Generic)
import qualified Hackage.Security.Client as Sec
import qualified Hackage.Security.Util.Some as Sec

-- | Reduced-logger version of 'Configure.getInstalledPackages'
getInstalledPackages ::
    Logger ->
    Compiler ->
    PackageDBStackCWD ->
    ProgramDb ->
    IO InstalledPackageIndex
getInstalledPackages logger comp packageDbs progdb =
    Configure.getInstalledPackages logger' comp Nothing (coercePackageDBStack packageDbs) progdb
  where
    logger' = quieter logger

-- | Get filename base (i.e. without file extension) for index-related files
--
-- /Secure/ cabal repositories use a new extended & incremental
-- @01-index.tar@. In order to avoid issues resulting from clobbering
-- new/old-style index data, we save them locally to different names.
--
-- Example: Use @indexBaseName repo <.> "tar.gz"@ to compute the 'FilePath' of the
-- @00-index.tar.gz@/@01-index.tar.gz@ file.
indexBaseName :: Repo -> FilePath
indexBaseName repo = repoLocalDir repo </> fn
  where
    fn = case repo of
        RepoSecure{} -> "01-index"
        RepoLocalNoIndex{} -> "noindex"

------------------------------------------------------------------------
-- Reading the source package index
--

-- Note: 'data IndexState' is defined in
-- "Distribution.Client.IndexUtils.Timestamp" to avoid import cycles

-- | 'IndexStateInfo' contains meta-information about the resulting
-- filtered 'Cache' 'after applying 'filterCache' according to a
-- requested 'IndexState'.
data IndexStateInfo = IndexStateInfo
    { isiMaxTime :: !Timestamp
    -- ^ 'Timestamp' of maximum/latest 'Timestamp' in the current
    -- filtered view of the cache.
    --
    -- The following property holds
    --
    -- > filterCache (IndexState (isiMaxTime isi)) cache == (cache, isi)
    , isiHeadTime :: !Timestamp
    -- ^ 'Timestamp' equivalent to 'IndexStateHead', i.e. the latest
    -- known 'Timestamp'; 'isiHeadTime' is always greater or equal to
    -- 'isiMaxTime'.
    }

emptyStateInfo :: IndexStateInfo
emptyStateInfo = IndexStateInfo NoTimestamp NoTimestamp

-- | Filters a 'Cache' according to an 'IndexState'
-- specification. Also returns 'IndexStateInfo' describing the
-- resulting index cache.
--
-- Note: 'filterCache' is idempotent in the 'Cache' value
filterCache :: RepoIndexState -> Cache -> (Cache, IndexStateInfo)
filterCache IndexStateHead cache = (cache, IndexStateInfo{..})
  where
    isiMaxTime = cacheHeadTs cache
    isiHeadTime = cacheHeadTs cache
filterCache (IndexStateTime ts0) cache0 = (cache, IndexStateInfo{..})
  where
    cache = Cache{cacheEntries = ents, cacheHeadTs = isiMaxTime}
    isiHeadTime = cacheHeadTs cache0
    isiMaxTime = maximumTimestamp (map cacheEntryTimestamp ents)
    ents = filter ((<= ts0) . cacheEntryTimestamp) (cacheEntries cache0)

-- | Read a repository index from disk, from the local files specified by
-- a list of 'Repo's.
--
-- All the 'SourcePackage's are marked as having come from the appropriate
-- 'Repo'.
--
-- This is a higher level wrapper used internally in cabal-install.
getSourcePackages :: Logger -> RepoContext -> IO SourcePackageDb
getSourcePackages logger repoCtxt =
    fstOf3 <$> getSourcePackagesAtIndexState logger repoCtxt Nothing Nothing

-- | Variant of 'getSourcePackages' which allows getting the source
-- packages at a particular 'IndexState'.
--
-- Current choices are either the latest (aka HEAD), or the index as
-- it was at a particular time.
--
-- Returns also the total index where repositories'
-- RepoIndexState's are not HEAD. This is used in v2-freeze.
getSourcePackagesAtIndexState ::
    Logger ->
    RepoContext ->
    Maybe TotalIndexState ->
    Maybe ActiveRepos ->
    IO (SourcePackageDb, TotalIndexState, ActiveRepos)
getSourcePackagesAtIndexState logger repoCtxt _ _
    | null (repoContextRepos repoCtxt) = do
        -- In the test suite, we routinely don't have any remote package
        -- servers, so don't bleat about it
        logWarn logger $
            "No remote package servers have been specified. Usually "
                ++ "you would have one specified in the config file."
        return
            ( SourcePackageDb
                { packageIndex = mempty
                , packagePreferences = mempty
                , packageBlocks = mempty
                }
            , headTotalIndexState
            , ActiveRepos []
            )
getSourcePackagesAtIndexState logger repoCtxt mb_idxState mb_activeRepos = do
    let describeState IndexStateHead = "most recent state"
        describeState (IndexStateTime time) = "historical state as of " ++ prettyShow time

    pkgss <- for (repoContextRepos repoCtxt) $ \r -> do
        let rname :: RepoName
            rname = repoName r

        logDebug logger ("Reading available packages of " ++ unRepoName rname ++ "...")

        idxState <- case mb_idxState of
            Just totalIdxState -> do
                let idxState = lookupIndexState rname totalIdxState
                logDebug logger $
                    "Using "
                        ++ describeState idxState
                        ++ " as explicitly requested (via command line / project configuration)"
                return idxState
            Nothing -> do
                mb_idxState' <- readIndexTimestamp logger (RepoIndex repoCtxt r)
                case mb_idxState' of
                    Nothing -> do
                        logDebug logger "Using most recent state (could not read timestamp file)"
                        return IndexStateHead
                    Just idxState -> do
                        logDebug logger $
                            "Using "
                                ++ describeState idxState
                                ++ " specified from most recent latti update"
                        return idxState

        unless (idxState == IndexStateHead) $
            case r of
                RepoLocalNoIndex{} -> logWarn logger "index-state ignored for file+noindex repositories"
                RepoSecure{} -> pure ()

        let idxState' = case r of
                RepoSecure{} -> idxState
                _ -> IndexStateHead

        (pis, deps, isi, blocks) <- readRepoIndex logger repoCtxt r idxState'

        case idxState' of
            IndexStateHead -> do
                logDebug logger ("index-state(" ++ unRepoName rname ++ ") = " ++ prettyShow (isiHeadTime isi))
                return ()
            IndexStateTime ts0 ->
                -- isiMaxTime is the latest timestamp in the filtered view returned by
                -- `readRepoIndex` above. It is always true that isiMaxTime is less or
                -- equal to a requested IndexStateTime. When `isiMaxTime isi /= ts0` (or
                -- equivalently `isiMaxTime isi < ts0`) it means that ts0 falls between
                -- two timestamps in the index.
                when (isiMaxTime isi /= ts0) $
                    let commonMsg =
                            "There is no index-state for '"
                                ++ unRepoName rname
                                ++ "' exactly at the requested timestamp ("
                                ++ prettyShow ts0
                                ++ "). "
                     in if isNothing $ timestampToUTCTime (isiMaxTime isi)
                            then
                                logWarn logger $
                                    commonMsg
                                        ++ "Also, there are no index-states before the one requested, so the repository '"
                                        ++ unRepoName rname
                                        ++ "' will be empty."
                            else
                                logDebug logger $
                                    commonMsg
                                        ++ "Falling back to the previous index-state that exists: "
                                        ++ prettyShow (isiMaxTime isi)
        pure
            RepoData
                { rdRepoName = rname
                , rdTimeStamp = isiMaxTime isi
                , rdIndex = pis
                , rdPreferences = deps
                , rdBlocks = blocks
                }

    let activeRepos :: ActiveRepos
        activeRepos = fromMaybe defaultActiveRepos mb_activeRepos

    pkgss' <- case organizeByRepos activeRepos rdRepoName pkgss of
        Right x -> return x
        Left err -> logWarn logger err >> return (map (,CombineStrategyMerge) pkgss)

    let activeRepos' :: ActiveRepos
        activeRepos' =
            ActiveRepos
                [ ActiveRepo (rdRepoName rd) strategy
                | (rd, strategy) <- pkgss'
                ]

    let totalIndexState :: TotalIndexState
        totalIndexState =
            makeTotalIndexState IndexStateHead $
                Map.fromList
                    [ (n, IndexStateTime ts)
                    | (RepoData n ts _idx _prefs _blocks, _strategy) <- pkgss'
                    , -- e.g. file+noindex have nullTimestamp as their timestamp
                    ts /= NoTimestamp
                    ]

    let pkgs :: PackageIndex (SourcePackage PackageLocation)
        pkgs = foldl' (\acc (rd, s) -> addIndex acc (rdIndex rd, rdPreferences rd, s)) mempty pkgss'

    -- Note: preferences combined without using CombineStrategy
    let prefs :: Map PackageName VersionRange
        prefs =
            Map.fromListWith
                intersectVersionRanges
                [ (name, range)
                | (RepoData _n _ts _idx prefs' _blocks, _strategy) <- pkgss'
                , Dependency name range _ <- prefs'
                ]

    _ <- evaluate pkgs
    _ <- evaluate prefs
    _ <- evaluate totalIndexState
    return
        ( SourcePackageDb
            { packageIndex = pkgs
            , packagePreferences = prefs
            , packageBlocks = Map.fromList [(rdRepoName rd, rdBlocks rd) | (rd, _strategy) <- pkgss']
            }
        , totalIndexState
        , activeRepos'
        )

-- auxiliary data used in getSourcePackagesAtIndexState
data RepoData = RepoData
    { rdRepoName :: RepoName
    , rdTimeStamp :: Timestamp
    , rdIndex :: PackageIndex (SourcePackage PackageLocation)
    , rdPreferences :: [Dependency]
    , rdBlocks :: Map PackageId BlockNo
    }

-- | Fold one package index into an accumulator according to a 'CombineStrategy'.
--
-- This is the per-repository step used by 'getSourcePackagesAtIndexState' when
-- building the combined 'PackageIndex' from multiple repositories.
applyStrategy ::
    Package pkg =>
    PackageIndex pkg ->
    (PackageIndex pkg, CombineStrategy) ->
    PackageIndex pkg
applyStrategy acc (_, CombineStrategySkip) = acc
applyStrategy acc (idx, CombineStrategyMerge) = PackageIndex.merge acc idx
applyStrategy acc (idx, CombineStrategyOverride) = PackageIndex.override acc idx

-- | Fold one package index and its preferred-versions into an accumulator
-- according to a 'CombineStrategy'.
--
-- Like 'applyStrategy', but for 'CombineStrategyOverride' consults the
-- repo's @preferred-versions@ via 'deprecationAwareStrategy': if all
-- versions of a package are deprecated in the override repo, merge
-- semantics are used for that package instead of override semantics.
addIndex ::
    Package pkg =>
    PackageIndex pkg ->
    (PackageIndex pkg, [Dependency], CombineStrategy) ->
    PackageIndex pkg
addIndex acc (idx, prefs, CombineStrategyOverride) =
    PackageIndex.overrideOrMerge (deprecationAwareStrategy idx prefsByPkg) acc idx
  where
    prefsByPkg =
        Map.fromListWith
            intersectVersionRanges
            [(name, range) | Dependency name range _ <- prefs]
addIndex acc (idx, _, s) = applyStrategy acc (idx, s)

-- | Per-package override-or-merge decision for a 'CombineStrategyOverride' repo.
--
-- Returns 'PackageIndex.Merge' when every version of the package in the
-- override index is deprecated (i.e. excluded by the repo's
-- @preferred-versions@), so that versions from earlier repos remain visible.
-- Returns 'PackageIndex.Override' otherwise.
deprecationAwareStrategy ::
    Package pkg =>
    PackageIndex pkg ->
    Map PackageName VersionRange ->
    PackageName ->
    PackageIndex.OverrideOrMerge
deprecationAwareStrategy idx prefsByPkg pkgname
    | Just pkgPrefs <- Map.lookup pkgname prefsByPkg
    , null $ PackageIndex.lookupDependency idx pkgname pkgPrefs =
        PackageIndex.Merge
    | otherwise = PackageIndex.Override

-- | Read a repository index from disk, from the local file specified by
-- the 'Repo'.
--
-- All the 'SourcePackage's are marked as having come from the given 'Repo'.
--
-- This is a higher level wrapper used internally in cabal-install.
readRepoIndex ::
    Logger ->
    RepoContext ->
    Repo ->
    RepoIndexState ->
    IO (PackageIndex (SourcePackage PackageLocation), [Dependency], IndexStateInfo, Map PackageId BlockNo)
readRepoIndex logger repoCtxt repo idxState =
    handleNotFound $ do
        ret@(_, _, isi, _) <-
            readPackageIndexCacheFile
                logger
                mkAvailablePackage
                (RepoIndex repoCtxt repo)
                idxState
        when (isRepoRemote repo) $ do
            warnIfIndexIsOld =<< getIndexFileAge repo
            dieIfRequestedIdxIsNewer isi
        pure ret
  where
    mkAvailablePackage (NormalPackage pkgid pkgdesc pkgtxt _) =
        SourcePackage
            { srcpkgPackageId = pkgid
            , srcpkgDescription = pkgdesc
            , srcpkgSource = RepoTarballPackage repo pkgid
            , srcpkgDescrOverride = Just pkgtxt
            }

    handleNotFound action = catchIO action $ \e ->
        if isDoesNotExistError e
            then do
                case repo of
                    RepoSecure{..} -> logWarn logger $ exceptionMessageCabalInstall $ MissingPackageList repoRemote
                    RepoLocalNoIndex local _ ->
                        logWarn logger $
                            "Error during construction of file+noindex "
                                ++ unRepoName (localRepoName local)
                                ++ " repository index: "
                                ++ show e
                return (mempty, mempty, emptyStateInfo, mempty)
            else ioError e

    isOldThreshold :: Double
    isOldThreshold = 15 -- days
    warnIfIndexIsOld dt = do
        when (dt >= isOldThreshold) $ case repo of
            RepoSecure{..} -> logWarn logger $ warnOutdatedPackageList repoRemote dt
            RepoLocalNoIndex{} -> return ()

    dieIfRequestedIdxIsNewer isi =
        let latestTime = isiHeadTime isi
         in case idxState of
                IndexStateTime t -> when (t > latestTime) $ case repo of
                    RepoSecure{..} ->
                        dieWithException $ UnusableIndexState repoRemote latestTime t
                    RepoLocalNoIndex{} -> return ()
                IndexStateHead -> pure ()

    warnOutdatedPackageList repoRemote dt =
        "The package list for '"
            ++ unRepoName (remoteRepoName repoRemote)
            ++ "' is "
            ++ shows (floor dt :: Int) " days old.\nRun "
            ++ "'latti update' to get the latest list of available packages."

-- | Return the age of the index file in days (as a Double).
getIndexFileAge :: Repo -> IO Double
getIndexFileAge repo = do
    t0 <- getModificationTime $ indexBaseName repo <.> "tar"
    t1 <- getCurrentTime
    return $ realToFrac (t1 `diffUTCTime` t0) / realToFrac posixDayLength

-- | A set of files (or directories) that can be monitored to detect when
-- there might have been a change in the source packages.
getSourcePackagesMonitorFiles :: [Repo] -> [FilePath]
getSourcePackagesMonitorFiles repos =
    concat
        [ [ indexBaseName repo <.> "cache"
          , indexBaseName repo <.> "timestamp"
          ]
        | repo <- repos
        ]

-- | It is not necessary to call this, as the cache will be updated when the
-- index is read normally. However you can do the work earlier if you like.
updateRepoIndexCache :: Logger -> Index -> IO ()
updateRepoIndexCache logger index =
    whenCacheOutOfDate index $ updatePackageIndexCacheFile logger index

whenCacheOutOfDate :: Index -> IO () -> IO ()
whenCacheOutOfDate index action = do
    exists <- doesFileExist $ cacheFile index
    if not exists
        then action
        else
            if localNoIndex index
                then return () -- TODO: don't update cache for file+noindex repositories
                else do
                    indexTime <- getModTime $ indexFile index
                    cacheTime <- getModTime $ cacheFile index
                    when (indexTime > cacheTime) action

localNoIndex :: Index -> Bool
localNoIndex (RepoIndex _ (RepoLocalNoIndex{})) = True
localNoIndex _ = False

------------------------------------------------------------------------
-- Reading the index file
--

-- | An index entry: a package, with its @.cabal@ file and the block of the
-- index tarball it came from.
data PackageEntry
    = NormalPackage PackageId GenericPackageDescription ByteString BlockNo

instance Package PackageEntry where
    packageId (NormalPackage pkgid _ _ _) = pkgid

------------------------------------------------------------------------
-- Filename and parsers for 'preferred-versions' file.
--

-- | Expected name of the 'preferred-versions' file.
--
-- Contains special constraints, such as a preferred version of a package
-- or deprecations of certain package versions.
--
-- Expected format:
--
-- @
-- binary > 0.9.0.0 || < 0.9.0.0
-- text == 1.2.1.0
-- @
preferredVersions :: FilePath
preferredVersions = "preferred-versions"

-- | Does the given filename match with the expected name of 'preferred-versions'?
isPreferredVersions :: FilePath -> Bool
isPreferredVersions = (== preferredVersions) . takeFileName

-- | Parse `preferred-versions` file, ignoring any parse failures.
--
-- To obtain parse errors, use 'parsePreferredVersionsWarnings'.
parsePreferredVersions :: ByteString -> [Dependency]
parsePreferredVersions = rights . parsePreferredVersionsWarnings

-- | Parser error of the `preferred-versions` file.
data PreferredVersionsParseError = PreferredVersionsParseError
    { preferredVersionsParsecError :: String
    -- ^ Parser error to show to a user.
    , preferredVersionsOriginalDependency :: String
    -- ^ Original input that produced the parser error.
    }
    deriving (Eq, Generic, Ord, Read, Show)

-- | Parse `preferred-versions` file, collecting parse errors that can be shown
-- in error messages.
parsePreferredVersionsWarnings ::
    ByteString ->
    [Either PreferredVersionsParseError Dependency]
parsePreferredVersionsWarnings =
    map parsePreference
        . filter (not . isPrefixOf "--")
        . lines
        . fromUTF8LBS
  where
    parsePreference :: String -> Either PreferredVersionsParseError Dependency
    parsePreference s = case eitherParsec s of
        Left err ->
            Left $
                PreferredVersionsParseError
                    { preferredVersionsParsecError = err
                    , preferredVersionsOriginalDependency = s
                    }
        Right dep -> Right dep

------------------------------------------------------------------------
-- Reading and updating the index cache
--

-- | A lazy unfolder for lookup operations which return the current
-- value and (possibly) the next key
lazyUnfold :: (k -> IO (v, Maybe k)) -> k -> IO [(k, v)]
lazyUnfold step = goLazy . Just
  where
    goLazy s = unsafeInterleaveIO (go s)

    go Nothing = return []
    go (Just k) = do
        (v, mk') <- step k
        vs' <- goLazy mk'
        return ((k, v) : vs')

-- | Which index do we mean?
data Index
    = -- | The main index for the specified repository
      RepoIndex RepoContext Repo

indexFile :: Index -> FilePath
indexFile (RepoIndex _ctxt repo) = indexBaseName repo <.> "tar"

cacheFile :: Index -> FilePath
cacheFile (RepoIndex _ctxt repo) = indexBaseName repo <.> "cache"

timestampFile :: Index -> FilePath
timestampFile (RepoIndex _ctxt repo) = indexBaseName repo <.> "timestamp"

updatePackageIndexCacheFile :: Logger -> Index -> IO ()
updatePackageIndexCacheFile logger index = do
    logDebug logger ("Updating index cache file " ++ cacheFile index ++ " ...")
    withIndexEntries logger index callback callbackNoIndex
  where
    callback entries = do
        let !maxTs = maximumTimestamp (map cacheEntryTimestamp entries)
            cache =
                Cache
                    { cacheHeadTs = maxTs
                    , cacheEntries = entries
                    }
        writeIndexCache index cache
        logDebug logger
            ( "Index cache updated to index-state "
                ++ prettyShow (cacheHeadTs cache)
            )

    callbackNoIndex entries = do
        writeNoIndexCache index $ NoIndexCache entries
        logDebug logger "Index cache updated"

-- | Read the index (for the purpose of building a cache)
--
-- The callback is provided with list of cache entries, which is guaranteed to
-- be lazily constructed. This list must ONLY be used in the scope of the
-- callback; when the callback is terminated the file handle to the index will
-- be closed and further attempts to read from the list will result in (pure)
-- I/O exceptions.
--
-- In the construction of the index for a secure repo we take advantage of the
-- index built by the @hackage-security@ library to avoid reading the @.tar@
-- file as much as possible (we need to read it only to extract preferred
-- versions). This helps performance, but is also required for correctness:
-- the new @01-index.tar.gz@ may have multiple versions of preferred-versions
-- files, and 'parsePackageIndex' does not correctly deal with that (see #2956);
-- by reading the already-built cache from the security library we will be sure
-- to only read the latest versions of all files.
--
-- TODO: It would be nicer if we actually incrementally updated @cabal@'s
-- cache, rather than reconstruct it from zero on each update. However, this
-- would require a change in the cache format.
withIndexEntries ::
    Logger ->
    Index ->
    ([IndexCacheEntry] -> IO a) ->
    ([NoIndexCacheEntry] -> IO a) ->
    IO a
withIndexEntries _ (RepoIndex repoCtxt repo@RepoSecure{}) callback _ =
    repoContextWithSecureRepo repoCtxt repo $ \repoSecure ->
        Sec.withIndex repoSecure $ \Sec.IndexCallbacks{..} -> do
            -- Incrementally (lazily) read all the entries in the tar file in order,
            -- including all revisions, not just the last revision of each file
            indexEntries <- lazyUnfold indexLookupEntry (Sec.directoryFirst indexDirectory)
            callback
                [ cacheEntry
                | (dirEntry, indexEntry) <- indexEntries
                , cacheEntry <- toCacheEntries dirEntry indexEntry
                ]
  where
    toCacheEntries ::
        Sec.DirectoryEntry ->
        Sec.Some Sec.IndexEntry ->
        [IndexCacheEntry]
    toCacheEntries dirEntry (Sec.Some sie) =
        case Sec.indexEntryPathParsed sie of
            Nothing -> [] -- skip unrecognized file
            Just (Sec.IndexPkgMetadata _pkgId) -> [] -- skip metadata
            Just (Sec.IndexPkgCabal pkgId) ->
                force
                    [CachePackageId pkgId blockNo timestamp]
            Just (Sec.IndexPkgPrefs _pkgName) ->
                force
                    [ CachePreference dep blockNo timestamp
                    | dep <- parsePreferredVersions (Sec.indexEntryContent sie)
                    ]
      where
        blockNo = Sec.directoryEntryBlockNo dirEntry
        timestamp =
            epochTimeToTimestamp $
                Sec.indexEntryTime sie
withIndexEntries logger (RepoIndex _repoCtxt (RepoLocalNoIndex (LocalRepo name localDir _) _cacheDir)) _ callback = do
    dirContents <- listDirectory localDir
    let contentSet = Set.fromList dirContents

    entries <- handle handler $ fmap catMaybes $ for dirContents $ \file -> do
        case isTarGz file of
            Nothing
                | isPreferredVersions file -> do
                    contents <- BS.readFile (localDir </> file)
                    let versionPreferencesParsed = parsePreferredVersionsWarnings contents
                    let (warnings, versionPreferences) = partitionEithers versionPreferencesParsed
                    unless (null warnings) $ do
                        logWarn logger $
                            "withIndexEntries: failed to parse some entries of \"preferred-versions\" found at: "
                                ++ (localDir </> file)
                        for_ warnings $ \err -> do
                            logWarn logger $ "* \"" ++ preferredVersionsOriginalDependency err
                            logWarn logger $ "Parser Error: " ++ preferredVersionsParsecError err
                    return $ Just $ NoIndexCachePreference versionPreferences
                | otherwise -> do
                    unless (takeFileName file == "noindex.cache" || ".cabal" `isSuffixOf` file)
                        $ logDebug logger
                        $ "Skipping " ++ file
                    return Nothing
            Just pkgid | cabalPath `Set.member` contentSet -> do
                contents <- BSS.readFile (localDir </> cabalPath)
                for (parseGenericPackageDescriptionMaybe contents) $ \gpd ->
                    return (CacheGPD (desugarBuildTools gpd) contents)
              where
                cabalPath = prettyShow pkgid ++ ".cabal"
            Just pkgId -> do
                let tarFile = localDir </> file
                -- check for the right named .cabal file in the compressed tarball
                tarGz <- BS.readFile tarFile
                let tar = GZip.decompress tarGz
                    entries = Tar.read tar
                    expectFilename = prettyShow pkgId FilePath.</> prettyShow (packageName pkgId) ++ ".cabal"

                tarballPackageDescription <-
                    Tar.foldEntries
                        (readCabalEntry tarFile expectFilename)
                        (pure Nothing)
                        (handleTarFormatError tarFile)
                        entries
                case tarballPackageDescription of
                    Just ce -> return (Just ce)
                    Nothing -> dieWithException $ CannotReadCabalFile expectFilename tarFile

    let (prefs, gpds) =
            partitionEithers $
                map
                    ( \case
                        NoIndexCachePreference deps -> Left deps
                        CacheGPD gpd _ -> Right gpd
                    )
                    entries

    logDebug logger $ "Entries in file+noindex repository " ++ unRepoName name
    for_ gpds $ \gpd ->
        logDebug logger $ "- " ++ prettyShow (package $ Distribution.PackageDescription.packageDescription gpd)
    unless (null prefs) $ do
        logDebug logger $ "Preferred versions in file+noindex repository " ++ unRepoName name
        for_ (concat prefs) $ \pref ->
            logDebug logger ("* " ++ prettyShow pref)

    callback entries
  where
    handler :: IOException -> IO a
    handler e = dieWithException $ ErrorUpdatingIndex (unRepoName name) e

    isTarGz :: FilePath -> Maybe PackageIdentifier
    isTarGz fp = do
        pfx <- stripSuffix ".tar.gz" fp
        simpleParsec pfx

    stripSuffix sfx str = fmap reverse (stripPrefix (reverse sfx) (reverse str))

    handleTarFormatError :: FilePath -> Tar.FormatError -> IO (Maybe NoIndexCacheEntry)
    handleTarFormatError tarFile formatError = do
        -- This is printed at warning-level because malformed `.tar.gz`s in
        -- indexes are unexpected and we want users to tell us about them.
        logWarn logger $
            "Failed to parse "
                <> tarFile
                <> ": "
                <> displayException formatError
        pure Nothing

    -- look for `expectFilename` inside the tarball
    readCabalEntry ::
        FilePath ->
        FilePath ->
        Tar.Entry ->
        IO (Maybe NoIndexCacheEntry) ->
        IO (Maybe NoIndexCacheEntry)
    readCabalEntry tarFile expectFilename entry previous' = do
        previous <- previous'
        case previous of
            Just _entry -> pure previous
            Nothing -> do
                if expectFilename /= Tar.entryPath entry
                    then pure Nothing
                    else case Tar.entryContent entry of
                        Tar.NormalFile contents _fileSize -> do
                            let bytes = BS.toStrict contents
                            maybePackageDescription ::
                                Either CabalFileParseError GenericPackageDescription <-
                                -- Warnings while parsing `.cabal` files are only shown in
                                -- verbose mode because people are allowed to upload packages
                                -- with warnings to Hackage (and we may _add_ warnings by
                                -- shipping new versions of Cabal). You probably don't care
                                -- if there's a warning in some random package in your
                                -- transitive dependency tree, as long as it's not causing
                                -- issues. If it is causing issues, you can add `-v` to see
                                -- the warnings!
                                try $ readSourcePackageCabalFile' (logDebug logger) expectFilename bytes
                            case maybePackageDescription of
                                Left exception -> do
                                    -- Here we show the _failure_ to parse the `.cabal` file as
                                    -- a warning. This will impact which versions/packages are
                                    -- available in your index, so users should know!
                                    logWarn logger $ "In " <> tarFile <> ": " <> displayException exception
                                    pure Nothing
                                Right genericPackageDescription ->
                                    pure $ Just $ CacheGPD genericPackageDescription bytes
                        _ -> pure Nothing
-- | Read package data from a repository.
-- Throws IOException if any arise while accessing the index
-- (unless the repo is local+no-index) and dies if the cache
-- is corrupted and cannot be regenerated correctly.
readPackageIndexCacheFile ::
    Package pkg =>
    Logger ->
    (PackageEntry -> pkg) ->
    Index ->
    RepoIndexState ->
    IO (PackageIndex pkg, [Dependency], IndexStateInfo, Map PackageId BlockNo)
readPackageIndexCacheFile logger mkPkg index idxState
    | localNoIndex index = do
        cache0 <- readNoIndexCache logger index
        (pkgs, prefs) <- packageNoIndexFromCache mkPkg cache0
        pure (pkgs, prefs, emptyStateInfo, mempty)
    | otherwise = do
        (cache, isi) <- getIndexCache logger index idxState
        indexHnd <- openFile (indexFile index) ReadMode
        (pkgs, deps, blocks) <- packageIndexFromCache mkPkg indexHnd cache
        pure (pkgs, deps, isi, blocks)

-- | Read 'Cache' and 'IndexStateInfo' from the repository index file.
-- Throws IOException if any arise (e.g. the index or its cache are missing).
-- Dies if the index cache is corrupted and cannot be regenerated correctly.
getIndexCache :: Logger -> Index -> RepoIndexState -> IO (Cache, IndexStateInfo)
getIndexCache logger index idxState =
    filterCache idxState <$> readIndexCache logger index

packageIndexFromCache ::
    Package pkg =>
    (PackageEntry -> pkg) ->
    Handle ->
    Cache ->
    IO (PackageIndex pkg, [Dependency], Map PackageId BlockNo)
packageIndexFromCache mkPkg hnd cache = do
    (pkgs, prefs, blocks) <- packageListFromCache mkPkg hnd cache
    pkgIndex <- evaluate $ PackageIndex.fromList pkgs
    return (pkgIndex, prefs, blocks)

packageNoIndexFromCache ::
    forall pkg.
    Package pkg =>
    (PackageEntry -> pkg) ->
    NoIndexCache ->
    IO (PackageIndex pkg, [Dependency])
packageNoIndexFromCache mkPkg cache = do
    let (pkgs, prefs) = packageListFromNoIndexCache
    pkgIndex <- evaluate $ PackageIndex.fromList pkgs
    pure (pkgIndex, prefs)
  where
    packageListFromNoIndexCache :: ([pkg], [Dependency])
    packageListFromNoIndexCache = foldr go mempty (noIndexCacheEntries cache)

    go :: NoIndexCacheEntry -> ([pkg], [Dependency]) -> ([pkg], [Dependency])
    go (CacheGPD gpd bs) (pkgs, prefs) =
        let pkgId = package $ Distribution.PackageDescription.packageDescription gpd
         in (mkPkg (NormalPackage pkgId gpd (BS.fromStrict bs) 0) : pkgs, prefs)
    go (NoIndexCachePreference deps) (pkgs, prefs) =
        (pkgs, deps ++ prefs)

-- | Read package list
--
-- The result package releases and preference entries are guaranteed
-- to be unique. With them comes the tar block of each release's entry, the
-- revision the masking below keeps, which is what the derived index
-- ("Latti.Hackage.Store") is keyed by.
--
-- Note: 01-index.tar is an append-only index and therefore contains
-- all .cabal edits and preference-updates. The masking happens
-- here, i.e. the semantics that later entries in a tar file mask
-- earlier ones is resolved in this function.
packageListFromCache ::
    (PackageEntry -> pkg) ->
    Handle ->
    Cache ->
    IO ([pkg], [Dependency], Map PackageId BlockNo)
packageListFromCache mkPkg hnd Cache{..} = accum mempty mempty mempty cacheEntries
  where
    accum !srcpkgs !prefs !blocks [] = return (Map.elems srcpkgs, Map.elems prefs, blocks)
    accum srcpkgs prefs blocks (CachePackageId pkgid blockno _ : entries) = do
        -- Given the cache entry, make a package index entry.
        -- The magic here is that we use lazy IO to read the .cabal file
        -- from the index tarball if it turns out that we need it.
        -- Most of the time we only need the package id.
        ~(pkg, pkgtxt) <- unsafeInterleaveIO $ do
            pkgtxt <- getEntryContent blockno
            pkg <- readPackageDescription pkgid pkgtxt
            return (pkg, pkgtxt)

        let srcpkg = mkPkg (NormalPackage pkgid pkg pkgtxt blockno)
        accum (Map.insert pkgid srcpkg srcpkgs) prefs (Map.insert pkgid blockno blocks) entries
    accum srcpkgs prefs blocks (CachePreference pref@(Dependency pn _ _) _ _ : entries) =
        accum srcpkgs (Map.insert pn pref prefs) blocks entries

    getEntryContent :: BlockNo -> IO ByteString
    getEntryContent blockno = do
        entry <- Tar.hReadEntry hnd blockno
        case Tar.entryContent entry of
            Tar.NormalFile content _size -> return content
            _ -> interror "unexpected tar entry type"

    readPackageDescription :: PackageIdentifier -> ByteString -> IO GenericPackageDescription
    readPackageDescription pkgid content =
        case snd $ PackageDesc.Parse.runParseResult $ parseGenericPackageDescription $ BS.toStrict content of
            Right gpd -> return (desugarBuildTools gpd)
            Left (Just specVer, _) | specVer >= mkVersion [2, 2] -> return (dummyPackageDescription specVer)
            Left _ -> interror "failed to parse .cabal file"
      where
        dummyPackageDescription :: Version -> GenericPackageDescription
        dummyPackageDescription specVer =
            GenericPackageDescription
                { packageDescription =
                    emptyPackageDescription
                        { package = pkgid
                        , synopsis = dummySynopsis
                        }
                , gpdScannedVersion = Just specVer -- tells index scanner to skip this file.
                , genPackageFlags = []
                , condLibrary = Nothing
                , condSubLibraries = []
                , condForeignLibs = []
                , condExecutables = []
                , condTestSuites = []
                , condBenchmarks = []
                }

        dummySynopsis = "<could not be parsed due to unsupported CABAL spec-version>"

    interror :: String -> IO a
    interror msg =
        dieWithException $ InternalError msg

------------------------------------------------------------------------
-- Index cache data structure --

-- | Read a repository cache from the filesystem
--
-- If a corrupted index cache is detected this function regenerates
-- the index cache and then reattempt to read the index once (and
-- 'dieWithException's if it fails again).
readIndexCache :: Logger -> Index -> IO Cache
readIndexCache logger index = do
    cacheOrFail <- readIndexCache' index
    case cacheOrFail of
        Left msg -> do
            logWarn logger $
                concat
                    [ "Parsing the index cache failed ("
                    , msg
                    , "). "
                    , "Trying to regenerate the index cache..."
                    ]

            updatePackageIndexCacheFile logger index

            either (dieWithException . CorruptedIndexCache) (return . hashConsCache) =<< readIndexCache' index
        Right res -> return (hashConsCache res)

-- | Read a no-index repository cache from the filesystem
--
-- If a corrupted index cache is detected this function regenerates
-- the index cache and then reattempts to read the index once (and
-- 'dieWithException's if it fails again). Throws IOException if any arise.
readNoIndexCache :: Logger -> Index -> IO NoIndexCache
readNoIndexCache logger index = do
    cacheOrFail <- readNoIndexCache' logger index
    case cacheOrFail of
        Left msg -> do
            logWarn logger $
                concat
                    [ "Parsing the index cache for repo \""
                    , unRepoName (repoName repo)
                    , "\" failed ("
                    , msg
                    , "). "
                    , "Trying to regenerate the index cache..."
                    ]

            updatePackageIndexCacheFile logger index

            either (dieWithException . CorruptedIndexCache) return =<< readNoIndexCache' logger index

        -- we don't hash cons local repository cache, they are hopefully small
        Right res -> return res
  where
    RepoIndex _ctxt repo = index

-- | Read the 'Index' cache from the filesystem. Throws IO exceptions
-- if any arise and returns Left on invalid input.
readIndexCache' :: Index -> IO (Either String Cache)
readIndexCache' index = structuredDecodeFileOrFail (cacheFile index)

readNoIndexCache' :: Logger -> Index -> IO (Either String NoIndexCache)
readNoIndexCache' logger index = do
    exists <- doesFileExist (cacheFile index)
    if exists
        then structuredDecodeFileOrFail (cacheFile index)
        else updatePackageIndexCacheFile logger index >> readNoIndexCache' logger index

-- | Write the 'Index' cache to the filesystem
writeIndexCache :: Index -> Cache -> IO ()
writeIndexCache index cache = structuredEncodeFile (cacheFile index) cache

writeNoIndexCache :: Index -> NoIndexCache -> IO ()
writeNoIndexCache index cache = do
    let path = cacheFile index
    createDirectoryIfMissing True (takeDirectory path)
    structuredEncodeFile path cache

-- | Write the 'IndexState' to the filesystem
writeIndexTimestamp :: Index -> RepoIndexState -> IO ()
writeIndexTimestamp index st =
    writeFile (timestampFile index) (prettyShow st)

-- | Read out the "current" index timestamp, i.e., what
-- timestamp you would use to revert to this version.
--
-- Note: this is not the same as 'readIndexTimestamp'!
-- This resolves HEAD to the index's 'isiHeadTime', i.e.
-- the index latest known timestamp.
--
-- Return NoTimestamp if the index has never been updated.
currentIndexTimestamp :: Logger -> Index -> IO Timestamp
currentIndexTimestamp logger index = do
    mb_is <- readIndexTimestamp logger index
    case mb_is of
        -- If the index timestamp file specifies an index state time, use that
        Just (IndexStateTime ts) ->
            return ts
        -- Otherwise used the head time as stored in the index cache
        _otherwise ->
            fmap (isiHeadTime . snd) (getIndexCache logger index IndexStateHead)
                `catchIO` \e ->
                    if isDoesNotExistError e
                        then return NoTimestamp
                        else ioError e

-- | Read the 'IndexState' from the filesystem
readIndexTimestamp :: Logger -> Index -> IO (Maybe RepoIndexState)
readIndexTimestamp logger index =
    fmap simpleParsec (readFile (timestampFile index))
        `catchIO` \e ->
            if isDoesNotExistError e
                then return Nothing
                else do
                    logWarn logger $ "Warning: could not read current index timestamp: " ++ displayException e
                    return Nothing

-- | Optimise sharing of equal values inside 'Cache'
--
-- c.f. https://en.wikipedia.org/wiki/Hash_consing
hashConsCache :: Cache -> Cache
hashConsCache cache0 =
    cache0{cacheEntries = go mempty mempty (cacheEntries cache0)}
  where
    -- TODO/NOTE:
    --
    -- If/when we redo the binary serialisation via e.g. CBOR and we
    -- are able to use incremental decoding, we may want to move the
    -- hash-consing into the incremental deserialisation, or
    -- alternatively even do something like
    -- http://cbor.schmorp.de/value-sharing
    --
    go _ _ [] = []
    -- for now we only optimise only CachePackageIds since those
    -- represent the vast majority
    go !pns !pvs (CachePackageId pid bno ts : rest) =
        CachePackageId pid' bno ts : go pns' pvs' rest
      where
        !pid' = PackageIdentifier pn' pv'
        (!pn', !pns') = mapIntern pn pns
        (!pv', !pvs') = mapIntern pv pvs
        PackageIdentifier pn pv = pid
    go pns pvs (x : xs) = x : go pns pvs xs

    mapIntern :: Ord k => k -> Map.Map k k -> (k, Map.Map k k)
    mapIntern k m = maybe (k, Map.insert k k m) (,m) (Map.lookup k m)

-- | Cabal caches various information about the Hackage index
data Cache = Cache
    { cacheHeadTs :: Timestamp
    -- ^ maximum/latest 'Timestamp' among 'cacheEntries'; unless the
    -- invariant of 'cacheEntries' being in chronological order is
    -- violated, this corresponds to the last (seen) 'Timestamp' in
    -- 'cacheEntries'
    , cacheEntries :: [IndexCacheEntry]
    }
    deriving (Generic, Show)

instance NFData Cache where
    rnf = rnf . cacheEntries

-- | Cache format for 'file+noindex' repositories
newtype NoIndexCache = NoIndexCache
    { noIndexCacheEntries :: [NoIndexCacheEntry]
    }
    deriving (Generic, Show)

instance NFData NoIndexCache where
    rnf = rnf . noIndexCacheEntries

-- | Tar files are block structured with 512 byte blocks. Every header and file
-- content starts on a block boundary.
type BlockNo = Word32 -- Tar.TarEntryOffset

data IndexCacheEntry
    = CachePackageId PackageId !BlockNo !Timestamp
    | CachePreference Dependency !BlockNo !Timestamp
    deriving (Eq, Generic, Show)

data NoIndexCacheEntry
    = CacheGPD GenericPackageDescription !BSS.ByteString
    | NoIndexCachePreference [Dependency]
    deriving (Eq, Generic, Show)

instance NFData IndexCacheEntry where
    rnf (CachePackageId pkgid _ _) = rnf pkgid
    rnf (CachePreference dep _ _) = rnf dep

instance NFData NoIndexCacheEntry where
    rnf (CacheGPD gpd bs) = rnf gpd `seq` rnf bs
    rnf (NoIndexCachePreference dep) = rnf dep

cacheEntryTimestamp :: IndexCacheEntry -> Timestamp
cacheEntryTimestamp (CachePreference _ _ ts) = ts
cacheEntryTimestamp (CachePackageId _ _ ts) = ts

----------------------------------------------------------------------------
-- new binary 01-index.cache format

instance Binary Cache
instance Binary IndexCacheEntry
instance Binary NoIndexCache

instance Structured Cache
instance Structured IndexCacheEntry
instance Structured NoIndexCache

-- | We need to save only .cabal file contents
instance Binary NoIndexCacheEntry where
    put (CacheGPD _ bs) = do
        put (0 :: Word8)
        put bs
    put (NoIndexCachePreference dep) = do
        put (1 :: Word8)
        put dep

    get = do
        t :: Word8 <- get
        case t of
            0 -> do
                bs <- get
                case parseGenericPackageDescriptionMaybe bs of
                    Just gpd -> return (CacheGPD (desugarBuildTools gpd) bs)
                    Nothing -> fail "Failed to parse GPD"
            1 -> do
                NoIndexCachePreference <$> get
            _ -> fail "Failed to parse NoIndexCacheEntry"

instance Structured NoIndexCacheEntry where
    structure = nominalStructure

