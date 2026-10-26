{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RankNTypes #-}

-- | The link actions of a component: Cabal's @linkOrLoadComponent@ with
-- its option computation kept and its spawns gone (PLAN.md, action graph
-- step 3). 'linkSteps' is a pure function to the 'Step's that make a
-- library's archives and shared libraries per wanted way, an executable,
-- or a foreign library. The repl is gone with it: latti has no @repl@.
--
-- Everything here is a function of the configuration: the runtime paths
-- ('getRPaths') are the dependencies' library directories as their
-- records give them, and the @extra-lib-dirs@ go to the linker as
-- written (Cabal dropped the ones that did not exist, and canonicalised
-- the former; step 4 of the plan took both out).
module Distribution.Simple.GHC.Build.Link
  ( linkSteps
  , getRPaths
  ) where

import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import qualified Distribution.InstalledPackageInfo as InstalledPackageInfo
import qualified Distribution.ModuleName as ModuleName
import Distribution.Package
import Distribution.PackageDescription as PD
import Distribution.PackageDescription.Utils (cabalBug)
import Distribution.Pretty
import Distribution.Simple.BuildPaths
import Distribution.Simple.BuildWay
import Distribution.Simple.Compiler
import Distribution.Simple.GHC.Build.Utils
  ( exeTargetName
  , flibBuildName
  , flibTargetName
  , objectFilePath
  , withDynFLib
  )
import qualified Distribution.Simple.GHC.Internal as Internal
import Distribution.Simple.LocalBuildInfo
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.Program
import Distribution.Simple.Program.GHC
import Distribution.Simple.Setup.Common
import Distribution.System
import Distribution.Types.ComponentLocalBuildInfo
import Distribution.Types.TargetInfo
import Distribution.Utils.NubList
import Distribution.Utils.Path
import Distribution.Version
import Latti.Action (Candidates (..), Step (..))

import System.FilePath
  ( isRelative
  )

-- | The link actions of the component. None for an indefinite component.
linkSteps
  :: LocalBuildInfo
  -> TargetInfo
  -- ^ The component as built
  -> [SymbolicPath Pkg File]
  -- ^ The full list of extra build sources (all C, C++, Js,
  -- Asm, and Cmm sources), which are compiled to object files
  -> Maybe (SymbolicPath Pkg File, [SymbolicPath Pkg File])
  -- ^ The candidate C sources, whose objects are inputs if they were
  -- written, and the 'Discover' output that says which were
  -> (SymbolicPath Pkg (Dir Artifacts), SymbolicPath Pkg (Dir Build))
  -- ^ The build target dir, and the target dir.
  -- See Note [Build Target Dir vs Target Dir] in Latti.Analysis.Component
  -> ((Bool -> [BuildWay], Bool -> BuildWay, BuildWay), BuildWay -> GhcOptions)
  -- ^ The set of build ways wanted based on the user opts, and a function to
  -- convert a build way into the set of ghc options that were used to build
  -- that way.
  -> ([SymbolicPath Pkg (Dir Lib)], [SymbolicPath Pkg (Dir Lib)])
  -- ^ The @extra-lib-dirs@ and @extra-lib-dirs-static@
  -> NubListR FilePath
  -- ^ The runtime paths, empty unless linking dynamically
  -> [Step]
linkSteps
  lbi
  target
  extraSources
  candidates
  (buildTargetDir, targetDir)
  ((wantedLibWays, wantedFLibWay, wantedExeWay), buildOpts)
  (cleanedExtraLibDirs, cleanedExtraLibDirsStatic)
  rpaths
    | componentIsIndefinite clbi = []
    | otherwise = case component of
        CLib lib -> linkLibrary buildTargetDir cleanedExtraLibDirs lib lbi clbi extraSources candidates rpaths (wantedLibWays isIndef)
        CFLib flib -> linkFLib flib bi lbi linkerOpts (wantedFLibWay (withDynFLib flib), buildOpts) targetDir (candidatesIn objExtension)
        CExe exe -> linkExeLike (exeName exe)
        CTest test -> linkExeLike (testName test)
        CBench bench -> linkExeLike (benchmarkName bench)
    where
      component = targetComponent target
      bi = componentBuildInfo component
      clbi = targetCLBI target
      isIndef = componentIsIndefinite clbi

      extraSourcesObjs :: [SymbolicPath Pkg File]
      extraSourcesObjs =
        [ objectFilePath buildTargetDir objExtension src
        | src <- extraSources
        ]
      -- The candidates' objects with this extension, and the file that
      -- says which were written.
      candidatesIn :: String -> Maybe Candidates
      candidatesIn ext =
        fmap
          ( \(discovered, sources) ->
              Candidates
                { candidatesDiscovered = discovered
                , candidateObjects = [(src, objectFilePath buildTargetDir ext src) | src <- sources]
                }
          )
          candidates

      -- TODO: Shouldn't we use withStaticLib for libraries and something else
      -- for foreign libs in the three cases where we use `withFullyStaticExe` below?
      linkerOpts =
        mempty
          { ghcOptLinkOptions =
              [ "-static"
              | withFullyStaticExe lbi
              ]
                -- Pass extra `ld-options` given
                -- through to GHC's linker.
                ++ maybe
                  []
                  programOverrideArgs
                  (lookupProgram ldProgram (withPrograms lbi))
          , ghcOptLinkLibs =
              if withFullyStaticExe lbi
                then extraLibsStatic bi
                else extraLibs bi
          , ghcOptLinkLibPath =
              toNubListR $
                if withFullyStaticExe lbi
                  then cleanedExtraLibDirsStatic
                  else cleanedExtraLibDirs
          , ghcOptLinkFrameworks = toNubListR $ map getSymbolicPath $ PD.frameworks bi
          , ghcOptLinkFrameworkDirs = toNubListR $ PD.extraFrameworkDirs bi
          , ghcOptInputFiles = toNubListR extraSourcesObjs
          , ghcOptNoLink = Flag False
          , ghcOptRPaths = rpaths
          }

      linkExeLike name =
        [linkExecutable linkerOpts (wantedExeWay, buildOpts) targetDir name lbi (candidatesIn objExtension)]

-- | Link a library component
linkLibrary
  :: SymbolicPath Pkg (Dir Artifacts)
  -- ^ The library target build directory
  -> [SymbolicPath Pkg (Dir Lib)]
  -- ^ The list of extra lib dirs that exist (aka "cleaned")
  -> Library
  -> LocalBuildInfo
  -> ComponentLocalBuildInfo
  -> [SymbolicPath Pkg File]
  -- ^ Extra build sources (that are compiled to objects)
  -> Maybe (SymbolicPath Pkg File, [SymbolicPath Pkg File])
  -- ^ Candidate C sources, and the 'Discover' output
  -> NubListR FilePath
  -- ^ A list with the runtime-paths (rpaths), or empty if not linking dynamically
  -> [BuildWay]
  -- ^ Wanted build ways
  -> [Step]
linkLibrary buildTargetDir cleanedExtraLibDirs lib lbi clbi extraSources candidates rpaths wantedWays
  -- ROMES: Why exactly branch on staticObjectFiles, rather than any other build
  -- kind that we might have wanted instead?
  -- This would be simpler by not adding every object to the invocation, and
  -- rather using module names.
  | null (objectsOf StaticWay) = []
  | otherwise = concatMap linkWay wantedWays
  where
    compiler_id = compilerId comp
    comp = compiler lbi
    uid = componentUnitId clbi
    libBi = libBuildInfo lib
    vanillaLibFilePath = buildTargetDir </> makeRelativePathEx (mkLibName uid)
    profileLibFilePath = buildTargetDir </> makeRelativePathEx (mkProfLibName uid)
    sharedLibFilePath =
      buildTargetDir
        </> makeRelativePathEx (mkSharedLibName (hostPlatform lbi) compiler_id uid)
    profSharedLibFilePath =
      buildTargetDir
        </> makeRelativePathEx (mkProfSharedLibName (hostPlatform lbi) compiler_id uid)
    staticLibFilePath =
      buildTargetDir
        </> makeRelativePathEx (mkStaticLibName (hostPlatform lbi) compiler_id uid)
    bytecodeLibFilePath =
      buildTargetDir
        </> makeRelativePathEx (mkBytecodeLibName compiler_id uid)
    ghciLibFilePath = buildTargetDir </> makeRelativePathEx (Internal.mkGHCiLibName uid)
    ghciProfLibFilePath = buildTargetDir </> makeRelativePathEx (Internal.mkGHCiProfLibName uid)

    -- The objects of a way: the modules', the extra sources', and apart
    -- the candidates'. Cabal's @getHaskellObjects@ listed the
    -- @-split-objs@ directories here; latti never sets @-split-objs@,
    -- which GHC dropped in 9.0.
    objectsOf :: BuildWay -> [SymbolicPath Pkg File]
    objectsOf w = haskellObjects (buildWayObjectExtension objExtension w) ++ map (objectFilePath buildTargetDir (buildWayObjectExtension objExtension w)) extraSources
    candidatesOf :: BuildWay -> Maybe Candidates
    candidatesOf w =
      fmap
        ( \(discovered, sources) ->
            Candidates
              { candidatesDiscovered = discovered
              , candidateObjects = [(src, objectFilePath buildTargetDir (buildWayObjectExtension objExtension w) src) | src <- sources]
              }
        )
        candidates

    bytecodeObjectsOf :: BuildWay -> [SymbolicPath Pkg File]
    bytecodeObjectsOf companion_way = haskellObjects "gbc" ++ map (objectFilePath buildTargetDir (buildWayObjectExtension objExtension companion_way)) extraSources
    bytecodeCandidatesOf = candidatesOf

    haskellObjects :: String -> [SymbolicPath Pkg File]
    haskellObjects wanted_obj_ext =
      [ buildTargetDir </> makeRelativePathEx (ModuleName.toFilePath x <.> wanted_obj_ext)
      | x <- allLibModules lib clbi
      ]

    -- I'm fairly certain that, just like the executable, we can keep just the
    -- module input list, and point to the right sources dir (as is already
    -- done), and GHC will pick up the right suffix (p_ for profile, dyn_ when
    -- -shared...). The downside to doing this is that GHC would have to
    -- reconstruct the module graph again.
    -- That would mean linking the lib would be just like the executable, and
    -- we could more easily merge the two.
    --
    -- Right now, instead, we pass the path to each object file.
    ghcBaseLinkArgs :: GhcOptions
    ghcBaseLinkArgs =
      Internal.linkGhcOptions (toolVerbosity lbi) lbi libBi clbi
        <> mempty
          { ghcOptExtra = hcStaticOptions GHC libBi
          , ghcOptNoAutoLinkPackages = toFlag True
          }

    -- After the relocation lib is created we invoke ghc -shared
    -- with the dependencies spelled out as -package arguments
    -- and ghc invokes the linker with the proper library paths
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
        , ghcOptProfilingAuto =
            Internal.profDetailLevelFlag
              True
              (withProfLibDetail lbi)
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
    ghcStaticLinkArgs staticObjectFiles =
      ghcBaseLinkArgs
        { ghcOptStaticLib = toFlag True
        , ghcOptInputFiles = toNubListR $ map coerceSymbolicPath staticObjectFiles
        , ghcOptOutputFile = toFlag staticLibFilePath
        , ghcOptLinkLibs = extraLibs libBi
        , -- TODO: Shouldn't this use cleanedExtraLibDirsStatic instead?
          ghcOptLinkLibPath = toNubListR cleanedExtraLibDirs
        }
    ghcBytecodeLinkArgs objectFiles =
      (ghcSharedLinkArgs objectFiles)
        { ghcOptBytecodeLib = toFlag True
        , ghcOptInputFiles = toNubListR $ map coerceSymbolicPath objectFiles
        , ghcOptOutputFile = toFlag bytecodeLibFilePath
        }

    -- See doc/internal/bytecode-libraries.md for how the chosen companion
    -- way determines which .gbc files get packed into the .bytecodelib.
    linkWay :: BuildWay -> [Step]
    linkWay = \case
      ProfWay ->
        Archive{archiveTarget = profileLibFilePath, archiveObjects = objectsOf ProfWay, archiveCandidates = candidatesOf ProfWay, archiveStrip = False}
          : [ CombineObjects{combineTarget = ghciProfLibFilePath, combineObjects = objectsOf ProfWay, combineCandidates = candidatesOf ProfWay}
            | withGHCiLib lbi
            ]
      ProfDynWay ->
        [Link{linkWay = ProfDynWay, linkOptions = ghcProfSharedLinkArgs (objectsOf ProfDynWay), linkCandidates = candidatesOf ProfDynWay, linkStrip = False}]
      DynWay ->
        Link{linkWay = DynWay, linkOptions = ghcSharedLinkArgs (objectsOf DynWay), linkCandidates = candidatesOf DynWay, linkStrip = False}
          -- The .gbc files were built with DynWay if both are enabled.
          : [ Link{linkWay = DynWay, linkOptions = ghcBytecodeLinkArgs (bytecodeObjectsOf DynWay), linkCandidates = bytecodeCandidatesOf DynWay, linkStrip = False}
            | withBytecodeLib lbi
            ]
      StaticWay ->
        concat
          [ [ Archive{archiveTarget = vanillaLibFilePath, archiveObjects = objectsOf StaticWay, archiveCandidates = candidatesOf StaticWay, archiveStrip = False}
            | withVanillaLib lbi
            ]
          , [ CombineObjects{combineTarget = ghciLibFilePath, combineObjects = objectsOf StaticWay, combineCandidates = candidatesOf StaticWay}
            | withVanillaLib lbi && withGHCiLib lbi
            ]
          , [ Link{linkWay = StaticWay, linkOptions = ghcStaticLinkArgs (objectsOf StaticWay), linkCandidates = candidatesOf StaticWay, linkStrip = False}
            | withStaticLib lbi
            ]
          , -- The .gbc files were built with `DynWay` if `DynWay` is enabled. Otherwise (this case),
            -- the files are produced alongside `StaticWay`.
            [ Link{linkWay = StaticWay, linkOptions = ghcBytecodeLinkArgs (bytecodeObjectsOf StaticWay), linkCandidates = bytecodeCandidatesOf StaticWay, linkStrip = False}
            | withBytecodeLib lbi && (DynWay `notElem` wantedWays)
            ]
          ]

-- | Link the executable resulting from building this component, be it an
-- executable, test, or benchmark component.
linkExecutable
  :: GhcOptions
  -- ^ The linker-specific GHC options
  -> (BuildWay, BuildWay -> GhcOptions)
  -- ^ The wanted build ways and corresponding GhcOptions that were
  -- used to compile the modules in that way.
  -> SymbolicPath Pkg (Dir Build)
  -- ^ The target dir (2024-01:note: not the same as build target
  -- dir, see Note [Build Target Dir vs Target Dir] in Latti.Analysis.Component)
  -> UnqualComponentName
  -- ^ Name of executable-like target
  -> LocalBuildInfo
  -> Maybe Candidates
  -- ^ Candidate objects
  -> Step
linkExecutable linkerOpts (way, buildOpts) targetDir targetName lbi candidateObjs =
  Link{linkWay = way, linkOptions = linkOpts{ghcOptOutputFile = toFlag target}, linkCandidates = candidateObjs, linkStrip = False}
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

    -- Work around old GHCs not relinking in this
    -- situation, see #3294
    target = targetDir </> makeRelativePathEx (exeTargetName (hostPlatform lbi) targetName)

-- | Link a foreign library component
linkFLib
  :: ForeignLib
  -> BuildInfo
  -> LocalBuildInfo
  -> GhcOptions
  -- ^ The linker-specific GHC options
  -> (BuildWay, BuildWay -> GhcOptions)
  -- ^ The wanted build ways and corresponding GhcOptions that were
  -- used to compile the modules in that way.
  -> SymbolicPath Pkg (Dir Build)
  -- ^ The target dir (2024-01:note: not the same as build target
  -- dir, see Note [Build Target Dir vs Target Dir] in Latti.Analysis.Component)
  -> Maybe Candidates
  -- ^ Candidate objects
  -> [Step]
linkFLib flib bi lbi linkerOpts (way, buildOpts) targetDir candidateObjs =
  [ Link{linkWay = way, linkOptions = linkOpts{ghcOptOutputFile = toFlag outFile}, linkCandidates = candidateObjs, linkStrip = False}
  , Rename{renameFrom = outFile, renameTo = targetDir </> makeRelativePathEx (flibTargetName lbi flib)}
  ]
  where
    comp = compiler lbi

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
        rtsInfo = extractRtsInfo lbi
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
        -- this should be caught by buildFLib
        -- (and if we do implement this, we probably don't even want to call
        -- ghc here, but rather Ar.createArLibArchive or something)
        cabalBug "static libraries not yet implemented"
      ForeignLibTypeUnknown ->
        cabalBug "unknown foreign lib type"
    -- We build under a (potentially) different filename to set a
    -- soname on supported platforms.  See also the note for
    -- @flibBuildName@.
    buildName = flibBuildName lbi flib
    outFile = targetDir </> makeRelativePathEx buildName

-- | Calculate the RPATHs for the component we are building.
--
-- Calculates relative RPATHs when 'relocatable' is set.
getRPaths
  :: LocalBuildInfo
  -> TargetInfo
  -- ^ The component as built
  -> NubListR FilePath
getRPaths lbi target =
  let
    bi = componentBuildInfo (targetComponent target)
    clbi = targetCLBI target

    (Platform _ hostOS) = hostPlatform lbi
    compid = compilerId . compiler $ lbi

    -- The list of RPath-supported operating systems below reflects the
    -- platforms on which Cabal's RPATH handling is tested. It does _NOT_
    -- reflect whether the OS supports RPATH.

    -- E.g. when this comment was written, the *BSD operating systems were
    -- untested with regards to Cabal RPATH handling, and were hence set to
    -- 'False', while those operating systems themselves do support RPATH.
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
  -- Do _not_ add a default case so that we get a warning here when a new OS
  -- is added.

   in if supportRPaths hostOS
        then
          let libraryPaths = depLibraryPaths False (relocatable lbi) lbi clbi
              hostPref = case hostOS of
                OSX -> "@loader_path"
                _ -> "$ORIGIN"
              relPath p = if isRelative p then hostPref </> p else p
           in toNubListR (map relPath libraryPaths)
                <> toNubListR (map getSymbolicPath $ extraLibDirs bi)
        else mempty

data DynamicRtsInfo = DynamicRtsInfo
  { dynRtsVanillaLib :: FilePath
  , dynRtsThreadedLib :: FilePath
  , dynRtsDebugLib :: FilePath
  , dynRtsEventlogLib :: FilePath
  , dynRtsThreadedDebugLib :: FilePath
  , dynRtsThreadedEventlogLib :: FilePath
  }

data StaticRtsInfo = StaticRtsInfo
  { statRtsVanillaLib :: FilePath
  , statRtsThreadedLib :: FilePath
  , statRtsDebugLib :: FilePath
  , statRtsEventlogLib :: FilePath
  , statRtsThreadedDebugLib :: FilePath
  , statRtsThreadedEventlogLib :: FilePath
  , statRtsProfilingLib :: FilePath
  , statRtsThreadedProfilingLib :: FilePath
  }

data RtsInfo = RtsInfo
  { rtsDynamicInfo :: DynamicRtsInfo
  , rtsStaticInfo :: StaticRtsInfo
  , rtsLibPaths :: [FilePath]
  }

-- | Extract (and compute) information about the RTS library
--
-- TODO: This hardcodes the name as @HSrts-ghc<version>@. I don't know if we can
-- find this information somewhere. We can lookup the 'hsLibraries' field of
-- 'InstalledPackageInfo' but it will tell us @["HSrts", "Cffi"]@, which
-- doesn't really help.
extractRtsInfo :: LocalBuildInfo -> RtsInfo
extractRtsInfo lbi =
  case PackageIndex.lookupPackageName
    (installedPkgs lbi)
    (mkPackageName "rts") of
    [(_, [rts])] -> aux rts
    _otherwise -> error "No (or multiple) ghc rts package is registered"
  where
    aux :: InstalledPackageInfo -> RtsInfo
    aux rts =
      RtsInfo
        { rtsDynamicInfo =
            DynamicRtsInfo
              { dynRtsVanillaLib = withGhcVersion "HSrts"
              , dynRtsThreadedLib = withGhcVersion "HSrts_thr"
              , dynRtsDebugLib = withGhcVersion "HSrts_debug"
              , dynRtsEventlogLib = withGhcVersion "HSrts_l"
              , dynRtsThreadedDebugLib = withGhcVersion "HSrts_thr_debug"
              , dynRtsThreadedEventlogLib = withGhcVersion "HSrts_thr_l"
              }
        , rtsStaticInfo =
            StaticRtsInfo
              { statRtsVanillaLib = "HSrts"
              , statRtsThreadedLib = "HSrts_thr"
              , statRtsDebugLib = "HSrts_debug"
              , statRtsEventlogLib = "HSrts_l"
              , statRtsThreadedDebugLib = "HSrts_thr_debug"
              , statRtsThreadedEventlogLib = "HSrts_thr_l"
              , statRtsProfilingLib = "HSrts_p"
              , statRtsThreadedProfilingLib = "HSrts_thr_p"
              }
        , rtsLibPaths = InstalledPackageInfo.libraryDirs rts
        }
    withGhcVersion = (++ ("-ghc" ++ prettyShow (compilerVersion (compiler lbi))))

-- | Determine whether the given 'BuildInfo' is intended to link against the
-- threaded RTS. This is used to determine which RTS to link against when
-- building a foreign library with a GHC without support for @-flink-rts@.
hasThreaded :: BuildInfo -> Bool
hasThreaded bi = "-threaded" `elem` ghc
  where
    PerCompilerFlavor ghc _ = options bi
