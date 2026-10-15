{-# LANGUAGE DataKinds #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE RankNTypes #-}

-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Simple.Register
-- Copyright   :  Isaac Jones 2003-2004
-- License     :  BSD3
--
-- Portability :  portable
--
-- The registration record of a unit's library, and writing it into a
-- package db. What is left of Cabal's register once the Setup command,
-- the registration scripts and the three record shapes (inplace,
-- absolute, relocatable) are gone: latti has one shape
-- ('unitInstalledPackageInfo'), written @${pkgroot}@-relative
-- ('relocatableRecord') into the unit's own db by the register phase
-- (DESIGN.md §9, §17, 2026-10-15).
module Distribution.Simple.Register
  ( registerPackage
  , HcPkg.RegisterOptions (..)
  , HcPkg.defaultRegisterOptions
  , unitInstalledPackageInfo
  , relocatableRecord
  , generalInstalledPackageInfo
  ) where

import Latti.Process (Stdio (..))
import Data.List (partition)

import Distribution.Types.ComponentLocalBuildInfo
import Distribution.Types.LocalBuildInfo

import Distribution.Simple.BuildPaths
import Distribution.Simple.LocalBuildInfo

import qualified Distribution.Simple.GHC as GHC

import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.License (licenseFromSPDX, licenseToSPDX)
import Distribution.Package
import Distribution.PackageDescription
import Distribution.Simple.Compiler
import Distribution.Simple.Errors
import Distribution.Simple.Program
import qualified Distribution.Simple.Program.HcPkg as HcPkg
import Distribution.Simple.Utils
import Distribution.System
import Distribution.Utils.Path
import Latti.Logger (Logger)
import Distribution.Version
import System.FilePath (isAbsolute, makeRelative)
import qualified System.FilePath as FilePath

registerPackage
  :: Logger
  -> Stdio
  -> Compiler
  -> ProgramDb
  -> Maybe (SymbolicPath CWD (Dir from))
  -> PackageDBStackS from
  -> InstalledPackageInfo
  -> HcPkg.RegisterOptions
  -> IO ()
registerPackage logger stdio comp progdb mbWorkDir packageDbs installedPkgInfo registerOptions =
  case compilerFlavor comp of
    GHC -> GHC.registerPackage logger stdio progdb mbWorkDir packageDbs installedPkgInfo registerOptions
    _
      | HcPkg.registerMultiInstance registerOptions ->
          dieWithException RegisMultiplePkgNotSupported
    _ -> dieWithException RegisteringNotImplemented

-- -----------------------------------------------------------------------------
-- Making the InstalledPackageInfo

-- | Construct 'InstalledPackageInfo' for a library in a package, given a set
-- of installation directories.
generalInstalledPackageInfo
  :: ([FilePath] -> [FilePath])
  -- ^ Translate relative include dir paths to
  -- absolute paths.
  -> PackageDescription
  -> AbiHash
  -> Library
  -> LocalBuildInfo
  -> ComponentLocalBuildInfo
  -> InstallDirs FilePath
  -> InstalledPackageInfo
generalInstalledPackageInfo adjustRelIncDirs pkg abi_hash lib lbi clbi installDirs =
  IPI.InstalledPackageInfo
    { IPI.sourcePackageId = packageId pkg
    , IPI.installedUnitId = componentUnitId clbi
    , IPI.installedComponentId_ = componentComponentId clbi
    , IPI.instantiatedWith = expectLibraryComponent (maybeComponentInstantiatedWith clbi)
    , IPI.sourceLibName = libName lib
    , IPI.compatPackageKey = expectLibraryComponent (maybeComponentCompatPackageKey clbi)
    , -- If GHC >= 8.4 we register with SDPX, otherwise with legacy license
      IPI.license =
        if ghc84
          then Left $ either id licenseToSPDX $ licenseRaw pkg
          else Right $ either licenseFromSPDX id $ licenseRaw pkg
    , IPI.copyright = copyright pkg
    , IPI.maintainer = maintainer pkg
    , IPI.author = author pkg
    , IPI.stability = stability pkg
    , IPI.homepage = homepage pkg
    , IPI.pkgUrl = pkgUrl pkg
    , IPI.synopsis = synopsis pkg
    , IPI.description = description pkg
    , IPI.category = category pkg
    , IPI.abiHash = abi_hash
    , IPI.indefinite = componentIsIndefinite clbi
    , IPI.exposed = libExposed lib
    , IPI.exposedModules =
        expectLibraryComponent (maybeComponentExposedModules clbi)
          -- add virtual modules into the list of exposed modules for the
          -- package database as well.
          ++ map (`IPI.ExposedModule` Nothing) (virtualModules bi)
    , IPI.hiddenModules = otherModules bi
    , IPI.trusted = IPI.trusted IPI.emptyInstalledPackageInfo
    , IPI.importDirs = [libdir installDirs | hasModules]
    , IPI.libraryDirs = libdirs
    , IPI.libraryDirsStatic = libdirsStatic
    , IPI.libraryDynDirs = dynlibdirs
    , IPI.libraryBytecodeDirs =
        [bytecodelibdir installDirs | hasLibrary && withBytecodeLib lbi]
    , IPI.dataDir = datadir installDirs
    , IPI.hsLibraries =
        [getHSLibraryName (componentUnitId clbi) | hasLibrary]
          ++ extraBundledLibs bi
    , IPI.extraLibraries = extraLibs bi
    , IPI.extraLibrariesStatic = extraLibsStatic bi
    , IPI.extraGHCiLibraries = extraGHCiLibs bi
    , IPI.includeDirs = absinc ++ adjustRelIncDirs relinc
    , IPI.includes = map getSymbolicPath $ includes bi
    , IPI.depends = depends
    , IPI.abiDepends = [] -- due to #5465
    , IPI.ccOptions = [] -- Note. NOT ccOptions bi!
    -- We don't want cc-options to be propagated
    -- to C compilations in other packages.
    , IPI.cxxOptions = [] -- Also. NOT cxxOptions bi!
    , IPI.ldOptions = ldOptions bi
    , IPI.frameworks = map getSymbolicPath $ frameworks bi
    , IPI.frameworkDirs = map getSymbolicPath $ extraFrameworkDirs bi
    , IPI.haddockInterfaces =
        [haddockdir installDirs </> haddockLibraryPath pkg lib | hasModules]
    , IPI.haddockHTMLs = [htmldir installDirs | hasModules]
    , IPI.pkgRoot = Nothing
    , IPI.libVisibility = libVisibility lib
    }
  where
    ghc84 = case compilerId $ compiler lbi of
      CompilerId GHC v -> v >= mkVersion [8, 4]
      _ -> False

    bi = libBuildInfo lib
    -- TODO: unclear what the root cause of the
    -- duplication is, but we nub it here for now:
    depends = ordNub $ map fst (componentPackageDeps clbi)
    (absinc, relinc) = partition isAbsolute (map getSymbolicPath $ includeDirs bi)
    hasModules = not $ null (allLibModules lib clbi)
    comp = compiler lbi
    hasLibrary =
      ( hasModules
          || not (null (cSources bi))
          || not (null (asmSources bi))
          || not (null (cmmSources bi))
          || not (null (cxxSources bi))
          || (not (null (jsSources bi)) && hasJsSupport)
      )
        && not (componentIsIndefinite clbi)
    hasJsSupport = case hostPlatform lbi of
      Platform JavaScript _ -> True
      _ -> False
    extraLibDirs' = map getSymbolicPath $ extraLibDirs bi
    libdirsStatic
      | hasLibrary = libdir installDirs : extraLibDirsStaticOrFallback
      | otherwise = extraLibDirsStaticOrFallback
      where
        -- If no static library dirs were given, the package likely makes no
        -- distinction between fully static linking and otherwise.
        -- Fall back to the normal library dirs in that case.
        extraLibDirsStaticOrFallback = case extraLibDirsStatic bi of
          [] -> extraLibDirs'
          dirs -> map getSymbolicPath dirs
    (libdirs, dynlibdirs)
      | not hasLibrary =
          (extraLibDirs', [])
      -- the dynamic-library-dirs defaults to the library-dirs if not specified,
      -- so this works whether the dynamic-library-dirs field is supported or not

      | libraryDynDirSupported comp =
          ( libdir installDirs : extraLibDirs'
          , dynlibdir installDirs : extraLibDirs'
          )
      | otherwise =
          (libdir installDirs : dynlibdir installDirs : extraLibDirs', [])
    expectLibraryComponent (Just attribute) = attribute
    expectLibraryComponent Nothing = error "generalInstalledPackageInfo: Expected a library component, got something else."


-- | The registration record of a unit's library (DESIGN.md §17,
-- 2026-10-15): what a dependent sees, the same whether the unit came from
-- a source distribution or from a checkout. The interfaces and libraries
-- are in the component's build directory; the @install-includes@ headers
-- are the copies in the unit's @include/@, and only when there are any;
-- the data directory is the unit's @data/@, where the data files are
-- copied. Nothing points into a source tree. The paths are absolute, as
-- the index a dependent is compiled against needs them; the register
-- phase writes them @${pkgroot}@-relative, 'relocatableRecord'. The ABI
-- hash is empty: GHC takes ABI hashes from interface files, and nothing
-- else reads it.
unitInstalledPackageInfo
  :: AbsolutePath (Dir Pkg)
  -- ^ The package directory, which the build directory is relative to
  -> PackageDescription
  -> Library
  -> LocalBuildInfo
  -> ComponentLocalBuildInfo
  -> InstalledPackageInfo
unitInstalledPackageInfo pkgDir pkg lib lbi clbi =
  generalInstalledPackageInfo
    adjustRelativeIncludeDirs
    pkg
    (mkAbiHash "")
    lib
    lbi
    clbi
    installDirs
  where
    i = interpretSymbolicPathAbsolute pkgDir -- See Note [Symbolic paths] in Distribution.Utils.Path
    libTargetDir = i (componentBuildDir lbi clbi)
    -- The unit's layout ('Latti.ConcretePlan.unitDirs'), with the
    -- libraries where the build writes them.
    unitDirs = absoluteComponentInstallDirs pkg lbi (componentUnitId clbi) NoCopyDest
    installDirs =
      unitDirs
        { libdir = libTargetDir
        , dynlibdir = libTargetDir
        , bytecodelibdir = libTargetDir
        }
    -- The headers a dependent may include are the install-includes, in
    -- the unit's include directory; the package's own include-dirs are
    -- its build's business.
    adjustRelativeIncludeDirs _
      | null (installIncludes (libBuildInfo lib)) = []
      | otherwise = [includedir unitDirs]

-- | The record as written into the unit's db: every path under the
-- unit's directory, which holds the db and is what @${pkgroot}@ expands
-- to, made @${pkgroot}@-relative, so that the tree can move and the
-- export holds no absolute path (DESIGN.md §17, §13). Paths elsewhere (a
-- system @extra-lib-dirs@) stay as they are. GHC expands @${pkgroot}@ in
-- the import, library, include and framework directories and in the
-- haddock paths; the data directory it reads as it is, and nothing reads
-- it from the db, since @Paths_<pkg>@ bakes the directory in.
relocatableRecord :: FilePath -> InstalledPackageInfo -> InstalledPackageInfo
relocatableRecord pkgroot ipi =
  ipi
    { IPI.importDirs = map relocate (IPI.importDirs ipi)
    , IPI.libraryDirs = map relocate (IPI.libraryDirs ipi)
    , IPI.libraryDirsStatic = map relocate (IPI.libraryDirsStatic ipi)
    , IPI.libraryDynDirs = map relocate (IPI.libraryDynDirs ipi)
    , IPI.libraryBytecodeDirs = map relocate (IPI.libraryBytecodeDirs ipi)
    , IPI.includeDirs = map relocate (IPI.includeDirs ipi)
    , IPI.frameworkDirs = map relocate (IPI.frameworkDirs ipi)
    , IPI.haddockInterfaces = map relocate (IPI.haddockInterfaces ipi)
    , IPI.haddockHTMLs = map relocate (IPI.haddockHTMLs ipi)
    , IPI.dataDir = relocate (IPI.dataDir ipi)
    }
  where
    relocate path
      | under = "${pkgroot}" FilePath.</> relative
      | otherwise = path
      where
        relative = makeRelative pkgroot path
        under = relative /= path && not (isAbsolute relative) && take 2 relative /= ".."
