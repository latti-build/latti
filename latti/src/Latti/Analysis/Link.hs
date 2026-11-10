{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The links of a component: a library's archives and shared libraries
-- per wanted way, an executable, or a foreign library. Cabal's
-- @linkOrLoadComponent@ with its option computation and without its
-- spawns, over 'UnitOptions'. Cabal's repl loading is not here: latti
-- has no @repl@.
--
-- Everything here is a function of the plan: the runtime paths
-- ('runtimePaths') are the dependencies' library directories as their
-- records give them, and the @extra-lib-dirs@ go to the linker as
-- written (Cabal drops the ones that do not exist, and canonicalises the
-- rest; latti does neither).
module Latti.Analysis.Link (
    linkSteps,
    runtimePaths,
) where

import Latti.Analysis.GhcOptions (linkGhcOptions, profDetailLevelFlag)
import Latti.Analysis.GhcStep (GhcStep (..))
import Latti.Analysis.UnitOptions

import Data.Maybe (isJust)
import Data.List (stripPrefix)
import Distribution.Compiler (CompilerFlavor (GHC), CompilerId (..), PerCompilerFlavor (..))
import qualified Distribution.InstalledPackageInfo as InstalledPackageInfo
import qualified Distribution.ModuleName as ModuleName
import Distribution.Package (UnitId)
import Distribution.PackageDescription as PD
import Distribution.PackageDescription.Utils (cabalBug)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.BuildPaths
import Distribution.Simple.BuildWay
import Distribution.Simple.Compiler (compilerId, compilerInfo, compilerVersion)
import Distribution.Simple.Flag (pattern Flag, toFlag)
import Distribution.Simple.GHC.Build.Utils (exeTargetName, flibBuildName, flibTargetName, objectFilePath, withDynFLib)
import Distribution.Simple.GHC.Internal (mkGHCiLibName, mkGHCiProfLibName)
import qualified Distribution.Simple.InstallDirs as InstallDirs
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.Program.GHC
import Distribution.Simple.Utils (ordNub, shortRelativePath)
import Distribution.System
import Distribution.Types.Component (Component (..), componentBuildInfo)
import Distribution.Types.ComponentLocalBuildInfo (ComponentLocalBuildInfo (..), componentIsIndefinite)
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Types.TargetInfo (TargetInfo (..))
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.NubList
import Distribution.Utils.Path
import Distribution.Version (mkVersion)
import System.FilePath (isRelative)

-- | The link actions of the component. None for an indefinite component.
linkSteps ::
    UnitOptions ->
    TargetInfo ->
    -- ^ The component as built
    [SymbolicPath Pkg File] ->
    -- ^ The full list of extra build sources (all C, C++, Js,
    -- Asm, and Cmm sources), which are compiled to object files
    (SymbolicPath Pkg (Dir Artifacts), SymbolicPath Pkg (Dir Build)) ->
    -- ^ The build target dir, and the target dir.
    -- See Note [Build Target Dir vs Target Dir] in Latti.Analysis.Sources
    ((Bool -> [BuildWay], Bool -> BuildWay, BuildWay), BuildWay -> GhcOptions) ->
    -- ^ The set of build ways wanted based on the user opts, and a function to
    -- convert a build way into the set of ghc options that were used to build
    -- that way.
    ([SymbolicPath Pkg (Dir Lib)], [SymbolicPath Pkg (Dir Lib)]) ->
    -- ^ The @extra-lib-dirs@ and @extra-lib-dirs-static@
    NubListR FilePath ->
    -- ^ The runtime paths, empty unless linking dynamically
    [GhcStep]
linkSteps
    opts
    target
    extraSources
    (buildTargetDir, targetDir)
    ((wantedLibWays, wantedFLibWay, wantedExeWay), buildOpts)
    (cleanedExtraLibDirs, cleanedExtraLibDirsStatic)
    rpaths
        | componentIsIndefinite clbi = []
        | otherwise = case component of
            CLib lib -> linkLibrary opts buildTargetDir cleanedExtraLibDirs lib clbi extraSources rpaths (wantedLibWays isIndef)
            CFLib flib -> linkFLib opts flib bi linkerOpts (wantedFLibWay (withDynFLib flib), buildOpts) targetDir
            CExe exe -> linkExeLike (exeName exe)
            CTest test -> linkExeLike (testName test)
            CBench bench -> linkExeLike (benchmarkName bench)
      where
        component = targetComponent target
        bi = componentBuildInfo component
        clbi = targetCLBI target
        isIndef = componentIsIndefinite clbi
        build = optBuildOptions opts

        extraSourcesObjs :: [SymbolicPath Pkg File]
        extraSourcesObjs =
            [ objectFilePath buildTargetDir objExtension src
            | src <- extraSources
            ]
        -- What every link but a library's adds: the linker options given
        -- on the command line, the build info's libraries and their
        -- directories, frameworks, and the extra sources' objects.
        linkerOpts =
            mempty
                { ghcOptLinkOptions =
                    ["-static" | withFullyStaticExe build]
                        ++ optLinkerArgs opts
                , ghcOptLinkLibs =
                    if withFullyStaticExe build
                        then extraLibsStatic bi
                        else extraLibs bi
                , ghcOptLinkLibPath =
                    toNubListR $
                        if withFullyStaticExe build
                            then cleanedExtraLibDirsStatic
                            else cleanedExtraLibDirs
                , ghcOptLinkFrameworks = toNubListR $ map getSymbolicPath $ PD.frameworks bi
                , ghcOptLinkFrameworkDirs = toNubListR $ PD.extraFrameworkDirs bi
                , ghcOptInputFiles = toNubListR extraSourcesObjs
                , ghcOptNoLink = Flag False
                , ghcOptRPaths = rpaths
                }

        linkExeLike name =
            [linkExecutable opts linkerOpts (wantedExeWay, buildOpts) targetDir name]

-- | Link a library component
linkLibrary ::
    UnitOptions ->
    SymbolicPath Pkg (Dir Artifacts) ->
    -- ^ The library target build directory
    [SymbolicPath Pkg (Dir Lib)] ->
    -- ^ The @extra-lib-dirs@, as written
    Library ->
    ComponentLocalBuildInfo ->
    [SymbolicPath Pkg File] ->
    -- ^ Extra build sources (that are compiled to objects)
    NubListR FilePath ->
    -- ^ A list with the runtime-paths (rpaths), or empty if not linking dynamically
    [BuildWay] ->
    -- ^ Wanted build ways
    [GhcStep]
linkLibrary opts buildTargetDir cleanedExtraLibDirs lib clbi extraSources rpaths wantedWays
    -- Nothing to link without the static way's objects.
    | null (objectsOf StaticWay) = []
    | otherwise = concatMap linkWay wantedWays
  where
    build = optBuildOptions opts
    platform = optPlatform opts
    compiler_id = compilerId (optCompiler opts)
    uid = componentUnitId clbi
    libBi = libBuildInfo lib
    vanillaLibFilePath = buildTargetDir </> makeRelativePathEx (mkLibName uid)
    profileLibFilePath = buildTargetDir </> makeRelativePathEx (mkProfLibName uid)
    sharedLibFilePath =
        buildTargetDir
            </> makeRelativePathEx (mkSharedLibName platform compiler_id uid)
    profSharedLibFilePath =
        buildTargetDir
            </> makeRelativePathEx (mkProfSharedLibName platform compiler_id uid)
    staticLibFilePath =
        buildTargetDir
            </> makeRelativePathEx (mkStaticLibName platform compiler_id uid)
    bytecodeLibFilePath =
        buildTargetDir
            </> makeRelativePathEx (mkBytecodeLibName compiler_id uid)
    ghciLibFilePath = buildTargetDir </> makeRelativePathEx (mkGHCiLibName uid)
    ghciProfLibFilePath = buildTargetDir </> makeRelativePathEx (mkGHCiProfLibName uid)

    -- The objects of a way: the modules' and the extra sources'.
    -- Cabal's @getHaskellObjects@ listed the @-split-objs@ directories
    -- here; latti never sets @-split-objs@, which GHC dropped in 9.0.
    objectsOf :: BuildWay -> [SymbolicPath Pkg File]
    objectsOf w = haskellObjects (buildWayObjectExtension objExtension w) ++ map (objectFilePath buildTargetDir (buildWayObjectExtension objExtension w)) extraSources

    bytecodeObjectsOf :: BuildWay -> [SymbolicPath Pkg File]
    bytecodeObjectsOf companion_way = haskellObjects "gbc" ++ map (objectFilePath buildTargetDir (buildWayObjectExtension objExtension companion_way)) extraSources

    haskellObjects :: String -> [SymbolicPath Pkg File]
    haskellObjects wanted_obj_ext =
        [ buildTargetDir </> makeRelativePathEx (ModuleName.toFilePath x <.> wanted_obj_ext)
        | x <- allLibModules lib clbi
        ]

    -- A library's links name each object file, where an executable's
    -- names the modules.
    ghcBaseLinkArgs :: GhcOptions
    ghcBaseLinkArgs =
        linkGhcOptions opts libBi clbi
            <> mempty
                { ghcOptExtra = hcStaticOptions GHC libBi
                , ghcOptNoAutoLinkPackages = toFlag True
                }

    -- The shared library's link, with the dependencies as -package
    -- arguments, so that GHC gives the linker their library paths.
    ghcSharedLinkArgs :: [SymbolicPath Pkg File] -> GhcOptions
    ghcSharedLinkArgs dynObjectFiles =
        ghcBaseLinkArgs
            { ghcOptShared = toFlag True
            , ghcOptDynLinkMode = toFlag GhcDynamicOnly
            , ghcOptInputFiles = toNubListR $ map coerceSymbolicPath dynObjectFiles
            , ghcOptOutputFile = toFlag sharedLibFilePath
            , ghcOptDylibName = mempty
            , ghcOptLinkLibs = extraLibs libBi
            , ghcOptLinkLibPath = toNubListR cleanedExtraLibDirs
            , ghcOptLinkFrameworks = toNubListR $ map getSymbolicPath $ PD.frameworks libBi
            , ghcOptLinkFrameworkDirs =
                toNubListR $ PD.extraFrameworkDirs libBi
            , ghcOptRPaths = rpaths
            }
    ghcProfSharedLinkArgs pdynObjectFiles =
        ghcBaseLinkArgs
            { ghcOptShared = toFlag True
            , ghcOptProfilingMode = toFlag True
            , ghcOptProfilingAuto = profDetailLevelFlag True (withProfLibDetail build)
            , ghcOptDynLinkMode = toFlag GhcDynamicOnly
            , ghcOptInputFiles = toNubListR pdynObjectFiles
            , ghcOptOutputFile = toFlag profSharedLibFilePath
            , ghcOptDylibName = mempty
            , ghcOptLinkLibs = extraLibs libBi
            , ghcOptLinkLibPath = toNubListR cleanedExtraLibDirs
            , ghcOptLinkFrameworks = toNubListR $ map getSymbolicPath $ PD.frameworks libBi
            , ghcOptLinkFrameworkDirs =
                toNubListR $ PD.extraFrameworkDirs libBi
            , ghcOptRPaths = rpaths
            }
    -- The static library's link takes the @extra-lib-dirs@, not the
    -- @extra-lib-dirs-static@, as in Cabal.
    ghcStaticLinkArgs staticObjectFiles =
        ghcBaseLinkArgs
            { ghcOptStaticLib = toFlag True
            , ghcOptInputFiles = toNubListR $ map coerceSymbolicPath staticObjectFiles
            , ghcOptOutputFile = toFlag staticLibFilePath
            , ghcOptLinkLibs = extraLibs libBi
            , ghcOptLinkLibPath = toNubListR cleanedExtraLibDirs
            }
    ghcBytecodeLinkArgs objectFiles =
        (ghcSharedLinkArgs objectFiles)
            { ghcOptBytecodeLib = toFlag True
            , ghcOptInputFiles = toNubListR $ map coerceSymbolicPath objectFiles
            , ghcOptOutputFile = toFlag bytecodeLibFilePath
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
            [Link{linkWay = ProfDynWay, linkOptions = ghcProfSharedLinkArgs (objectsOf ProfDynWay)}]
        DynWay ->
            Link{linkWay = DynWay, linkOptions = ghcSharedLinkArgs (objectsOf DynWay)}
                -- The .gbc files were built with DynWay if both are enabled.
                : [ Link{linkWay = DynWay, linkOptions = ghcBytecodeLinkArgs (bytecodeObjectsOf DynWay)}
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
                , [ Link{linkWay = StaticWay, linkOptions = ghcStaticLinkArgs (objectsOf StaticWay)}
                  | withStaticLib build
                  ]
                , -- The .gbc files were built with `DynWay` if `DynWay` is enabled. Otherwise (this case),
                  -- the files are produced alongside `StaticWay`.
                  [ Link{linkWay = StaticWay, linkOptions = ghcBytecodeLinkArgs (bytecodeObjectsOf StaticWay)}
                  | withBytecodeLib build && (DynWay `notElem` wantedWays)
                  ]
                ]

-- | Link the executable resulting from building this component, be it an
-- executable, test, or benchmark component.
linkExecutable ::
    UnitOptions ->
    GhcOptions ->
    -- ^ The linker-specific GHC options
    (BuildWay, BuildWay -> GhcOptions) ->
    -- ^ The wanted build ways and corresponding GhcOptions that were
    -- used to compile the modules in that way.
    SymbolicPath Pkg (Dir Build) ->
    -- ^ The target dir (not the same as build target dir, see Note
    -- [Build Target Dir vs Target Dir] in Latti.Analysis.Sources)
    UnqualComponentName ->
    -- ^ Name of executable-like target
    GhcStep
linkExecutable opts linkerOpts (way, buildOpts) targetDir targetName =
    Link{linkWay = way, linkOptions = linkOpts{ghcOptOutputFile = toFlag target}}
  where
    baseOpts = buildOpts way
    linkOpts =
        baseOpts
            `mappend` linkerOpts
            `mappend` mempty
                { -- If there are no input Haskell files we pass -no-hs-main, and
                  -- assume there is a main function in another non-haskell object
                  ghcOptLinkNoHsMain = toFlag (ghcOptInputFiles baseOpts == mempty)
                }
    target = targetDir </> makeRelativePathEx (exeTargetName (optPlatform opts) targetName)

-- | Link a foreign library component
linkFLib ::
    UnitOptions ->
    ForeignLib ->
    BuildInfo ->
    GhcOptions ->
    -- ^ The linker-specific GHC options
    (BuildWay, BuildWay -> GhcOptions) ->
    -- ^ The wanted build ways and corresponding GhcOptions that were
    -- used to compile the modules in that way.
    SymbolicPath Pkg (Dir Build) ->
    -- ^ The target dir (not the same as build target dir, see Note
    -- [Build Target Dir vs Target Dir] in Latti.Analysis.Sources)
    [GhcStep]
linkFLib opts flib bi linkerOpts (way, buildOpts) targetDir =
    [ Link{linkWay = way, linkOptions = linkOpts{ghcOptOutputFile = toFlag outFile}}
    , Rename{renameFrom = outFile, renameTo = targetDir </> makeRelativePathEx (flibTargetName (optPlatform opts) flib)}
    ]
  where
    comp = optCompiler opts

    -- Instruct GHC to link against libHSrts.
    rtsLinkOpts :: GhcOptions
    rtsLinkOpts
        | supportsFLinkRts =
            mempty
                { ghcOptLinkRts = toFlag True
                }
        | otherwise =
            mempty
                { ghcOptLinkLibs = rtsOptLinkLibs
                , ghcOptLinkLibPath = toNubListR $ map makeSymbolicPath $ rtsLibPaths rtsInfo
                }
      where
        threaded = hasThreaded bi
        supportsFLinkRts = compilerVersion comp >= mkVersion [9, 0]
        rtsInfo = extractRtsInfo opts
        rtsOptLinkLibs =
            [ if withDynFLib flib
                then
                    if threaded
                        then dynRtsThreadedLib (rtsDynamicInfo rtsInfo)
                        else dynRtsVanillaLib (rtsDynamicInfo rtsInfo)
                else
                    if threaded
                        then statRtsThreadedLib (rtsStaticInfo rtsInfo)
                        else statRtsVanillaLib (rtsStaticInfo rtsInfo)
            ]

    linkOpts :: GhcOptions
    linkOpts = case foreignLibType flib of
        ForeignLibNativeShared ->
            buildOpts way
                `mappend` linkerOpts
                `mappend` rtsLinkOpts
                `mappend` mempty
                    { ghcOptLinkNoHsMain = toFlag True
                    , ghcOptShared = toFlag True
                    , ghcOptFPic = toFlag True
                    , ghcOptLinkModDefFiles = toNubListR $ fmap getSymbolicPath $ foreignLibModDefFile flib
                    }
        ForeignLibNativeStatic ->
            -- 'unsupportedForeignLibs' rejects this before the build
            -- ("Latti.Provider").
            cabalBug "static libraries not yet implemented"
        ForeignLibTypeUnknown ->
            cabalBug "unknown foreign lib type"
    -- Built under the name that gives it its soname, then renamed.
    buildName = flibBuildName (optPlatform opts) flib
    outFile = targetDir </> makeRelativePathEx buildName

-- | The runtime paths of the component's dynamic links: on a platform
-- latti sets them on, the dynamic library directories of the libraries
-- the unit depends on, as their records give them, then the
-- component's @extra-lib-dirs@. Cabal's @getRPaths@.
runtimePaths :: UnitOptions -> TargetInfo -> NubListR FilePath
runtimePaths opts target
    | supportRPaths hostOS =
        let libraryPaths = dependencyLibraryPaths opts (targetCLBI target)
            hostPref = case hostOS of
                OSX -> "@loader_path"
                _ -> "$ORIGIN"
            relPath p = if isRelative p then hostPref </> p else p
         in toNubListR (map relPath libraryPaths)
                <> toNubListR (map getSymbolicPath $ extraLibDirs bi)
    | otherwise = mempty
  where
    bi = componentBuildInfo (targetComponent target)
    Platform _ hostOS = optPlatform opts
    compid = compilerId (optCompiler opts)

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
-- id. Prefix-relative when the build options ask for a relocatable build.
-- Cabal's @depLibraryPaths@, not in place.
dependencyLibraryPaths :: UnitOptions -> ComponentLocalBuildInfo -> [FilePath]
dependencyLibraryPaths opts clbi =
    let installDirs = componentInstallDirs (componentUnitId clbi)
        executable = case clbi of
            ExeComponentLocalBuildInfo{} -> True
            _ -> False
        relDir
            | executable = InstallDirs.bindir installDirs
            | otherwise = InstallDirs.libdir installDirs

        components = Graph.fromDistinctList (optComponents opts)
        internalDeps =
            [ uid
            | (uid, _) <- componentPackageDeps clbi
            , sub_target <- optComponents opts
            , componentUnitId (targetCLBI sub_target) == uid
            ]
        internalLibs =
            [ InstallDirs.dynlibdir (componentInstallDirs (componentUnitId (targetCLBI sub_target)))
            | sub_target <- case Graph.closure components internalDeps of
                Nothing -> error $ "dependencyLibraryPaths: missing uids " ++ unwords (map prettyShow internalDeps)
                Just clos -> Graph.revTopSort (Graph.fromDistinctList clos)
            ]

        external_ipkgs = filter is_external (PackageIndex.allPackages (optDependencies opts))
        is_external ipkg = InstalledPackageInfo.installedUnitId ipkg `notElem` internalDeps
        -- First look for dynamic libraries in `dynamic-library-dirs`, and use
        -- `library-dirs` as a fall back.
        getDynDir pkg = case InstalledPackageInfo.libraryDynDirs pkg of
            [] -> InstalledPackageInfo.libraryDirs pkg
            d -> d
        allDepLibDirs = concatMap getDynDir external_ipkgs

        -- Cabal canonicalised these here, which reads the file system;
        -- the records' paths are used as they are.
        allDepLibDirsC = internalLibs ++ allDepLibDirs

        p = InstallDirs.prefix installDirs
        prefixRelative l = isJust (stripPrefix p l)
        libPaths
            | relocatable (optBuildOptions opts)
            , prefixRelative relDir =
                map
                    ( \l ->
                        if prefixRelative l
                            then shortRelativePath relDir l
                            else l
                    )
                    allDepLibDirsC
            | otherwise = allDepLibDirsC
     in ordNub libPaths
  where
    componentInstallDirs :: UnitId -> InstallDirs.InstallDirs FilePath
    componentInstallDirs uid =
        InstallDirs.absoluteInstallDirs
            (optPackageId opts)
            uid
            (compilerInfo (optCompiler opts))
            InstallDirs.NoCopyDest
            (optPlatform opts)
            (optInstallDirs opts)

data DynamicRtsInfo = DynamicRtsInfo
    { dynRtsVanillaLib :: FilePath
    , dynRtsThreadedLib :: FilePath
    }

data StaticRtsInfo = StaticRtsInfo
    { statRtsVanillaLib :: FilePath
    , statRtsThreadedLib :: FilePath
    }

data RtsInfo = RtsInfo
    { rtsDynamicInfo :: DynamicRtsInfo
    , rtsStaticInfo :: StaticRtsInfo
    , rtsLibPaths :: [FilePath]
    }

-- | The RTS's libraries, for a foreign library's link with a GHC that
-- cannot link it itself (before 9.0): their names, which hardcode
-- @HSrts-ghc<version>@ for the dynamic ones, and the @rts@ record's
-- library directories.
extractRtsInfo :: UnitOptions -> RtsInfo
extractRtsInfo opts =
    case PackageIndex.lookupPackageName (optDependencies opts) (mkPackageName "rts") of
        [(_, [rts])] -> aux rts
        _otherwise -> error "No (or multiple) ghc rts package is registered"
  where
    aux rts =
        RtsInfo
            { rtsDynamicInfo =
                DynamicRtsInfo
                    { dynRtsVanillaLib = withGhcVersion "HSrts"
                    , dynRtsThreadedLib = withGhcVersion "HSrts_thr"
                    }
            , rtsStaticInfo =
                StaticRtsInfo
                    { statRtsVanillaLib = "HSrts"
                    , statRtsThreadedLib = "HSrts_thr"
                    }
            , rtsLibPaths = InstalledPackageInfo.libraryDirs rts
            }
    withGhcVersion = (++ ("-ghc" ++ prettyShow (compilerVersion (optCompiler opts))))

-- | Whether the build info links the threaded RTS: which RTS a foreign
-- library links, with a GHC without @-flink-rts@.
hasThreaded :: BuildInfo -> Bool
hasThreaded bi = "-threaded" `elem` ghc
  where
    PerCompilerFlavor ghc _ = options bi

-- | The modules a library's objects are for: its own, and for an
-- instantiated library the modules its signatures are filled with.
allLibModules :: Library -> ComponentLocalBuildInfo -> [ModuleName.ModuleName]
allLibModules lib clbi =
    ordNub $
        explicitLibModules lib
            ++ case clbi of
                LibComponentLocalBuildInfo{componentInstantiatedWith = insts} -> map fst insts
                _ -> []
