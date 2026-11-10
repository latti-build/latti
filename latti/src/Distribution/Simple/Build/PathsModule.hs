-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Simple.Build.PathsModule
-- Copyright   :  Isaac Jones 2003-2005,
--                Ross Paterson 2006,
--                Duncan Coutts 2007-2008
--
-- Portability :  portable
--
-- The name of the environment variables that override the directories
-- of a @Paths_\<pkg\>@ module, which "Latti.Analysis.Autogen" writes.
module Distribution.Simple.Build.PathsModule
  ( pkgPathEnvVar
  ) where

import Distribution.Package
import Distribution.PackageDescription

-- | Generates the name of the environment variable controlling the path
-- component of interest.
--
-- Note: The format of these strings is part of Cabal's public API;
-- changing this function constitutes a *backwards-compatibility* break.
pkgPathEnvVar
  :: PackageDescription
  -> String
  -- ^ path component; one of \"bindir\", \"libdir\", -- \"datadir\", \"libexecdir\", or \"sysconfdir\"
  -> String
  -- ^ environment variable name
pkgPathEnvVar pkg_descr var =
  showPkgName (packageName pkg_descr) ++ "_" ++ var

showPkgName :: PackageName -> String
showPkgName = map fixchar . unPackageName

fixchar :: Char -> Char
fixchar '-' = '_'
fixchar c = c
