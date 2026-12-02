{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE DeriveGeneric #-}
{-# OPTIONS_GHC -Wno-orphans #-}

module Distribution.Client.Types.Repo (
    -- * Remote repository
    RemoteRepo (..),
    emptyRemoteRepo,

    -- * Local repository (no-index)
    LocalRepo (..),
    localRepoCacheKey,

    -- * Repository
    Repo (..),
    repoName,
    isRepoRemote,

) where


import qualified Data.Binary as Binary
import Network.URI (URI (..), nullURI, parseURIReference, uriToString)

import Distribution.Simple.Utils (toUTF8BS)

import Distribution.Client.HashValue (hashValue, showHashValue, truncateHash)

import qualified Data.ByteString.Lazy.Char8 as LBS

import Distribution.Client.Types.RepoName

import GHC.Generics (Generic)

-------------------------------------------------------------------------------
-- Remote repository
-------------------------------------------------------------------------------

data RemoteRepo = RemoteRepo
    { remoteRepoName :: RepoName
    , remoteRepoURI :: URI
    , remoteRepoRootKeys :: [String]
    -- ^ Root key IDs (for bootstrapping)
    , remoteRepoKeyThreshold :: Int
    -- ^ Threshold for verification during bootstrapping
    }
    deriving (Eq, Generic, Ord, Show)


-- | Construct a partial 'RemoteRepo' value to fold the field parser list over.
emptyRemoteRepo :: RepoName -> RemoteRepo
emptyRemoteRepo name = RemoteRepo name nullURI [] 0


-------------------------------------------------------------------------------
-- Local repository
-------------------------------------------------------------------------------

-- | /no-index/ style local repositories.
--
-- https://github.com/haskell/cabal/issues/6359
data LocalRepo = LocalRepo
    { localRepoName :: RepoName
    , localRepoPath :: FilePath
    , localRepoSharedCache :: Bool
    }
    deriving (Eq, Generic, Ord, Show)


-- | Calculate a cache key for local-repo.
--
-- For remote repositories we just use name, but local repositories may
-- all be named "local", so we add a bit of `localRepoPath` into the
-- mix.
localRepoCacheKey :: LocalRepo -> String
localRepoCacheKey local = unRepoName (localRepoName local) ++ "-" ++ hashPart
  where
    hashPart =
        showHashValue
            $ truncateHash 8
            $ hashValue
            $ LBS.fromStrict
            $ toUTF8BS
            $ localRepoPath local

-------------------------------------------------------------------------------
-- Any repository
-------------------------------------------------------------------------------

-- | Different kinds of repositories
--
-- NOTE: It is important that this type remains serializable.
data Repo
    = -- | Local repository, without index.
      --
      -- https://github.com/haskell/cabal/issues/6359
      RepoLocalNoIndex
        { repoLocal :: LocalRepo
        , repoLocalDir :: FilePath
        }
    | -- | Secure remote repositories, accessed through hackage-security.
      -- The only kind of remote repository: cabal-install's unsecured
      -- 00-index repositories are not supported.
      --
      -- TODO: Not all access to a secure repo goes through the hackage-security
      -- library currently; code paths that do not still make use of the
      -- 'repoRemote' and 'repoLocalDir' fields directly.
      RepoSecure
        { repoRemote :: RemoteRepo
        , repoLocalDir :: FilePath
        }
    deriving (Eq, Generic, Ord, Show)


-- | Check if this is a remote repo
isRepoRemote :: Repo -> Bool
isRepoRemote RepoLocalNoIndex{} = False
isRepoRemote RepoSecure{} = True


repoName :: Repo -> RepoName
repoName (RepoLocalNoIndex r _) = localRepoName r
repoName (RepoSecure r _) = remoteRepoName r

-------------------------------------------------------------------------------

-- * Windows utils

-------------------------------------------------------------------------------

-- The serialised form planning keeps a configured unit in ("Latti.Unit.Kept"):
-- the generic one.
instance Binary.Binary Repo
instance Binary.Binary LocalRepo

-- The URI as text: @network-uri@ gives it no serialised form.
instance Binary.Binary RemoteRepo where
    put (RemoteRepo name uri keys threshold) = Binary.put (name, uriToString id uri "", keys, threshold)
    get = do
        (name, uri, keys, threshold) <- Binary.get
        case parseURIReference uri of
            Just parsed -> return (RemoteRepo name parsed keys threshold)
            Nothing -> fail ("not a URI: " ++ uri)
