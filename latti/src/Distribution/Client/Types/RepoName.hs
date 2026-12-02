{-# LANGUAGE DeriveGeneric #-}

module Distribution.Client.Types.RepoName (
    RepoName (..),
) where

import qualified Data.Binary as Binary
import Distribution.Pretty (Pretty (..))

import GHC.Generics (Generic)
import qualified Text.PrettyPrint as Disp

-- $setup
-- >>> import Distribution.Parsec

-- | Repository name.
--
-- May be used as path segment.
newtype RepoName = RepoName {unRepoName :: String}
    deriving (Eq, Generic, Ord, Show)


instance Pretty RepoName where
    pretty = Disp.text . unRepoName

-- The serialised form planning keeps a configured unit in ("Latti.Unit.Kept"):
-- the generic one.
instance Binary.Binary RepoName
