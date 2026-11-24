{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE PatternSynonyms #-}

-- | The files a component's autogen action writes (DESIGN.md §8,
-- /autogen/): @Paths_\<pkg\>.hs@, @PackageInfo_\<pkg\>.hs@,
-- @cabal_macros.h@, and an empty @.hsig@ per Backpack requirement, into
-- the component's autogen directory. A pure function of the unit as the
-- plan has it, its dependencies' nodes, the compiler, and the versions of
-- the unit's programs; nothing here reads a 'LocalBuildInfo'.
--
-- Cabal makes them from the configured component Backpack's configure
-- produces (its @ComponentLocalBuildInfo@). The facts it reads there are
-- the planner's already, from the same linking: the component's id and
-- unit id, the units it depends on, and its requirements. They are taken
-- from the plan node here ('UnitComponent'), and the files are rendered
-- with Cabal's templates, so that their contents are Cabal's, byte for
-- byte. The package description is the plan's: a Configure unit's
-- @.buildinfo@ is not merged into it, and none of what the files read
-- (the package's name, version, synopsis, copyright and homepage, and the
-- component's build tools) is something a @.buildinfo@ is for.
module Latti.Analysis.Autogen (
    generatedFiles,
    generatedModules,
) where

import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig (..))
import Distribution.Client.Types.ConfiguredId (ConfiguredId (..))
import qualified Distribution.Client.InstallPlan as InstallPlan
import Latti.ConcretePlan
import Latti.Unit (Unit (..))
import qualified Latti.Unit as Unit

import Distribution.Backpack (OpenModule (..), OpenUnitId (..), abstractUnitId, mkDefUnitId)
import Distribution.Backpack.Id (computeCompatPackageKey, computeComponentId)
import Distribution.ModuleName (ModuleName)
import Distribution.Package
import Distribution.PackageDescription
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Build (AutogenFile (..), AutogenFileContents)
import qualified Distribution.Simple.Build.Macros.Z as Macros
import qualified Distribution.Simple.Build.PackageInfoModule.Z as PackageInfo
import qualified Distribution.Simple.Build.PathsModule.Z as Paths
import Distribution.Simple.BuildPaths (autogenPackageInfoModuleName, autogenPathsModuleName, cppHeaderName)
import Distribution.Simple.Compiler (Compiler, CompilerFlavor (..), compilerFlavor, compilerInfo)
import Distribution.Simple.Flag (pattern Flag, pattern NoFlag)
import Distribution.Simple.InstallDirs (CopyDest (..), InstallDirs (..))
import qualified Distribution.Simple.InstallDirs as InstallDirs
import Distribution.Simple.PreProcess.Types (Suffix (..))
import Distribution.Simple.Utils (ordNub, shortRelativePath)
import Distribution.System (Arch (..), OS (..), Platform, buildArch, buildOS)
import Distribution.Types.Component (Component (..), componentBuildInfo)
import Distribution.Types.MungedPackageName (MungedPackageName (..))
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Utils.Generic (toUTF8LBS)
import Distribution.Utils.ShortText (fromShortText, toShortText)
import Distribution.Version

import Data.Map (Map)
import qualified Data.Map as Map
import Data.Maybe (isNothing)
import qualified Data.Set as Set

-- | The files the autogen action of one of a unit's components writes,
-- in the order of their names.
generatedFiles ::
    BuildEnvironment ->
    ConcreteInstallPlan ->
    ConcreteUnit ->
    -- | The versions of the unit's programs, by name.
    Map String Version ->
    -- | The directories @Paths_\<pkg\>@ names.
    InstallDirs FilePath ->
    -- | The component.
    ComponentName ->
    Either String [(AutogenFile, AutogenFileContents)]
generatedFiles
    BuildEnvironment{envShared = ElaboratedSharedConfig{pkgConfigCompiler = compiler, pkgConfigPlatform = platform}}
    plan
    ConcreteUnit{unitConfigured = elab}
    tools
    dirs
    cname = do
        uc <- unitComponent plan elab cname
        let pkg = unitDescription elab
        return . Map.toList $
            Map.fromList
                ( [ (AutogenModule (autogenPathsModuleName pkg) (Suffix "hs"), toUTF8LBS (pathsModule compiler platform elab uc dirs))
                  , (AutogenModule (autogenPackageInfoModuleName pkg) (Suffix "hs"), toUTF8LBS (packageInfoModule pkg))
                  , (AutogenFile (toShortText cppHeaderName), toUTF8LBS (macrosHeader compiler pkg uc tools))
                  ]
                    ++ [(AutogenModule req (Suffix "hsig"), toUTF8LBS (emptySignature req)) | req <- ucRequirements uc]
                )

-- | The modules among a component's generated files, which the
-- inventory does not look for in the source directories.
generatedModules :: [(AutogenFile, AutogenFileContents)] -> [ModuleName]
generatedModules files = [m | (AutogenModule m _, _) <- files]

--------------------------------------------------------------------------------
-- The component as the unit configures it

-- | What the generated files say about a component that its package
-- description does not: what Backpack's configure records for it.
data UnitComponent = UnitComponent
    { ucComponent :: Component
    , ucComponentId :: ComponentId
    , ucUnitId :: UnitId
    , ucDependencies :: [PackageId]
    -- ^ The packages of the units it depends on, in the order its
    -- compile is given them, one per unit.
    , ucRequirements :: [ModuleName]
    -- ^ A library's holes: those it leaves open, or those its
    -- instantiation fills.
    , ucPackageUnitId :: UnitId
    -- ^ The unit id of the package's data directory: the main
    -- library's when the unit configures it, else the package id's.
    }

-- | The component of a unit, read off its plan node.
--
-- A per-component unit is one component, whose id, unit id and
-- requirements the node holds. Its dependencies are its includes as
-- mix-in linking left them, in that order: for a definite unit, each
-- with the unit's instantiation substituted, then the units that fill
-- its holes; for an indefinite one, each as the unit it abstracts, then
-- the signature-only includes, which the planner keeps only in the
-- build order.
--
-- A whole-package unit (a package older than @cabal-version: 1.8@, the
-- only kind built in-library) names its components after the unit's id,
-- as Backpack's configure does. Such a package has one set of
-- dependencies for all its components, as its @build-depends@ had: the
-- main library of each package the unit depends on, in the order of
-- their names, its own excepted. It has no Backpack.
unitComponent :: ConcreteInstallPlan -> Unit -> ComponentName -> Either String UnitComponent
unitComponent plan elab cname = do
    comp <- maybe (Left ("The package " ++ prettyShow pkgid ++ " has no component " ++ prettyShow cname ++ ".")) Right (lookupComponent pkg cname)
    case unitScope elab of
        Unit.OneComponent own
            | own /= cname ->
                Left ("The unit " ++ prettyShow (unitId elab) ++ " does not build " ++ prettyShow cname ++ ".")
            | otherwise -> do
                deps <- componentDependencies
                pids <- traverse dependencyPackage deps
                return
                    UnitComponent
                        { ucComponent = comp
                        , ucComponentId = unitComponentId elab
                        , ucUnitId = unitId elab
                        , ucDependencies = pids
                        , ucRequirements = case comp of
                            CLib _ -> Map.keys (Unit.backpackRequirements backpack)
                            _ -> []
                        , ucPackageUnitId = case cname of
                            CLibName LMainLibName -> unitId elab
                            _ -> mkLegacyUnitId pkgid
                        }
        Unit.WholePackage _ ->
            return
                UnitComponent
                    { ucComponent = comp
                    , ucComponentId = wholePackageComponentId cname
                    , ucUnitId = newSimpleUnitId (wholePackageComponentId cname)
                    , ucDependencies =
                        Map.elems $
                            Map.fromList
                                [ (pkgName srcid, srcid)
                                | ConfiguredId srcid (Just (CLibName LMainLibName)) _ <- unitLibraries elab
                                , pkgName srcid /= packageName pkg
                                ]
                    , ucRequirements = []
                    , ucPackageUnitId = case library pkg of
                        Just lib
                            | buildable (libBuildInfo lib) ->
                                newSimpleUnitId (wholePackageComponentId (CLibName LMainLibName))
                        _ -> mkLegacyUnitId pkgid
                    }
  where
    pkg = unitDescription elab
    pkgid = packageId elab
    backpack = unitBackpack elab

    -- Backpack's configure is given the unit's id as the installed
    -- package id and derives each component's from it.
    wholePackageComponentId :: ComponentName -> ComponentId
    wholePackageComponentId c = computeComponentId False (Flag (prettyShow (unitComponentId elab))) NoFlag pkgid c Nothing

    insts = Unit.backpackInstantiation backpack
    indefinite = Map.null insts && not (Map.null (Unit.backpackRequirements backpack))

    componentDependencies :: Either String [UnitId]
    componentDependencies
        | indefinite = do
            -- An include the planner made definite (#5634) is in the
            -- build order as the unit it abstracts and as itself; only
            -- the second is a dependency.
            made <- traverse definiteAbstract [d | DefiniteUnitId d <- linked]
            let includes = map abstractUnitId linked
                excluded = Set.fromList (includes ++ concat made ++ [unDefUnitId d | DefiniteUnitId d <- linked])
            return (ordNub (includes ++ filter (`Set.notMember` excluded) (Unit.backpackOrder backpack)))
        | otherwise = do
            includes <- traverse (fmap unDefUnitId . substUnitId insts) linked
            return (ordNub (includes ++ [unDefUnitId uid | Module uid _ <- Map.elems insts]))
      where
        linked = Unit.backpackIncludes backpack

    -- The unit a definite instantiation abstracts, if it is one.
    definiteAbstract :: DefUnitId -> Either String [UnitId]
    definiteAbstract d = case InstallPlan.lookup plan (unDefUnitId d) of
        Just (InstallPlan.Configured ConcreteUnit{unitConfigured = dep})
            | not (Map.null (Unit.backpackInstantiation (unitBackpack dep))) -> Right [newSimpleUnitId (unitComponentId dep)]
        Just _ -> Right []
        Nothing -> Left (missing (unDefUnitId d))

    dependencyPackage :: UnitId -> Either String PackageId
    dependencyPackage uid = maybe (Left (missing uid)) (Right . packageId) (InstallPlan.lookup plan uid)

    missing uid = "The dependency " ++ prettyShow uid ++ " of " ++ prettyShow (unitId elab) ++ " is not in the plan."

-- | A unit id with an instantiation substituted, as Backpack's
-- 'Distribution.Backpack.ReadyComponent' instantiates it.
substUnitId :: Map ModuleName Module -> OpenUnitId -> Either String DefUnitId
substUnitId _ (DefiniteUnitId uid) = Right uid
substUnitId subst (IndefFullUnitId cid holes) = mkDefUnitId cid <$> traverse (substModule subst) holes

substModule :: Map ModuleName Module -> OpenModule -> Either String Module
substModule subst (OpenModuleVar m) =
    maybe (Left ("The requirement " ++ prettyShow m ++ " is not filled.")) Right (Map.lookup m subst)
substModule subst (OpenModule uid m) = (\uid' -> Module uid' m) <$> substUnitId subst uid

--------------------------------------------------------------------------------
-- The files

-- | @cabal_macros.h@: the version macros of the package and of each
-- dependency's package, the tool macros, and the component's keys.
--
-- @TOOL_VERSION_@ and @MIN_TOOL_VERSION_@ macros are defined for the GHC
-- installation's own programs and for the tools the component declares
-- (@build-tool-depends@, and what stays in @build-tools@), not for every
-- program configured: Cabal's header also names whatever C compiler,
-- @pkg-config@ or @strip@ the machine has on its PATH, an input no package
-- declares, which makes the header, and the export that stores it, differ
-- between machines (DESIGN.md §8).
macrosHeader :: Compiler -> PackageDescription -> UnitComponent -> Map String Version -> String
macrosHeader compiler pkg UnitComponent{ucComponent, ucComponentId, ucUnitId, ucDependencies} tools =
    Macros.render
        Macros.Z
            { Macros.zPackages = map macroPackage (package pkg : ucDependencies)
            , Macros.zTools =
                [ Macros.ZTool
                    { Macros.ztoolName = name
                    , Macros.ztoolVersion = ver
                    , Macros.ztoolX = x
                    , Macros.ztoolY = y
                    , Macros.ztoolZ = z
                    }
                | (name, ver) <- Map.toList tools
                , name `elem` macroTools
                , let (x, y, z) = majorMinor ver
                ]
            , Macros.zPackageKey = case ucComponent of
                CLib lib -> computeCompatPackageKey compiler (MungedPackageName (packageName pkg) (libName lib)) (packageVersion pkg) ucUnitId
                _ -> ""
            , Macros.zComponentId = prettyShow ucComponentId
            , Macros.zPackageVersion = pkgVersion (package pkg)
            , Macros.zNotNull = not . null
            , Macros.zManglePkgName = mangle . unPackageName
            , Macros.zMangleStr = mangle
            }
  where
    bi = componentBuildInfo ucComponent
    macroTools =
        installationTools
            ++ [unUnqualComponentName exe | ExeDependency _ exe _ <- buildToolDepends bi]
            ++ [name | LegacyExeDependency name _ <- buildTools bi]
    -- The programs a GHC binary distribution ships, whose versions are
    -- the installation's.
    installationTools = ["ghc", "ghc-pkg", "haddock", "hpc", "runghc", "hsc2hs"]

    macroPackage :: PackageId -> Macros.ZPackage
    macroPackage (PackageIdentifier name ver) =
        Macros.ZPackage
            { Macros.zpkgName = name
            , Macros.zpkgVersion = ver
            , Macros.zpkgX = x
            , Macros.zpkgY = y
            , Macros.zpkgZ = z
            }
      where
        (x, y, z) = majorMinor ver

-- | The first three components of a version, padded with zeros.
majorMinor :: Version -> (String, String, String)
majorMinor ver = case map show (versionNumbers ver) of
    [] -> ("0", "0", "0")
    [x] -> (x, "0", "0")
    [x, y] -> (x, y, "0")
    (x : y : z : _) -> (x, y, z)

-- | @PackageInfo_\<pkg\>.hs@: the package's name, version, synopsis,
-- copyright and homepage.
packageInfoModule :: PackageDescription -> String
packageInfoModule pkg =
    PackageInfo.render
        PackageInfo.Z
            { PackageInfo.zPackageName = mangle (unPackageName (packageName pkg))
            , PackageInfo.zVersionDigits = show (versionNumbers (packageVersion pkg))
            , PackageInfo.zSynopsis = fromShortText (synopsis pkg)
            , PackageInfo.zCopyright = fromShortText (copyright pkg)
            , PackageInfo.zHomepage = fromShortText (homepage pkg)
            }

-- | @Paths_\<pkg\>.hs@: the package's version and its directories, the
-- unit's install directories with Cabal's template variables
-- substituted for the component. Relocatable only for an executable-only
-- package on Windows; else the directories are baked as given. The
-- platform tested is the one latti was built for, as Cabal tests the one
-- it was built for.
pathsModule :: Compiler -> Platform -> Unit -> UnitComponent -> InstallDirs FilePath -> String
pathsModule compiler platform elab UnitComponent{ucUnitId, ucPackageUnitId} dirs =
    Paths.render
        Paths.Z
            { Paths.zPackageName = packageName pkg
            , Paths.zVersionDigits = show (versionNumbers (packageVersion pkg))
            , Paths.zAbsolute = absolute
            , Paths.zRelocatable = relocatable
            , Paths.zIsWindows = isWindows
            , Paths.zIsI386 = buildArch == I386
            , Paths.zIsX8664 = buildArch == X86_64
            , Paths.zIsAArch64 = buildArch == AArch64
            , Paths.zNot = not
            , Paths.zManglePkgName = mangle . unPackageName
            , Paths.zPrefix = show (prefix flat)
            , Paths.zBindir = zBindir
            , Paths.zLibdir = zLibdir
            , Paths.zDynlibdir = zDynlibdir
            , Paths.zDatadir = zDatadir
            , Paths.zLibexecdir = zLibexecdir
            , Paths.zSysconfdir = zSysconfdir
            }
  where
    pkg = unitDescription elab
    relocatable = LBC.relocatable (Unit.profileBuildOptions (unitProfile elab))
    templates = fmap InstallDirs.toPathTemplate dirs
    absoluteFor uid = InstallDirs.absoluteInstallDirs (packageId pkg) uid (compilerInfo compiler) NoCopyDest platform templates

    -- The component's directories, but the data directory, which is the
    -- package's.
    flat = (absoluteFor ucUnitId){datadir = datadir (absoluteFor ucPackageUnitId)}
    flatRel = InstallDirs.prefixRelativeInstallDirs (packageId pkg) ucUnitId (compilerInfo compiler) platform templates

    absolute =
        hasLibs pkg
            || isNothing (bindir flatRel)
            || not (supportsRelocatableProgs (compilerFlavor compiler))
    isWindows = buildOS == Windows
    supportsRelocatableProgs GHC = isWindows
    supportsRelocatableProgs GHCJS = isWindows
    supportsRelocatableProgs _ = False

    zBindir, zLibdir, zDynlibdir, zDatadir, zLibexecdir, zSysconfdir :: String
    (zBindir, zLibdir, zDynlibdir, zDatadir, zLibexecdir, zSysconfdir)
        | relocatable =
            ( show (reloc bindir)
            , show (reloc libdir)
            , show (reloc dynlibdir)
            , show (reloc datadir)
            , show (reloc libexecdir)
            , show (reloc sysconfdir)
            )
        | absolute =
            ( show (bindir flat)
            , show (libdir flat)
            , show (dynlibdir flat)
            , show (datadir flat)
            , show (libexecdir flat)
            , show (sysconfdir flat)
            )
        | otherwise =
            -- Windows, an executable-only package with a relative bindir.
            ( "maybe (error \"PathsModule.generate\") id (" ++ show (bindir flatRel) ++ ")"
            , getDir (libdir flat) (libdir flatRel)
            , getDir (dynlibdir flat) (dynlibdir flatRel)
            , getDir (datadir flat) (datadir flatRel)
            , getDir (libexecdir flat) (libexecdir flatRel)
            , getDir (sysconfdir flat) (sysconfdir flatRel)
            )
    reloc field = shortRelativePath (prefix flat) (field flat)
    getDir _ (Just rel) = "getPrefixDirRel " ++ show rel
    getDir dir Nothing = "return " ++ show dir

-- | An empty signature for a requirement, so that GHC has a source file
-- to look at when it typechecks one. Harmless beside a real @.hsig@: the
-- include path puts the package's own first.
emptySignature :: ModuleName -> String
emptySignature req =
    "{-# OPTIONS_GHC -w #-}\n"
        ++ "{-# LANGUAGE NoImplicitPrelude #-}\n"
        ++ "signature "
        ++ prettyShow req
        ++ " where"

-- | A package or tool name as a C or Haskell identifier: hyphens become
-- underscores.
mangle :: String -> String
mangle = map (\c -> if c == '-' then '_' else c)
