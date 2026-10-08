{-# OPTIONS_GHC -Wno-orphans #-}

-----------------------------------------------------------------------------

-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Client.Tar
-- Copyright   :  (c) 2007 Bjorn Bringert,
--                    2008 Andrea Vezzosi,
--                    2008-2009 Duncan Coutts
-- License     :  BSD3
--
-- Maintainer  :  duncan@community.haskell.org
-- Portability :  portable
--
-- Reading, writing and manipulating \"@.tar@\" archive files.
module Distribution.Client.Tar (
    -- * @tar.gz@ operations
    createTarGzFile,
    extractTarGzFile,

    -- * Other local utils
    buildTreeRefTypeCode,
    buildTreeSnapshotTypeCode,
    isBuildTreeRefTypeCode,
    filterEntries,
    filterEntriesM,
    entriesToList,
) where

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Check as Tar
import qualified Codec.Archive.Tar.Entry as Tar
import qualified Codec.Compression.GZip as GZip
import qualified Data.ByteString.Lazy as BS
import qualified Distribution.Client.GZipUtils as GZipUtils

import Control.Applicative (Alternative (..))
-- for foldEntries...
import Control.Exception (Exception, SomeException (..), throw)

--

-- * High level operations

extractTarGzFile ::
    -- | Destination directory
    FilePath ->
    -- | Expected subdir (to check for tarbombs)
    FilePath ->
    -- | Tarball
    FilePath ->
    IO ()
extractTarGzFile dir expected tar =
    Tar.unpackAndCheck
        ( \x ->
            SomeException
                <$> Tar.checkEntryTarbomb expected x
                    <|> SomeException
                <$> Tar.checkEntrySecurity x
        )
        dir
        . Tar.read
        . GZipUtils.maybeDecompress
        =<< BS.readFile tar

createTarGzFile ::
    -- | Full Tarball path
    FilePath ->
    -- | Base directory
    FilePath ->
    -- | Directory to archive, relative to base dir
    FilePath ->
    IO ()
createTarGzFile tar base dir =
    BS.writeFile tar . GZip.compress =<< Tar.write' =<< Tar.pack' base [dir]

-- | Type code for the local build tree reference entry type. We don't use the
-- symbolic link entry type because it allows only 100 ASCII characters for the
-- path.
buildTreeRefTypeCode :: Tar.TypeCode
buildTreeRefTypeCode = 'C'

-- | Type code for the local build tree snapshot entry type.
buildTreeSnapshotTypeCode :: Tar.TypeCode
buildTreeSnapshotTypeCode = 'S'

-- | Is this a type code for a build tree reference?
isBuildTreeRefTypeCode :: Tar.TypeCode -> Bool
isBuildTreeRefTypeCode typeCode
    | typeCode == buildTreeRefTypeCode || typeCode == buildTreeSnapshotTypeCode = True
    | otherwise = False

filterEntries :: (Tar.Entry -> Bool) -> Tar.Entries e -> Tar.Entries e
filterEntries p =
    Tar.foldEntries
        (\e es -> if p e then Tar.Next e es else es)
        Tar.Done
        Tar.Fail

filterEntriesM ::
    Monad m =>
    (Tar.Entry -> m Bool) ->
    Tar.Entries e ->
    m (Tar.Entries e)
filterEntriesM p =
    Tar.foldEntries
        ( \entry rest -> do
            keep <- p entry
            xs <- rest
            if keep
                then return (Tar.Next entry xs)
                else return xs
        )
        (return Tar.Done)
        (return . Tar.Fail)

entriesToList :: Exception e => Tar.Entries e -> [Tar.Entry]
entriesToList = Tar.foldEntries (:) [] throw
