{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE PatternSynonyms #-}

-- | The actions of one component, from the unit's setting
-- ("Latti.Analysis.Setting"), the component as the unit holds it and as
-- it is linked, and the inventory of its sources (DESIGN.md §8).
-- 'componentActions' is what Cabal's @buildComponent@ and
-- @GHC.build@ decided, as a list: a workspace component's module graph,
-- autogen, the preprocessing, the compiles, the extra sources, the links,
-- and the copies into the unit's directory. A pure function: everything
-- read from the file system is in the 'ComponentSources'
-- ("Latti.Analysis.Sources").
--
-- The GHC invocations are decided as what each adds to the component's
-- options ("Latti.Analysis.GhcStep"); here each becomes a command,
-- rendered from the unit's component ("Latti.Analysis.Ghc"; DESIGN.md
-- §8, commands are values), with what a workspace unit adds so that its
-- compiles say what they read (§11).
--
-- Cabal's driver also registers each library of a per-package build
-- into the package's internal db, for the components after it. No
-- in-library unit needs that (see "Distribution.Client.InLibrary"), and
-- a unit's registration is the register phase's, into the unit's own db
-- (DESIGN.md §9), so there is no register action here.
module Latti.Analysis.Component (
    componentActions,
    Discovery (..),
    namesCompilerPlugin,
) where

import Latti.Action
import Latti.Analysis.Compile (compileSteps)
import Latti.Analysis.ExtraSources (extraSourceSteps, objectFile)
import Latti.Analysis.Ghc (DynLink (..), GhcInvocation (..), Mode (..), readsResponseFiles, sourceSearchPath)
import qualified Latti.Analysis.Ghc as Ghc
import qualified Latti.Analysis.GhcStep as Step
import Latti.Analysis.Link (linkSteps, runtimePaths)
import Latti.Analysis.Linked (Linked (..))
import Latti.Analysis.Setting
import Latti.Analysis.Sources
import Latti.Cmd (Arg, argText, inputArg, outputArg, pathArg, textArg)
import Latti.Plugin (pluginModule, pluginPackage)
import qualified Latti.Unit as Unit

import Distribution.Types.Component (componentBuildInfo)
import Distribution.Simple.Build (AutogenFile, AutogenFileContents)
import qualified Distribution.ModuleName as ModuleName
import Distribution.Simple.BuildWay (BuildWay (..), buildWayInterfaceExtension, buildWayObjectExtension)
import Distribution.Simple.Errors (CabalException)
import Distribution.Simple.Flag (Flag)
import Distribution.Simple.GHC.Build.Utils (compilerBuildWay, isHaskell)
import Distribution.Simple.LocalBuildInfo (ComponentLocalBuildInfo, LocalBuildInfo)
import Distribution.Simple.PreProcess (Preprocessor (..), preprocessorInvocation)
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.ParStrat (ParStrat)
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.Generic (isAbsoluteOnAnyPlatform)
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.Path (getSymbolicPath, makeSymbolicPath)
import qualified Distribution.Utils.Path as Path
import Language.Haskell.Extension (Extension (..), KnownExtension (..))

import Data.List (isPrefixOf)
import Data.Maybe (fromMaybe)
import Distribution.Simple.Utils (ordNub)
import System.FilePath (dropExtension, isAbsolute, joinPath, normalise, replaceExtension, splitDirectories, takeExtension, (<.>), (</>))

-- | What a workspace unit's compiles are given so that they say what they
-- read (DESIGN.md §11): a discovery action runs the
-- dependency plugin, or @ghc -M@ with a compiler the plugin is not for,
-- before them; each dumps its interfaces; a C or C++ source's compile
-- writes the C compiler's dependency file.
data Discovery = Discovery
    { discoveryPlugin :: Maybe (FilePath, [FilePath])
    -- ^ The plugin's package db and what loading it reads, when the
    -- compiler runs it.
    , discoveryRoot :: FilePath
    -- ^ The project root, relative to the package directory.
    }

-- | The component's actions, in order.
componentActions ::
    Flag ParStrat ->
    Bool ->
    -- ^ Whether this component copies the package's data files: the first
    -- component of the unit does, so a unit copies them once
    Maybe Discovery ->
    -- ^ For a workspace unit, what its compiles are given
    [(AutogenFile, AutogenFileContents)] ->
    -- ^ The files its autogen action writes ("Latti.Analysis.Autogen")
    Setting ->
    -- ^ What its commands are rendered in
    Target ->
    -- ^ The component, as the unit holds it and as it is linked
    LocalBuildInfo ->
    ComponentLocalBuildInfo ->
    -- ^ What its preprocessors' invocations are made from
    ComponentSources ->
    Either CabalException [Action FilePath]
componentActions numJobs copyDataFiles discovery generated setting target0 lbi clbi ComponentSources{sourcesComponent, sourcesMain, sourcesModules, sourcesShipped, sourcesPreprocessed, sourcesInstallIncludes, sourcesDataFiles} = do
    -- The preprocessing: one action per source, with its hs-boot copy.
    preprocess <- fmap concat . sequence $
        [ do
            invocation <- preprocessorInvocation ppsPreprocessor (componentBuildInfo sourcesComponent) lbi clbi (ppsSourceDir, ppsSourceFile) (makeSymbolicPath buildTargetDir, stem <.> "hs")
            return $
                Preprocess
                    { ppPreprocessor = ppsPreprocessor
                    , ppSource = getSymbolicPath (ppsSourceDir Path.</> ppsSourceFile)
                    , ppOutput = ppOutputOf pps
                    , ppExtraOutputs = if ppsWritesC then [under (stem ++ "_hsc.c"), under (stem ++ "_hsc.h")] else []
                    , ppOptionalOutputs = [under (stem ++ ".chs.c") | ppsPreprocessor == C2hs]
                    , ppInvocation = invocation
                    }
                    : [ CopyFile
                        { copyFileFrom = replaceExtension (getSymbolicPath (ppsSourceDir Path.</> ppsSourceFile)) "hs-boot"
                        , copyFileTo = under (stem <.> "hs-boot")
                        }
                      | ppsHsBoot
                      ]
        | pps@PreprocessedSource{ppsPreprocessor, ppsSourceDir, ppsSourceFile, ppsHsBoot, ppsWritesC} <- sourcesPreprocessed
        , let stem = dropExtension (getSymbolicPath ppsSourceFile)
        ]

    -- The compiles, the extra sources, and the links. C sources are
    -- compiled after the Haskell modules, because they may depend on the
    -- stub headers the modules' compile writes (#842, #3294).
    (compile, buildInvocation) <- compileSteps numJobs setting target hsMainFile sourcesModules buildTargetDir finalModBuildWays
    let (extras, extraSources) = extraSourceSteps nonHsMainFile writtenCSources buildTargetDir wantedWays setting target
        link = linkSteps setting target extraSources (buildTargetDir, targetDir) (wantedWays, buildInvocation) rpaths

    -- What an installed package exposes beyond its libraries, copied
    -- into the unit's directory so that a dependent sees the same
    -- whether the unit came from a source distribution or a checkout
    -- (latti/README.md): the install-includes into include/,
    -- the data-files into data/.
    let installIncludes =
            [ CopyFile{copyFileFrom = getSymbolicPath found, copyFileTo = distPref </> ("include" </> name)}
            | (name, found) <- sourcesInstallIncludes
            ]
        dataFiles =
            [ CopyFile{copyFileFrom = getSymbolicPath source, copyFileTo = distPref </> ("data" </> name)}
            | copyDataFiles
            , (source, name) <- sourcesDataFiles
            ]

    -- Stripping, when asked for: of the linked binary or the static
    -- library, by the action that writes it (DESIGN.md §8).
    let strip step = case step of
            Link{} | not isLib, LBC.stripExes (settingBuildOptions setting) -> step{linkStrip = True}
            Archive{} | LBC.stripLibs (settingBuildOptions setting) -> step{archiveStrip = True}
            _ -> step

    -- The compiles that write something, with their invocations.
    let compiles =
            [ (outs, invocation)
            | Step.Compile{Step.compileWays = ways, Step.compileModules = modules, Step.compileInvocation = invocation} <- compile
            , let outs = compileOutputsOf ways modules invocation
            , not (null outs)
            ]
        workspace = case compiles of
            _ : _ -> discovery
            [] -> Nothing

        -- The component's closure (DESIGN.md §8): what its GHC actions
        -- are told of the units it depends on, in a response file of
        -- its own, which each passes in place of the arguments. A
        -- compiler that reads no response file is given the arguments.
        closureFile = buildTargetDir </> "closure.rsp"
        runsGhc = any (\step -> case step of Step.Compile{} -> True; Step.CompileExtra{} -> True; Step.Link{} -> True; _ -> False) (compile ++ extras ++ link)
        closure =
            [ Closure{closureFile = closureFile, closureStamp = buildTargetDir </> "closure.stamp", closureArguments = Ghc.closureArguments setting l}
            | readsResponseFiles (settingCompiler setting)
            , runsGhc
            ]
        -- A GHC action's arguments, with the closure's file where the
        -- closure's arguments go.
        ghcCommand :: GhcInvocation -> [Arg FilePath]
        ghcCommand = Ghc.ghcCommand setting target sourceDirs $ case closure of
            _ : _ -> [textArg "@" <> inputArg closureFile]
            [] -> Ghc.closureArguments setting l

        -- The module graph's files, in the component's build directory.
        makefile = buildTargetDir </> "modules.make"
        moduleJson = buildTargetDir </> "modules.json"
        dyndepFile = buildTargetDir </> "modules.dyndep"

        -- The module graph, with the flags of the first compile. The
        -- plugin is loaded in the compiler's way, which it is built in:
        -- dynamic, in place of the compile's way, since @-dynamic@ after
        -- @-static -dynamic-too@ only gets a warning, and before them GHC
        -- looks for the plugin's static interface. The plugin's own
        -- session has no way, as @ghc -M@'s has none. The two write the
        -- same makefile.
        --
        -- To load the plugin GHC loads the library of every unit the
        -- command line exposes, and fails on one that a link is still
        -- writing; a module graph is extracted before the units of the
        -- closure are built (DESIGN.md §8, §10). So the closure's file
        -- is not on the plugin's command line: the plugin is told of
        -- it, and gives its flags to the session once it is loaded.
        -- Not when the command names a compiler plugin, which GHC loads
        -- from one of those units before the frontend runs: the units
        -- are built by then.
        depend =
            [ Depend
                { dependCommand =
                    command
                        ++ concat
                            [ [textArg "-package-db", pathArg db, textArg "-plugin-package", textArg pluginPackage, textArg "--frontend", textArg pluginModule, textArg "-ffrontend-opt", outputArg moduleJson]
                            | Just (db, _) <- [discoveryPlugin]
                            ]
                        ++ told
                        ++ [textArg "-include-cpp-deps", textArg "-dep-makefile", outputArg makefile]
                , dependReads = maybe [] snd discoveryPlugin
                , dependMakefile = makefile
                , dependJson = moduleJson <$ discoveryPlugin
                , dependDyndep = dyndepFile
                , dependDepfile = dyndepFile <.> "d"
                , dependTargets = [out | (out : _, _) <- compiles]
                }
            | Just Discovery{discoveryPlugin} <- [workspace]
            , (_, invocation) : _ <- [compiles]
            , let graphed = case discoveryPlugin of
                    Nothing -> invocation{ghcMode = Just Dependencies}
                    Just _ -> invocation{ghcMode = Nothing, ghcDynLink = Just DynamicOnly}
                  whole = ghcCommand graphed
                  (command, told) = case (discoveryPlugin, closure) of
                    (Just _, _ : _)
                        | not (namesCompilerPlugin whole) ->
                            ( Ghc.ghcCommand setting target sourceDirs [] graphed
                            , [textArg "-ffrontend-opt=@" <> inputArg closureFile]
                            )
                    _ -> (whole, [])
            ]

        -- The interface dumps, under the component's build directory.
        -- GHC names a dump after the module's source path, so a source
        -- path that climbs out of the package (@..@) would climb out of
        -- the dump directory: it is padded by as many components as any
        -- of them climbs, the project root, relative to the package,
        -- among them.
        dumps =
            [ Dumps{dumpMakefile = makefile, dumpDirectory = buildTargetDir </> "dump-hi" </> joinPath (replicate climb "_")}
            | Just Discovery{discoveryRoot} <- [workspace]
            , let climb =
                    maximum . (0 :) $
                        leadingUps discoveryRoot
                            : [leadingUps dir | _ <- take 1 compiles, dir <- sourceSearchPath setting target sourceDirs buildTargetDir, not (isAbsolute dir)]
            ]
        leadingUps = length . takeWhile (== "..") . splitDirectories . normalise

        ghcStep :: Step.GhcStep -> Step FilePath
        ghcStep step = case step of
            Step.Compile{Step.compileWays = ways, Step.compileModules = modules, Step.compileInvocation = invocation} ->
                Compile
                    { compileWays = ways
                    , compileModules = modules
                    , compileCommand =
                        ghcCommand invocation
                            ++ concat [[textArg "-ddump-hi", textArg "-ddump-to-file", textArg "-dumpdir", pathArg dumpDirectory] | Dumps{dumpDirectory} <- dumps]
                    , compileOutputs = compileOutputsOf ways modules invocation
                    , compileDumps = case dumps of
                        d : _ -> Just d
                        [] -> Nothing
                    }
            Step.CopyDirectory{Step.copyFrom = from, Step.copyTo = to} -> CopyDirectory{copyFrom = from, copyTo = to}
            Step.CompileExtra{Step.extraSource = src, Step.extraWay = way, Step.extraInvocation = invocation} ->
                let obj = objectFile buildTargetDir (fromMaybe "o" (ghcObjSuffix invocation)) src
                    depfile = obj <.> "d"
                    -- The target is the object: GHC has the C compiler
                    -- write to a temporary name, and Ninja wants the
                    -- depfile to name the edge's output.
                    depArgs = [textArg "-MD", textArg "-MF", pathArg depfile, textArg "-MT", pathArg obj]
                    ext = takeExtension src
                    -- A C source a preprocessor wrote (hsc2hs's, c2hs's) is
                    -- absolute where the unit's directory is not below
                    -- its sources, so its object is declared beside it.
                    -- The command names a relative source relative to the
                    -- package directory, and GHC puts its object under
                    -- -odir by that relative path: -o says where the
                    -- declared object of an absolute one is.
                    placed
                        | isAbsoluteOnAnyPlatform src = invocation{ghcOutputFile = Just obj}
                        | otherwise = invocation
                    (invocation', written, readsTree) = case workspace of
                        Nothing -> (placed, Nothing, False)
                        Just _
                            | ext `elem` [".c"] -> (placed{ghcCcArguments = ghcCcArguments placed ++ depArgs}, Just depfile, False)
                            | ext `elem` [".cpp", ".cc", ".cxx", ".c++", ".C"] -> (placed{ghcCxxArguments = ghcCxxArguments placed ++ depArgs}, Just depfile, False)
                            | otherwise -> (placed, Nothing, True)
                 in CompileExtra
                        { extraSource = src
                        , extraWay = way
                        , extraCommand = ghcCommand invocation'
                        , extraObject = obj
                        , extraDepfile = written
                        , extraReadsTree = readsTree
                        }
            Step.Archive{Step.archiveTarget = t, Step.archiveObjects = objs} ->
                Archive{archiveTarget = t, archiveObjects = objs, archiveStrip = False}
            Step.CombineObjects{Step.combineTarget = t, Step.combineObjects = objs} ->
                CombineObjects{combineTarget = t, combineObjects = objs}
            Step.Link{Step.linkWay = way, Step.linkInvocation = invocation} ->
                Link
                    { linkWay = way
                    , linkCommand = ghcCommand invocation
                    , linkInputs = ghcInputFiles invocation
                    , linkOutput = case ghcOutputFile invocation of
                        Just out -> out
                        Nothing -> error "componentActions: a link without an output"
                    , -- A link reads a library in a directory of the
                      -- package that nothing names.
                      linkReadsTree = any (not . isAbsolute) (ghcLinkLibraryPath invocation)
                    , linkStrip = False
                    }

    let steps =
            concat
                [ closure
                , depend
                , [Autogen{autogenFiles = [(file, componentAutogenDirectory setting l </> autogenFileName file, contents) | (file, contents) <- generated]}]
                , preprocess
                , map (strip . ghcStep) (compile ++ extras ++ link)
                , installIncludes
                , dataFiles
                ]
    return (map (Action (linkedName l)) steps)
  where
    l = targetLinked target0
    fields0 = Unit.componentBuild (targetComponent target0)
    isLib = isLibrary target0
    distPref = settingDistDirectory setting

    -- Where the component's modules are looked for, as a step spells
    -- each directory: the component's own; before them, for a test
    -- suite, the directory its code generators would write into, as
    -- Cabal has it whether it has any or not; after them, the
    -- preprocessed sources a tarball ships (DESIGN.md §8).
    sourceDirs =
        ( case linkedName l of
            CTestName name -> \dirs -> ordNub (generatedDirectory (unUnqualComponentName name) : dirs)
            _ -> id
        )
            (map spell (Unit.buildSourceDirs fields0))
            ++ maybe [] (pure . getSymbolicPath) sourcesShipped
    generatedDirectory name = buildDirectory setting </> (name </> name ++ "-gen")
    target = target0

    -- A compile's objects and interfaces per way, or its interfaces
    -- alone without code.
    compileOutputsOf :: [BuildWay] -> [ModuleName.ModuleName] -> GhcInvocation -> [FilePath]
    compileOutputsOf ways modules invocation =
        [ odir </> (ModuleName.toFilePath m <.> ext)
        | Just odir <- [ghcOutputDir invocation]
        , way <- ways
        , ext <- [buildWayObjectExtension "o" way | not (linkedIndefinite l)] ++ [buildWayInterfaceExtension way]
        , m <- modules
        ]

    -- See Note [Build Target Dir vs Target Dir] in Latti.Analysis.Sources
    targetDir
        | isLib = componentBuildDirectory setting l
        | otherwise = distPref </> "bin"
    buildTargetDir = componentBuildDirectory setting l
    under :: FilePath -> FilePath
    under file = buildTargetDir </> file
    ppOutputOf PreprocessedSource{ppsSourceFile} = under (dropExtension (getSymbolicPath ppsSourceFile) <.> "hs")

    (hsMainFile, nonHsMainFile) =
        case fmap getSymbolicPath sourcesMain of
            Just mainFile
                | isHaskell mainFile -> (Just mainFile, Nothing)
                | otherwise -> (Nothing, Just mainFile)
            Nothing -> (Nothing, Nothing)

    -- The C sources the preprocessors write: hsc2hs's when the source has
    -- a #def, c2hs's always (empty unless it needs C wrappers).
    writtenCSources =
        [ under (dropExtension (getSymbolicPath ppsSourceFile) ++ suffix)
        | PreprocessedSource{ppsPreprocessor, ppsSourceFile, ppsWritesC} <- sourcesPreprocessed
        , suffix <- case ppsPreprocessor of
            Hsc2hs | ppsWritesC -> ["_hsc.c"]
            C2hs -> [".chs.c"]
            _ -> []
        ]

    -- Ways which are wanted from configuration flags
    wantedWays@(wantedLibWays, wantedExeWay) = buildWays (settingBuildOptions setting)

    -- Ways which are needed due to the compiler configuration: does
    -- this component, or another component of the unit that
    -- (transitively) depends on it, use TemplateHaskell or QuasiQuotes?
    -- Intra-package dependencies count (Cabal #7684).
    doingTH = any usesTemplateHaskellOrQQ dependents
    dependents =
        [ Unit.componentBuild (targetComponent t)
        | let components = Graph.fromDistinctList (map targetLinked (settingTargets setting))
        , dependent <- fromMaybe [l] (Graph.revClosure components [linkedUnitId l])
        , t <- settingTargets setting
        , linkedUnitId (targetLinked t) == linkedUnitId dependent
        ]
    usesTemplateHaskellOrQQ fields =
        any (`elem` [EnableExtension TemplateHaskell, EnableExtension QuasiQuotes]) (Unit.buildExtensions fields)

    defaultGhcWay = compilerBuildWay (settingCompiler setting)
    wantedModBuildWays
        | isLib = wantedLibWays (linkedIndefinite l)
        | otherwise = [wantedExeWay]
    finalModBuildWays =
        wantedModBuildWays
            ++ [defaultGhcWay | doingTH && defaultGhcWay `notElem` wantedModBuildWays]

    -- If not building dynamically, we don't pass any runtime paths.
    rpaths
        | DynWay `elem` wantedModBuildWays = runtimePaths setting target
        | otherwise = []

-- | Whether a GHC command names a compiler plugin, which GHC loads, from
-- the interface and the library of its unit, before it reads a module.
-- One a module names in its own @OPTIONS_GHC@ is not on the command.
namesCompilerPlugin :: [Arg p] -> Bool
namesCompilerPlugin command = any names [s | Just s <- map argText command]
  where
    names s = s == "-fplugin" || any (`isPrefixOf` s) ["-fplugin=", "-fplugin-library"]
