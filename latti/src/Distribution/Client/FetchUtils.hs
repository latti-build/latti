-----------------------------------------------------------------------------
-----------------------------------------------------------------------------
{-# LANGUAGE RecordWildCards #-}
-----------------------------------------------------------------------------
-----------------------------------------------------------------------------
{-# LANGUAGE ScopedTypeVariables #-}

-- |
-- Module      :  Distribution.Client.FetchUtils
-- Copyright   :  (c) David Himmelstrup 2005
--                    Duncan Coutts 2011
-- License     :  BSD-like
--
-- Stability   :  provisional
-- Portability :  portable
--
-- Functions for fetching packages
module Distribution.Client.FetchUtils (
    -- * fetching packages
    fetchPackage,
    checkFetched,

    -- ** specifically for repo packages
    checkRepoTarballFetched,
    fetchRepoTarball,
    verifyFetchedTarballs,

) where

import Distribution.Pretty (prettyShow)
import Latti.Logger (Logger, logDebug, logWarn)

import Distribution.Client.Types.PackageLocation
    ( PackageLocation(..),
      FetchedSource(..) )
import Distribution.Client.Types.Repo
    ( Repo(..),
      LocalRepo(..) )

import Distribution.Client.GlobalFlags (
    RepoContext (..),
 )
import Distribution.Client.Utils (
    ProgressPhase (..),
    progressMessage,
 )
import Distribution.Package (
    PackageId,
    packageName,
    packageVersion,
 )

import qualified Control.Exception.Safe as Safe
import System.Directory (
    createDirectoryIfMissing,
    doesFileExist,
    getFileSize,
 )
import System.FilePath (
    (<.>),
    (</>),
 )

import Control.Exception (SomeException)
import Control.Monad (forM)
import qualified Hackage.Security.Client as Sec
import qualified Hackage.Security.Util.Checked as Sec
import qualified Hackage.Security.Util.Path as Sec

-- ------------------------------------------------------------

-- * Actually fetch things

-- ------------------------------------------------------------

-- | Checks if the package has already been fetched (or does not need
-- fetching) and if so returns where its source is on disk.
checkFetched ::
    PackageLocation ->
    IO (Maybe FetchedSource)
checkFetched loc = case loc of
    LocalUnpackedPackage dir ->
        return (Just (SourceDirectory dir))
    RepoTarballPackage repo pkgid ->
        fmap SourceTarball <$> checkRepoTarballFetched repo pkgid

-- | Like 'checkFetched' but for the specific case of a 'RepoTarballPackage'.
checkRepoTarballFetched :: Repo -> PackageId -> IO (Maybe FilePath)
checkRepoTarballFetched repo pkgid = do
    let file = packageFile repo pkgid
    exists <- doesFileExist file
    if exists
        then return (Just file)
        else return Nothing

verifyFetchedTarballs ::
    Logger ->
    RepoContext ->
    Repo ->
    [PackageId] ->
    IO
        [ Either
            (Repo, PackageId) -- Verified
            (Repo, PackageId) -- unverified)
        ]
verifyFetchedTarballs logger repoCtxt repo pkgids =
    -- Establish the context once per repo (see #10110), this codepath is important
    -- to be fast as it can happen when no other building happens.
    let establishContext k =
            case repo of
                RepoSecure{} ->
                    repoContextWithSecureRepo repoCtxt repo $ \repoSecure ->
                        Sec.withIndex repoSecure $ \callbacks -> k (Just callbacks)
                _ -> k Nothing
     in do
            establishContext $ \mCallbacks ->
                forM pkgids $ \pkgid -> do
                    let file = packageFile repo pkgid
                    res <- verifyFetchedTarball logger file mCallbacks pkgid
                    return $ if res then Left (repo, pkgid) else Right (repo, pkgid)

verifyFetchedTarball :: Logger -> FilePath -> Maybe Sec.IndexCallbacks -> PackageId -> IO Bool
verifyFetchedTarball logger file mCallbacks pkgid =
    let
        handleError :: IO Bool -> IO Bool
        handleError act = do
            res <- Safe.try act
            case res of
                Left e -> logWarn logger ("Error verifying fetched tarball " ++ file ++ ", will redownload: " ++ show (e :: SomeException)) >> pure False
                Right b -> pure b
     in
        handleError $ do
            exists <- doesFileExist file
            if not exists
                then return True -- if the file does not exist, it vacuously passes validation, since it will be downloaded as necessary with what we will then check is a valid hash.
                else case mCallbacks of
                    -- a secure repo has hashes we can compare against to confirm this is the correct file.
                    Just callbacks ->
                        let warnAndFail s = logWarn logger ("Fetched tarball " ++ file ++ " does not match server, will redownload: " ++ s) >> return False
                         in -- the do block in parens is due to dealing with the checked exceptions mechanism.
                            ( do
                                fileInfo <- Sec.indexLookupFileInfo callbacks pkgid
                                sz <- Sec.FileLength . fromInteger <$> getFileSize file
                                if sz /= Sec.fileInfoLength (Sec.trusted fileInfo)
                                    then warnAndFail "file length mismatch"
                                    else do
                                        res <- Sec.compareTrustedFileInfo (Sec.trusted fileInfo) <$> Sec.computeFileInfo (Sec.Path file :: Sec.Path Sec.Absolute)
                                        if res
                                            then pure True
                                            else warnAndFail "file hash mismatch"
                            )
                                `Sec.catchChecked` (\(e :: Sec.InvalidPackageException) -> warnAndFail (show e))
                                `Sec.catchChecked` (\(e :: Sec.VerificationError) -> warnAndFail (show e))
                    _ -> pure True

-- | Fetch a package if we don't have it already.
fetchPackage ::
    Logger ->
    RepoContext ->
    PackageLocation ->
    IO FetchedSource
fetchPackage logger repoCtxt loc = case loc of
    LocalUnpackedPackage dir ->
        return (SourceDirectory dir)
    RepoTarballPackage repo pkgid ->
        SourceTarball <$> fetchRepoTarball logger repoCtxt repo pkgid

-- | Fetch a repo package if we don't have it already.
fetchRepoTarball :: Logger -> RepoContext -> Repo -> PackageId -> IO FilePath
fetchRepoTarball logger' repoCtxt repo pkgid = do
    fetched <- doesFileExist (packageFile repo pkgid)
    if fetched
        then do
            logDebug logger $ prettyShow pkgid ++ " has already been downloaded."
            return (packageFile repo pkgid)
        else do
            progressMessage logger ProgressDownloading (prettyShow pkgid)
            res <- downloadRepoPackage
            progressMessage logger ProgressDownloaded (prettyShow pkgid)
            return res
  where
    -- whether we download or not is non-deterministic
    logger = logger'

    downloadRepoPackage :: IO FilePath
    downloadRepoPackage = case repo of
        RepoLocalNoIndex{} -> return (packageFile repo pkgid)
        RepoSecure{} -> repoContextWithSecureRepo repoCtxt repo $ \rep -> do
            let dir = packageDir repo pkgid
                path = packageFile repo pkgid
            createDirectoryIfMissing True dir
            Sec.uncheckClientErrors $ do
                logDebug logger ("Writing " ++ path)
                Sec.downloadPackage' rep pkgid path
            return path

-- ------------------------------------------------------------

-- * Async fetch wrapper utilities

-- ------------------------------------------------------------


-- ------------------------------------------------------------

-- * Path utilities

-- ------------------------------------------------------------

-- | Generate the full path to the locally cached copy of
-- the tarball for a given @PackageIdentifier@.
packageFile :: Repo -> PackageId -> FilePath
packageFile repo pkgid =
    packageDir repo pkgid
        </> prettyShow pkgid
            <.> "tar.gz"

-- | Generate the full path to the directory where the local cached copy of
-- the tarball for a given @PackageIdentifier@ is stored.
packageDir :: Repo -> PackageId -> FilePath
packageDir (RepoLocalNoIndex (LocalRepo _ dir _) _) _pkgid = dir
packageDir repo pkgid =
    repoLocalDir repo
        </> prettyShow (packageName pkgid)
        </> prettyShow (packageVersion pkgid)
