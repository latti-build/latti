{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The links of a component: a library's archives and shared libraries
-- per wanted way, or a program. What Cabal's @linkOrLoadComponent@
-- decides, over the unit's component. Cabal's repl loading is not here:
-- latti has no @repl@. Nor is a foreign library's link: the package
-- model holds none (DESIGN.md §15).
--
-- Everything here is a function of the plan: the runtime paths
-- ('runtimePaths') are the dependencies' library directories as their
-- records give them, and the @extra-lib-dirs@ go to the linker as
-- written (Cabal drops the ones that do not exist, and canonicalises the
-- rest; latti does neither).
module Latti.Analysis.Link (
    linkSteps,
    runtimePaths,
    libraryModules,
) where

import Latti.Analysis.ExtraSources (objectFile)
import Latti.Analysis.Ghc
import Latti.Analysis.GhcStep (GhcStep (Archive, CombineObjects, Link, archiveObjects, archiveTarget, combineObjects, combineTarget))
import qualified Latti.Analysis.GhcStep as Step
import Latti.Analysis.Linked (Linked (..))
import Latti.Analysis.Setting
import qualified Latti.Unit as Unit

import Distribution.Compiler (CompilerFlavor (GHC), CompilerId (..))
import qualified Distribution.InstalledPackageInfo as InstalledPackageInfo
import Distribution.ModuleName (ModuleName)
import qualified Distribution.ModuleName as ModuleName
import Distribution.Package (UnitId)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.BuildPaths
import Distribution.Simple.BuildWay
import Distribution.Simple.Compiler (compilerId, compilerInfo)
import Distribution.Simple.GHC.Build.Utils (exeTargetName)
import Distribution.Simple.GHC.Internal (mkGHCiLibName, mkGHCiProfLibName)
import qualified Distribution.Simple.InstallDirs as InstallDirs
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.Utils (ordNub)
import Distribution.System (OS (..), Platform (..))
import Distribution.Types.ComponentName (componentNameString)
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Utils.Generic (ordNubRight)
import qualified Distribution.Utils.Graph as Graph
import System.FilePath (isRelative, (<.>), (</>))

-- | The link actions of the component. None for an indefinite component.
linkSteps ::
    Setting ->
    Target ->
    [FilePath] ->
    -- ^ The full list of extra build sources (all C, C++, Asm, and Cmm
    -- sources), which are compiled to object files
    (FilePath, FilePath) ->
    -- ^ The build target dir, and the target dir.
    -- See Note [Build Target Dir vs Target Dir] in Latti.Analysis.Sources
    ((Bool -> [BuildWay], BuildWay), BuildWay -> GhcInvocation) ->
    -- ^ The set of build ways wanted based on the user opts, and how
    -- each way's modules were compiled.
    [FilePath] ->
    -- ^ The runtime paths, empty unless linking dynamically
    [GhcStep]
linkSteps setting target extraSources (buildTargetDir, targetDir) ((wantedLibWays, wantedExeWay), buildInvocation) rpaths
    | linkedIndefinite l = []
    | otherwise = case Unit.componentKind (targetComponent target) of
        Unit.Library{} -> linkLibrary setting target buildTargetDir extraSources rpaths (wantedLibWays (linkedIndefinite l))
        Unit.Program -> [linkProgram]
  where
    l = targetLinked target
    fields = Unit.componentBuild (targetComponent target)
    build = settingBuildOptions setting

    -- A program's link starts from how its way's modules were compiled,
    -- and adds: the linker options given on the command line, the
    -- component's libraries and their directories, frameworks, and the
    -- extra sources' objects. With no Haskell input, -no-hs-main: the
    -- main function is assumed to be in another object.
    linkProgram =
        Link
            { Step.linkWay = wantedExeWay
            , Step.linkInvocation =
                compiled
                    { ghcLinkOptions = ["-static" | withFullyStaticExe build] ++ settingLinkerArgs setting
                    , ghcLinkLibraries =
                        if withFullyStaticExe build
                            then Unit.buildExtraLibrariesStatic fields
                            else Unit.buildExtraLibraries fields
                    , ghcLinkLibraryPath =
                        ordNubRight . map spell $
                            if withFullyStaticExe build
                                then Unit.buildExtraLibDirsStatic fields
                                else Unit.buildExtraLibDirs fields
                    , ghcFrameworks = ordNubRight (Unit.buildFrameworks fields)
                    , ghcFrameworkDirs = ordNubRight (map spell (Unit.buildFrameworkDirs fields))
                    , ghcInputFiles = ordNubRight (ghcInputFiles compiled ++ [objectFile buildTargetDir objExtension src | src <- extraSources])
                    , ghcNoLink = False
                    , ghcRuntimePaths = rpaths
                    , ghcNoHsMain = null (ghcInputFiles compiled)
                    , ghcOutputFile = Just (targetDir </> exeTargetName (settingPlatform setting) name)
                    }
            }
      where
        compiled = buildInvocation wantedExeWay
        name = case componentNameString (linkedName l) of
            Just n -> n
            Nothing -> error "linkSteps: a program without a name"

-- | Link a library component
linkLibrary ::
    Setting ->
    Target ->
    FilePath ->
    -- ^ The library target build directory
    [FilePath] ->
    -- ^ Extra build sources (that are compiled to objects)
    [FilePath] ->
    -- ^ A list with the runtime-paths (rpaths), or empty if not linking dynamically
    [BuildWay] ->
    -- ^ Wanted build ways
    [GhcStep]
linkLibrary setting target buildTargetDir extraSources rpaths wantedWays
    -- Nothing to link without the static way's objects.
    | null (objectsOf StaticWay) = []
    | otherwise = concatMap linkWay wantedWays
  where
    l = targetLinked target
    fields = Unit.componentBuild (targetComponent target)
    build = settingBuildOptions setting
    platform = settingPlatform setting
    compiler_id = compilerId (settingCompiler setting)
    uid = linkedUnitId l
    vanillaLibFilePath = buildTargetDir </> mkLibName uid
    profileLibFilePath = buildTargetDir </> mkProfLibName uid
    sharedLibFilePath = buildTargetDir </> mkSharedLibName platform compiler_id uid
    profSharedLibFilePath = buildTargetDir </> mkProfSharedLibName platform compiler_id uid
    staticLibFilePath = buildTargetDir </> mkStaticLibName platform compiler_id uid
    bytecodeLibFilePath = buildTargetDir </> mkBytecodeLibName compiler_id uid
    ghciLibFilePath = buildTargetDir </> mkGHCiLibName uid
    ghciProfLibFilePath = buildTargetDir </> mkGHCiProfLibName uid

    -- The objects of a way: the modules' and the extra sources'.
    -- Cabal's @getHaskellObjects@ listed the @-split-objs@ directories
    -- here; latti never sets @-split-objs@, which GHC dropped in 9.0.
    objectsOf :: BuildWay -> [FilePath]
    objectsOf w = haskellObjects (buildWayObjectExtension objExtension w) ++ map (objectFile buildTargetDir (buildWayObjectExtension objExtension w)) extraSources

    bytecodeObjectsOf :: BuildWay -> [FilePath]
    bytecodeObjectsOf companion_way = haskellObjects "gbc" ++ map (objectFile buildTargetDir (buildWayObjectExtension objExtension companion_way)) extraSources

    haskellObjects :: String -> [FilePath]
    haskellObjects wanted_obj_ext =
        [ buildTargetDir </> (ModuleName.toFilePath x <.> wanted_obj_ext)
        | x <- libraryModules target
        ]

    -- A library's links name each object file, where a program's names
    -- the modules; and they link no package the library does not name.
    base = linkInvocation{ghcNoAutoLinkPackages = True}

    libraries = Unit.buildExtraLibraries fields
    libraryPath = ordNubRight (map spell (Unit.buildExtraLibDirs fields))

    -- The shared library's link, with the dependencies as -package
    -- arguments, so that GHC gives the linker their library paths.
    sharedLink objects =
        base
            { ghcShared = True
            , ghcDynLink = Just DynamicOnly
            , ghcInputFiles = ordNubRight objects
            , ghcOutputFile = Just sharedLibFilePath
            , ghcLinkLibraries = libraries
            , ghcLinkLibraryPath = libraryPath
            , ghcFrameworks = ordNubRight (Unit.buildFrameworks fields)
            , ghcFrameworkDirs = ordNubRight (map spell (Unit.buildFrameworkDirs fields))
            , ghcRuntimePaths = rpaths
            }
    profSharedLink objects =
        (sharedLink objects)
            { ghcProfiling = Just (profAuto True (withProfLibDetail build))
            , ghcOutputFile = Just profSharedLibFilePath
            }
    -- The static library's link takes the @extra-lib-dirs@, not the
    -- @extra-lib-dirs-static@, as in Cabal.
    staticLink objects =
        base
            { ghcStaticLib = True
            , ghcInputFiles = ordNubRight objects
            , ghcOutputFile = Just staticLibFilePath
            , ghcLinkLibraries = libraries
            , ghcLinkLibraryPath = libraryPath
            }
    bytecodeLink objects =
        (sharedLink objects)
            { ghcBytecodeLib = True
            , ghcOutputFile = Just bytecodeLibFilePath
            }

    -- See Cabal's doc/internal/bytecode-libraries.md for how the chosen companion
    -- way determines which .gbc files get packed into the .bytecodelib.
    linkWay :: BuildWay -> [GhcStep]
    linkWay = \case
        ProfWay ->
            Archive{archiveTarget = profileLibFilePath, archiveObjects = objectsOf ProfWay}
                : [ CombineObjects{combineTarget = ghciProfLibFilePath, combineObjects = objectsOf ProfWay}
                  | withGHCiLib build
                  ]
        ProfDynWay ->
            [Link{Step.linkWay = ProfDynWay, Step.linkInvocation = profSharedLink (objectsOf ProfDynWay)}]
        DynWay ->
            Link{Step.linkWay = DynWay, Step.linkInvocation = sharedLink (objectsOf DynWay)}
                -- The .gbc files were built with DynWay if both are enabled.
                : [ Link{Step.linkWay = DynWay, Step.linkInvocation = bytecodeLink (bytecodeObjectsOf DynWay)}
                  | withBytecodeLib build
                  ]
        StaticWay ->
            concat
                [ [ Archive{archiveTarget = vanillaLibFilePath, archiveObjects = objectsOf StaticWay}
                  | withVanillaLib build
                  ]
                , [ CombineObjects{combineTarget = ghciLibFilePath, combineObjects = objectsOf StaticWay}
                  | withVanillaLib build && withGHCiLib build
                  ]
                , [ Link{Step.linkWay = StaticWay, Step.linkInvocation = staticLink (objectsOf StaticWay)}
                  | withStaticLib build
                  ]
                , -- The .gbc files were built with `DynWay` if `DynWay` is enabled. Otherwise (this case),
                  -- the files are produced alongside `StaticWay`.
                  [ Link{Step.linkWay = StaticWay, Step.linkInvocation = bytecodeLink (bytecodeObjectsOf StaticWay)}
                  | withBytecodeLib build && (DynWay `notElem` wantedWays)
                  ]
                ]

-- | The modules a library's objects are for: its own, and for an
-- instantiated library the modules its signatures are filled with.
-- None for a program.
libraryModules :: Target -> [ModuleName]
libraryModules target = case Unit.componentKind component of
    Unit.Library{Unit.libraryExposedModules, Unit.librarySignatures} ->
        ordNub $
            libraryExposedModules
                ++ Unit.buildOtherModules (Unit.componentBuild component)
                ++ librarySignatures
                ++ map fst (linkedInstantiation (targetLinked target))
    Unit.Program -> []
  where
    component = targetComponent target

-- | The runtime paths of the component's dynamic links: on a platform
-- latti sets them on, the dynamic library directories of the libraries
-- the unit depends on, as their records give them, then the
-- component's @extra-lib-dirs@. Cabal's @getRPaths@.
runtimePaths :: Setting -> Target -> [FilePath]
runtimePaths setting target
    | supportRPaths hostOS =
        let hostPref = case hostOS of
                OSX -> "@loader_path"
                _ -> "$ORIGIN"
            relPath p = if isRelative p then hostPref </> p else p
         in ordNubRight $
                ordNubRight (map relPath (dependencyLibraryPaths setting (targetLinked target)))
                    ++ ordNubRight (map spell (Unit.buildExtraLibDirs (Unit.componentBuild (targetComponent target))))
    | otherwise = []
  where
    Platform _ hostOS = settingPlatform setting
    compid = compilerId (settingCompiler setting)

    -- The platforms Cabal's RPATH handling is tested on, which is not
    -- every platform that has RPATHs. No default case, so that a new OS
    -- is a warning here.
    supportRPaths Linux = True
    supportRPaths Windows = False
    supportRPaths OSX = True
    supportRPaths FreeBSD =
        case compid of
            CompilerId GHC _ -> True
            _ -> False
    supportRPaths OpenBSD = False
    supportRPaths NetBSD = False
    supportRPaths DragonFly = False
    supportRPaths Solaris = False
    supportRPaths AIX = False
    supportRPaths HPUX = False
    supportRPaths IRIX = False
    supportRPaths HaLVM = False
    supportRPaths IOS = False
    supportRPaths Android = False
    supportRPaths Ghcjs = False
    supportRPaths Wasi = False
    supportRPaths Hurd = True
    supportRPaths Haiku = False
    supportRPaths (OtherOS _) = False

-- | The directories holding the dynamic libraries the component depends
-- on: for a package built whole, the install directories of its own
-- libraries the component needs, then the records' dynamic library
-- directories (their library directories where they have none), by unit
-- id. Cabal's @depLibraryPaths@, not in place, and without the paths
-- relative to the prefix that a relocatable build asks for, which the
-- unit's projection refuses ("Latti.Provider").
dependencyLibraryPaths :: Setting -> Linked -> [FilePath]
dependencyLibraryPaths setting l = ordNub (internalLibs ++ concatMap dynamicDirs external)
  where
    components = Graph.fromDistinctList (map targetLinked (settingTargets setting))
    internalDeps =
        [ uid
        | uid <- linkedLibraries l
        , sub <- settingTargets setting
        , linkedUnitId (targetLinked sub) == uid
        ]
    internalLibs =
        [ InstallDirs.dynlibdir (componentInstallDirs (linkedUnitId sub))
        | sub <- case Graph.closure components internalDeps of
            Nothing -> error $ "dependencyLibraryPaths: missing uids " ++ unwords (map prettyShow internalDeps)
            Just clos -> Graph.revTopSort (Graph.fromDistinctList clos)
        ]

    external = filter isExternal (PackageIndex.allPackages (settingDependencies setting))
    isExternal ipkg = InstalledPackageInfo.installedUnitId ipkg `notElem` internalDeps
    -- First look for dynamic libraries in `dynamic-library-dirs`, and use
    -- `library-dirs` as a fall back. Cabal canonicalised these, which
    -- reads the file system; the records' paths are used as they are.
    dynamicDirs pkg = case InstalledPackageInfo.libraryDynDirs pkg of
        [] -> InstalledPackageInfo.libraryDirs pkg
        d -> d

    componentInstallDirs :: UnitId -> InstallDirs.InstallDirs FilePath
    componentInstallDirs uid =
        InstallDirs.absoluteInstallDirs
            (settingPackageId setting)
            uid
            (compilerInfo (settingCompiler setting))
            InstallDirs.NoCopyDest
            (settingPlatform setting)
            (settingInstallDirs setting)
