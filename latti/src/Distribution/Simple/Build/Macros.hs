-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Simple.Build.Macros
-- Copyright   :  Simon Marlow 2008
--
-- Portability :  portable
--
-- Generate cabal_macros.h - CPP macros for package version testing
--
-- When using CPP you get
--
-- > VERSION_<package>
-- > MIN_VERSION_<package>(A,B,C)
--
-- for each /package/ in @build-depends@, which is true if the version of
-- /package/ in use is @>= A.B.C@, using the normal ordering on version
-- numbers.
--
-- TODO Figure out what to do about backpack and internal libraries. It is very
-- suspicious that this stuff works with munged package identifiers
module Distribution.Simple.Build.Macros
  ( generateCabalMacrosHeader
  , generatePackageVersionMacros
  ) where

import Data.Maybe (maybeToList)

import Distribution.PackageDescription
import Distribution.Pretty
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.Program.Db
import Distribution.Simple.Program.Types
import Distribution.Types.MungedPackageId
import Distribution.Types.MungedPackageName
import Distribution.Version

import qualified Distribution.Simple.Build.Macros.Z as Z

-- | The contents of the @cabal_macros.h@ for the given configured package.
--
-- @TOOL_VERSION_@ and @MIN_TOOL_VERSION_@ macros are defined for the GHC
-- installation's own programs and for the tools the component declares
-- (@build-tool-depends@, and what stays in @build-tools@), not for every
-- program configured: Cabal's header also names whatever C compiler,
-- @pkg-config@ or @strip@ the machine has on its PATH, an input no package
-- declares, which makes the header, and the export that stores it, differ
-- between machines (DESIGN.md §8).
generateCabalMacrosHeader :: PackageDescription -> LocalBuildInfo -> ComponentLocalBuildInfo -> String
generateCabalMacrosHeader pkg_descr lbi clbi =
  Z.render
    Z.Z
      { Z.zPackages = map mkZPackage $ package pkg_descr : map getPid (componentPackageDeps clbi)
      , Z.zTools =
          [ Z.ZTool
            { Z.ztoolName = programId prog
            , Z.ztoolVersion = ver
            , Z.ztoolX = major1
            , Z.ztoolY = major2
            , Z.ztoolZ = minor
            }
          | prog <- configuredPrograms $ withPrograms lbi
          , programId prog `elem` macroTools
          , ver <- maybeToList (programVersion prog)
          , let (major1, major2, minor) = majorMinor ver
          ]
      , Z.zPackageKey = case clbi of
          LibComponentLocalBuildInfo{componentCompatPackageKey = compatPackageKey} -> compatPackageKey
          _ -> ""
      , Z.zComponentId = prettyShow (componentComponentId clbi)
      , Z.zPackageVersion = pkgVersion (package pkg_descr)
      , Z.zNotNull = not . null
      , Z.zManglePkgName = map fixchar . unPackageName
      , Z.zMangleStr = map fixchar
      }
  where
    bi = componentBuildInfo (getComponent pkg_descr (componentLocalName clbi))
    macroTools =
      installationTools
        ++ [unUnqualComponentName exe | ExeDependency _ exe _ <- buildToolDepends bi]
        ++ [name | LegacyExeDependency name _ <- buildTools bi]
    -- The programs a GHC binary distribution ships, whose versions are
    -- the installation's.
    installationTools = ["ghc", "ghc-pkg", "haddock", "hpc", "runghc", "hsc2hs"]
    getPid (_, MungedPackageId (MungedPackageName pn _) v) =
      -- NB: Drop the library name! We're just reporting package versions.
      -- This would have to be revisited if you are allowed to depend
      -- on different versions of the same package
      PackageIdentifier pn v

-- | Helper function that generates just the @VERSION_pkg@ and @MIN_VERSION_pkg@
-- macros for a list of package ids (usually used with the specific deps of
-- a configured package).
generatePackageVersionMacros :: Version -> [PackageId] -> String
generatePackageVersionMacros ver pkgids =
  Z.render
    Z.Z
      { Z.zPackages = map mkZPackage pkgids
      , Z.zTools = []
      , Z.zPackageKey = ""
      , Z.zComponentId = ""
      , Z.zPackageVersion = ver
      , Z.zNotNull = not . null
      , Z.zManglePkgName = map fixchar . unPackageName
      , Z.zMangleStr = map fixchar
      }

mkZPackage :: PackageId -> Z.ZPackage
mkZPackage (PackageIdentifier name ver) =
  Z.ZPackage
    { Z.zpkgName = name
    , Z.zpkgVersion = ver
    , Z.zpkgX = major1
    , Z.zpkgY = major2
    , Z.zpkgZ = minor
    }
  where
    (major1, major2, minor) = majorMinor ver

majorMinor :: Version -> (String, String, String)
majorMinor ver = case map show (versionNumbers ver) of
  [] -> ("0", "0", "0")
  [x] -> (x, "0", "0")
  [x, y] -> (x, y, "0")
  (x : y : z : _) -> (x, y, z)

fixchar :: Char -> Char
fixchar '-' = '_'
fixchar c = c
