{-# LANGUAGE ConstraintKinds #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE InstanceSigs #-}

-----------------------------------------------------------------------------

-- Module      :  Distribution.Client.Errors
-- Copyright   :  Suganya Arun
-- License     :  BSD3
-- Portability :  portable

-- A collection of Exception Types in the Cabal-Install library package

module Distribution.Client.Errors (
    CabalInstallException (..),
    exceptionMessageCabalInstall,
) where

import Distribution.Client.IndexUtils.Timestamp
import qualified Distribution.Client.Types.Repo as Repo
import qualified Distribution.Client.Types.RepoName as RepoName

import Distribution.Pretty
import Distribution.Simple.Utils
import Network.URI

import Control.Exception (Exception (..), IOException)

data CabalInstallException
    = CannotReadCabalFile FilePath FilePath
    | ErrorUpdatingIndex FilePath IOException
    | InternalError FilePath
    | PhaseRunSolverErr String
    | WGetServerError FilePath String
    | Couldn'tEstablishHttpConnection
    | StatusParseFail URI String
    | UnknownHttpTransportSpecified String [String]
    | Can'tDownloadPackagesOffline [String]
    | Can'tWriteMultipleTarballs
    | CorruptedIndexCache String
    | UnusableIndexState Repo.RemoteRepo Timestamp Timestamp
    | MissingPackageList Repo.RemoteRepo
    deriving Show


exceptionMessageCabalInstall :: CabalInstallException -> String
exceptionMessageCabalInstall e = case e of
    CannotReadCabalFile expect file ->
        "Failed to read "
            ++ expect
            ++ " from archive "
            ++ file
    ErrorUpdatingIndex name ioe -> "Error while updating index for " ++ name ++ " repository " ++ show ioe
    InternalError msg ->
        "internal error when reading package index: "
            ++ msg
            ++ "The package index or index cache is probably "
            ++ "corrupt. Running latti update might fix it."
    PhaseRunSolverErr msg -> msg
    WGetServerError programPath resp ->
        "'"
            ++ programPath
            ++ "' exited with an error:\n"
            ++ resp
    Couldn'tEstablishHttpConnection ->
        "Couldn't establish HTTP connection. "
            ++ "Possible cause: HTTP proxy server is down."
    StatusParseFail uri r ->
        "Failed to download "
            ++ show uri
            ++ " : "
            ++ "No Status Code could be parsed from response: "
            ++ r
    UnknownHttpTransportSpecified name str ->
        "Unknown HTTP transport specified: "
            ++ name
            ++ ". The supported transports are "
            ++ intercalate
                ", "
                str
    Can'tDownloadPackagesOffline notFetched ->
        "Can't download packages in offline mode. "
            ++ "Must download the following packages to proceed:\n"
            ++ intercalate ", " notFetched
            ++ "\nTry using 'cabal fetch'."
    Can'tWriteMultipleTarballs -> "Can't write multiple tarballs to standard output!"
    CorruptedIndexCache str -> str
    UnusableIndexState repoRemote maxFound requested ->
        "Latest known index-state for '"
            ++ RepoName.unRepoName (Repo.remoteRepoName repoRemote)
            ++ "' ("
            ++ prettyShow maxFound
            ++ ") is older than the requested index-state ("
            ++ prettyShow requested
            ++ ").\nRun 'latti update' or set the index-state to a value at or before "
            ++ prettyShow maxFound
            ++ "."
    MissingPackageList repoRemote ->
        "The package list for '"
            ++ RepoName.unRepoName (Repo.remoteRepoName repoRemote)
            ++ "' does not exist. Run 'latti update' to download it."

-- | Thrown where it happens and rendered once, at the top (DESIGN.md §13).
instance Exception CabalInstallException where
    displayException = exceptionMessageCabalInstall
