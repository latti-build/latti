{-# LANGUAGE OverloadedStrings #-}

-- | The path rule of the package model (DESIGN.md §2): a path to a source
-- of the package is below the package's directory, never absolute and
-- never climbing out of it; a search directory of the C compiler or the
-- linker is one of the package's, or a directory of the system.
--
-- A path is read the same on every platform: @/@ and @\\@ both separate
-- segments, and a drive (@C:@) makes a path absolute, as on Windows.
module Latti.Package.Path
  ( PathError (..)
  , packagePath
  , sourceFile
  , searchDir
  ) where

import qualified Data.ByteString as B
import qualified Data.ByteString.Short as SBS

import Latti.Package (PackagePath (..), SearchDir (..), SourceFile (..))

data PathError
  = -- | Rooted elsewhere: at the root of a file system or a drive.
    Absolute
  | -- | Climbs out of the package with @..@.
    Climbs
  deriving (Eq, Show)

-- | A path below the package, from its spelling. Empty and @.@ segments
-- are dropped, so @.@ and @./@ are the package's directory itself, and
-- @..@ takes away the segment before it (@src/../src@ is @src@); a @..@
-- with none before it climbs out.
packagePath :: B.ByteString -> Either PathError PackagePath
packagePath s
  | absolute s = Left Absolute
  | otherwise = PackagePath . map SBS.toShort . reverse <$> foldl step (Right []) (B.splitWith separator s)
  where
    step acc p = case acc of
      Left e -> Left e
      Right below
        | B.null p || p == "." -> Right below
        | p == ".." -> case below of
            _ : up -> Right up
            [] -> Left Climbs
        | otherwise -> Right (p : below)

-- | A file below a source directory, from its spelling, as 'packagePath'
-- reads it but for a @..@ with none before it, which climbs out of the
-- directory and is counted. Whether the file is below the package depends
-- on the directory it is joined with.
sourceFile :: B.ByteString -> Either PathError SourceFile
sourceFile s
  | absolute s = Left Absolute
  | otherwise =
      let (up, below) = foldl step (0, []) (B.splitWith separator s)
       in Right (SourceFile up (map SBS.toShort (reverse below)))
  where
    step (up, below) p
      | B.null p || p == "." = (up, below)
      | p == ".." = case below of
          _ : rest -> (up, rest)
          [] -> (up + 1 :: Int, [])
      | otherwise = (up, p : below)

-- | A search directory: a system directory when it is absolute, kept as
-- written, and one of the package otherwise.
searchDir :: B.ByteString -> Either PathError SearchDir
searchDir s
  | absolute s = Right (SystemDir (SBS.toShort s))
  | otherwise = PackageDir <$> packagePath s

separator :: (Eq a, Num a) => a -> Bool
separator c = c == 47 || c == 92

-- | Whether a path starts at a separator or with a drive.
absolute :: B.ByteString -> Bool
absolute s = case B.unpack (B.take 2 s) of
  c : _ | separator c -> True
  [d, 58] -> (d >= 65 && d <= 90) || (d >= 97 && d <= 122)
  _ -> False
