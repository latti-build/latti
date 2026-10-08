{-# LANGUAGE DeriveGeneric #-}

module Distribution.Client.Types.RepoName (
    RepoName (..),
) where

import Distribution.Parsec (Parsec (..))
import Distribution.Pretty (Pretty (..))

import Control.DeepSeq (NFData)
import Data.Binary (Binary)
import Data.Char (isAlpha, isAlphaNum)
import qualified Distribution.Compat.CharParsing as P
import Distribution.Utils.Structured (Structured)
import GHC.Generics (Generic)
import qualified Text.PrettyPrint as Disp

-- $setup
-- >>> import Distribution.Parsec

-- | Repository name.
--
-- May be used as path segment.
newtype RepoName = RepoName {unRepoName :: String}
    deriving (Eq, Generic, Ord, Show)

instance Binary RepoName
instance Structured RepoName
instance NFData RepoName

instance Pretty RepoName where
    pretty = Disp.text . unRepoName

-- |
--
-- >>> simpleParsec "hackage.haskell.org" :: Maybe RepoName
-- Just (RepoName {unRepoName = "hackage.haskell.org"})
--
-- >>> simpleParsec "0123" :: Maybe RepoName
-- Nothing
instance Parsec RepoName where
    parsec = RepoName <$> parser
      where
        parser = (:) <$> lead <*> rest
        lead = P.satisfy (\c -> isAlpha c || c == '_' || c == '-' || c == '.')
        rest = P.munch (\c -> isAlphaNum c || c == '_' || c == '-' || c == '.')
