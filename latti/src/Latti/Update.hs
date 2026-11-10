-- | @latti update@: bring the package index up to date.
--
-- The secure-repository branch of cabal-install's @CmdUpdate@. latti's only
-- repository is hackage.haskell.org through hackage-security (see
-- 'Distribution.Client.ProjectConfig.defaultProjectConfig'), so the other
-- branches are not carried over. The index lives in latti's own package
-- cache ("Latti.Directories").
module Latti.Update (
    updateIndex,
) where

import Control.Monad (when)
import Data.Time (getCurrentTime)
import System.Directory (setModificationTime)
import System.FilePath ((<.>))

import Distribution.Client.GlobalFlags (RepoContext (..))
import Distribution.Client.IndexUtils (
    Index (..),
    currentIndexTimestamp,
    indexBaseName,
    updateRepoIndexCache,
    writeIndexTimestamp,
 )
import Distribution.Client.IndexUtils.IndexState (RepoIndexState (..))
import Distribution.Client.IndexUtils.Timestamp (Timestamp (NoTimestamp))
import Distribution.Client.Types.Repo (RemoteRepo (..), Repo (..), repoName)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Utils (die')
import Latti.DerivedIndex (extendDerivedIndex)
import Latti.IndexByVersion (updateIndexByVersion)
import Latti.Logger (Logger, logInfo, logWarn, quieter)
import qualified Hackage.Security.Client as Sec

import Control.Exception (IOException, catch, displayException)

-- | Update the index of every repository in the context to the latest
-- state.
updateIndex :: Logger -> RepoContext -> IO ()
updateIndex logger repoCtxt = mapM_ update (repoContextRepos repoCtxt)
  where
    update repo = case repo of
        RepoSecure{} -> repoContextWithSecureRepo repoCtxt repo $ \repoSecure -> do
            let index = RepoIndex repoCtxt repo
                quiet = quieter logger
            -- NB: This may be a NoTimestamp if we've never updated before
            currentTs <- currentIndexTimestamp quiet index
            -- NB: always update the timestamp, even if we didn't actually
            -- download anything
            writeIndexTimestamp index IndexStateHead

            updated <- do
                ce <-
                    if repoContextIgnoreExpiry repoCtxt
                        then Just <$> getCurrentTime
                        else return Nothing
                Sec.uncheckClientErrors $ Sec.checkForUpdates repoSecure ce

            let rname = prettyShow (remoteRepoName (repoRemote repo))
            case updated of
                Sec.NoUpdates -> do
                    now <- getCurrentTime
                    setModificationTime (indexBaseName repo <.> "tar") now
                        `catch` \e ->
                            logWarn logger $
                                "Could not set modification time of index tarball -- "
                                    ++ displayException (e :: IOException)
                    logInfo logger $ "Package list of " ++ rname ++ " is up to date."
                Sec.HasUpdates -> do
                    updateRepoIndexCache logger index
                    logInfo logger $ "Package list of " ++ rname ++ " has been updated."

            -- Whether or not anything was downloaded: a store that is missing
            -- or behind the index is extended either way.
            extendDerivedIndex logger index
            -- And the index by version, which planning from a lock reads.
            updateIndexByVersion logger index

            newTs <- currentIndexTimestamp quiet index
            when (currentTs /= NoTimestamp && newTs /= currentTs)
                $ logInfo logger
                $ "The index-state moved from " ++ prettyShow currentTs ++ " to " ++ prettyShow newTs ++ "."
        _ ->
            die' $
                "latti update: repository " ++ prettyShow (repoName repo) ++ " is not a secure remote repository."
