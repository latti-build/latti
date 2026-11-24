{-# LANGUAGE DataKinds #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The actions of one component, from the unit's options
-- ("Latti.Analysis.UnitOptions"), its projected 'LocalBuildInfo', the
-- component and the inventory of its sources (DESIGN.md §8).
-- 'componentActions' is what Cabal's @buildComponent@ and
-- @GHC.build@ decided, as a list: a workspace component's module graph,
-- autogen, the preprocessing, the compiles, the extra sources, the links,
-- and the copies into the unit's directory. A pure function: everything
-- read from the file system is in the 'ComponentSources'
-- ("Latti.Analysis.Sources").
--
-- The GHC invocations are decided as options records
-- ("Latti.Analysis.GhcStep"), from the unit's options and not its
-- 'LocalBuildInfo'; here each becomes a command
-- (DESIGN.md §8, commands are values), with what a workspace unit adds
-- so that its compiles say what they read (§11).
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
import Latti.Analysis.ExtraSources (extraSourceSteps)
import qualified Latti.Analysis.GhcStep as Ghc
import Latti.Analysis.Link (linkSteps, runtimePaths)
import Latti.Analysis.Sources
import Latti.Analysis.UnitOptions
import Latti.Cmd (Arg, argText, inputArg, outputArg, pathArg, textArg)
import Latti.Plugin (pluginModule, pluginPackage)

import Distribution.PackageDescription as PD
import Distribution.Simple.Build (AutogenFile, AutogenFileContents)
import Distribution.Simple.BuildPaths (autogenComponentModulesDir)
import qualified Distribution.ModuleName as ModuleName
import Distribution.Simple.BuildWay (BuildWay (..), buildWayInterfaceExtension, buildWayObjectExtension)
import Distribution.Simple.Errors (CabalException)
import Distribution.Simple.Flag (Flag, fromFlagOrDefault, pattern Flag, pattern NoFlag)
import Distribution.Simple.GHC.Build.Utils (compilerBuildWay, isHaskell, objectFilePath, withDynFLib)
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.PreProcess (Preprocessor (..), preprocessorInvocation)
import Distribution.Simple.Program.GHC (GhcDynLinkMode (..), GhcMode (..), GhcOptions (..), ghcArgs, ghcArgsWith, ghcClosureArgs, ghcReadsResponseFiles)
import Distribution.Types.ComponentLocalBuildInfo (componentIsIndefinite)
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.ParStrat (ParStrat)
import Distribution.Types.TargetInfo (TargetInfo (..))
import qualified Distribution.Utils.Graph as Graph
import Distribution.Utils.Path

import Data.List (isPrefixOf)
import Data.Maybe (fromMaybe)
import Distribution.Utils.NubList (fromNubListR)
import System.FilePath (dropExtension, isAbsolute, joinPath, normalise, replaceExtension, splitDirectories, takeExtension)
import qualified System.FilePath as FilePath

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
    SymbolicPath Pkg (Dir Dist) ->
    -- ^ The unit's directory, which holds its @bin/@, @include/@ and @data/@
    Bool ->
    -- ^ Whether this component copies the package's data files: the first
    -- component of the unit does, so a unit copies them once
    Maybe Discovery ->
    -- ^ For a workspace unit, what its compiles are given
    [(AutogenFile, AutogenFileContents)] ->
    -- ^ The files its autogen action writes ("Latti.Analysis.Autogen")
    TargetInfo ->
    -- ^ The component as the plan has it
    UnitOptions ->
    -- ^ What its GHC options are made from
    LocalBuildInfo ->
    -- ^ What its preprocessors' invocations and generated modules are
    -- made from
    ComponentSources ->
    Either CabalException [Action FilePath]
componentActions numJobs distPref copyDataFiles discovery generated target0 unitOpts lbi ComponentSources{sourcesComponent = comp, sourcesMain, sourcesModules, sourcesPreprocessed, sourcesInstallIncludes, sourcesDataFiles} = do
    -- The preprocessing: one action per source, with its hs-boot copy.
    preprocess <- fmap concat . sequence $
        [ do
            invocation <- preprocessorInvocation ppsPreprocessor bi lbi clbi (ppsSourceDir, ppsSourceFile) (coerceSymbolicPath buildTargetDir, stem <.> "hs")
            return $
                Preprocess
                    { ppPreprocessor = ppsPreprocessor
                    , ppSource = path (ppsSourceDir </> ppsSourceFile)
                    , ppOutput = path (ppOutputOf pps)
                    , ppExtraOutputs = if ppsWritesC then map path [under (stem ++ "_hsc.c"), under (stem ++ "_hsc.h")] else []
                    , ppOptionalOutputs = [path (under (stem ++ ".chs.c")) | ppsPreprocessor == C2hs]
                    , ppInvocation = invocation
                    }
                    : [ CopyFile
                        { copyFileFrom = replaceExtension (path (ppsSourceDir </> ppsSourceFile)) "hs-boot"
                        , copyFileTo = path (under (stem <.> "hs-boot"))
                        }
                      | ppsHsBoot
                      ]
        | pps@PreprocessedSource{ppsPreprocessor, ppsSourceDir, ppsSourceFile, ppsHsBoot, ppsWritesC} <- sourcesPreprocessed
        , let stem = dropExtension (getSymbolicPath ppsSourceFile)
        ]

    -- The compiles, the extra sources, and the links. C sources are
    -- compiled after the Haskell modules, because they may depend on the
    -- stub headers the modules' compile writes (#842, #3294).
    (compile, buildOpts) <- compileSteps numJobs unitOpts target hsMainFile sourcesModules buildTargetDir finalModBuildWays
    let (extras, extraSources) = extraSourceSteps nonHsMainFile writtenCSources buildTargetDir wantedWays unitOpts target
        link =
            linkSteps
                unitOpts
                target
                extraSources
                (buildTargetDir, targetDir)
                (wantedWays, buildOpts)
                (extraLibDirs bi, extraLibDirsStatic bi)
                rpaths

    -- What an installed package exposes beyond its libraries, copied
    -- into the unit's directory so that a dependent sees the same
    -- whether the unit came from a source distribution or a checkout
    -- (latti/README.md): the install-includes into include/,
    -- the data-files into data/.
    let installIncludes =
            [ CopyFile{copyFileFrom = path found, copyFileTo = path (distPref </> makeRelativePathEx ("include" FilePath.</> name))}
            | (name, found) <- sourcesInstallIncludes
            ]
        dataFiles =
            [ CopyFile{copyFileFrom = path source, copyFileTo = path (distPref </> makeRelativePathEx ("data" FilePath.</> name))}
            | copyDataFiles
            , (source, name) <- sourcesDataFiles
            ]

    -- Stripping, when asked for: of the linked binary or the static
    -- library, by the action that writes it (DESIGN.md §8).
    let strip step = case step of
            Link{} | not isLib, LBC.stripExes (optBuildOptions unitOpts) -> step{linkStrip = True}
            Archive{} | LBC.stripLibs (optBuildOptions unitOpts) -> step{archiveStrip = True}
            _ -> step

    -- The compiles that write something, with their options.
    let compiles =
            [ (outs, compileOptions)
            | Ghc.Compile{Ghc.compileWays = ways, Ghc.compileModules = modules, Ghc.compileOptions} <- compile
            , let outs = compileOutputsOf ways modules compileOptions
            , not (null outs)
            ]
        workspace = case compiles of
            _ : _ -> discovery
            [] -> Nothing

        -- The component's closure (DESIGN.md §8): what its GHC actions
        -- are told of the units it depends on, in a response file of
        -- its own, which each passes in place of the arguments. A
        -- compiler that reads no response file is given the arguments.
        componentDir = path buildTargetDir
        closureFile = componentDir FilePath.</> "closure.rsp"
        closureArgs = fmap ghcClosureArgs (firstOptions (compile ++ extras ++ link))
        closure =
            [ Closure{closureFile = closureFile, closureStamp = componentDir FilePath.</> "closure.stamp", closureArguments = args}
            | ghcReadsResponseFiles (optCompiler unitOpts)
            , Just args <- [closureArgs]
            ]
        -- A GHC action's arguments, with the closure's file where the
        -- closure's arguments go, when they are the component's.
        ghcCommand :: GhcOptions -> [Arg FilePath]
        ghcCommand opts = case closure of
            Closure{closureArguments} : _
                | ghcClosureArgs opts == closureArguments ->
                    ghcArgsWith [textArg "@" <> inputArg closureFile] (optCompiler unitOpts) (optPlatform unitOpts) opts
            _ -> ghcArgs (optCompiler unitOpts) (optPlatform unitOpts) opts

        -- The module graph's files, in the component's build directory.
        makefile = componentDir FilePath.</> "modules.make"
        moduleJson = componentDir FilePath.</> "modules.json"
        dyndepFile = componentDir FilePath.</> "modules.dyndep"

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
                , dependDepfile = dyndepFile FilePath.<.> "d"
                , dependTargets = [out | (out : _, _) <- compiles]
                }
            | Just Discovery{discoveryPlugin} <- [workspace]
            , (_, opts) : _ <- [compiles]
            , let dependOptions o = case discoveryPlugin of
                    Nothing -> o{ghcOptMode = Flag GhcModeDepAnalysis}
                    Just _ -> o{ghcOptMode = NoFlag, ghcOptDynLinkMode = Flag GhcDynamicOnly}
                  whole = ghcCommand (dependOptions opts)
                  (command, told) = case (discoveryPlugin, closure) of
                    (Just _, Closure{closureArguments} : _)
                        | ghcClosureArgs opts == closureArguments
                        , not (namesCompilerPlugin whole) ->
                            ( ghcArgsWith [] (optCompiler unitOpts) (optPlatform unitOpts) (dependOptions opts)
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
            [ Dumps{dumpMakefile = makefile, dumpDirectory = componentDir FilePath.</> "dump-hi" FilePath.</> joinPath (replicate climb "_")}
            | Just Discovery{discoveryRoot} <- [workspace]
            , let climb =
                    maximum . (0 :) $
                        leadingUps discoveryRoot
                            : [leadingUps (getSymbolicPath dir) | (_, opts) <- take 1 compiles, dir <- fromNubListR (ghcOptSourcePath opts), not (isAbsolute (getSymbolicPath dir))]
            ]
        leadingUps = length . takeWhile (== "..") . splitDirectories . normalise

        ghcStep :: Ghc.GhcStep -> Step FilePath
        ghcStep step = case step of
            Ghc.Compile{Ghc.compileWays = ways, Ghc.compileModules = modules, Ghc.compileOptions = opts} ->
                Compile
                    { compileWays = ways
                    , compileModules = modules
                    , compileCommand =
                        ghcCommand opts
                            ++ concat [[textArg "-ddump-hi", textArg "-ddump-to-file", textArg "-dumpdir", pathArg dumpDirectory] | Dumps{dumpDirectory} <- dumps]
                    , compileOutputs = compileOutputsOf ways modules opts
                    , compileDumps = case dumps of
                        d : _ -> Just d
                        [] -> Nothing
                    }
            Ghc.CopyDirectory{Ghc.copyFrom = from, Ghc.copyTo = to} -> CopyDirectory{copyFrom = path from, copyTo = path to}
            Ghc.CompileExtra{Ghc.extraSource = src, Ghc.extraWay = way, Ghc.extraOptions = opts} ->
                let obj = case ghcOptObjDir opts of
                        Flag odir -> objectFilePath odir (fromFlagOrDefault "o" (ghcOptObjSuffix opts)) src
                        NoFlag -> error "componentActions: an extra source's compile without an object directory"
                    depfile = obj <.> "d"
                    -- The target is the object: GHC has the C compiler
                    -- write to a temporary name, and Ninja wants the
                    -- depfile to name the edge's output.
                    depArgs = [textArg "-MD", textArg "-MF", pathArg depfile, textArg "-MT", pathArg obj]
                    ext = takeExtension (getSymbolicPath src)
                    -- A C source a preprocessor wrote (hsc2hs's, c2hs's) is
                    -- absolute here, so its object is declared beside it.
                    -- The command names the source relative to the package
                    -- directory, and GHC puts the object of a relative
                    -- source under -odir by that relative path: -o says
                    -- where the declared object is.
                    placed = case symbolicPathRelative_maybe src of
                        Nothing -> opts{ghcOptOutputFile = Flag obj}
                        Just _ -> opts
                    (opts', written, readsTree) = case workspace of
                        Nothing -> (placed, Nothing, False)
                        Just _
                            | ext `elem` [".c"] -> (placed{ghcOptCcArgs = ghcOptCcArgs placed ++ depArgs}, Just depfile, False)
                            | ext `elem` [".cpp", ".cc", ".cxx", ".c++", ".C"] -> (placed{ghcOptCxxArgs = ghcOptCxxArgs placed ++ depArgs}, Just depfile, False)
                            | otherwise -> (placed, Nothing, True)
                 in CompileExtra
                        { extraSource = path src
                        , extraWay = way
                        , extraCommand = ghcCommand opts'
                        , extraObject = path obj
                        , extraDepfile = fmap path written
                        , extraReadsTree = readsTree
                        }
            Ghc.Archive{Ghc.archiveTarget = t, Ghc.archiveObjects = objs} ->
                Archive{archiveTarget = path t, archiveObjects = map path objs, archiveStrip = False}
            Ghc.CombineObjects{Ghc.combineTarget = t, Ghc.combineObjects = objs} ->
                CombineObjects{combineTarget = path t, combineObjects = map path objs}
            Ghc.Link{Ghc.linkWay = way, Ghc.linkOptions = opts} ->
                Link
                    { linkWay = way
                    , linkCommand = ghcCommand opts
                    , linkInputs = map path (fromNubListR (ghcOptInputFiles opts))
                    , linkOutput = case ghcOptOutputFile opts of
                        Flag out -> path out
                        NoFlag -> error "componentActions: a link without an output"
                    , -- A link reads a library in a directory of the
                      -- package that nothing names.
                      linkReadsTree = any (not . isAbsolute . getSymbolicPath) (fromNubListR (ghcOptLinkLibPath opts))
                    , linkStrip = False
                    }
            Ghc.Rename{Ghc.renameFrom = from, Ghc.renameTo = to} -> Rename{renameFrom = path from, renameTo = path to}

    let steps =
            concat
                [ closure
                , depend
                , [Autogen{autogenFiles = [(file, path autogenDir FilePath.</> autogenFileName file, contents) | (file, contents) <- generated]}]
                , preprocess
                , map (strip . ghcStep) (compile ++ extras ++ link)
                , installIncludes
                , dataFiles
                ]
    return (map (Action (componentLocalName clbi)) steps)
  where
    -- A path as Cabal's code names it: relative to the package
    -- directory, or absolute.
    path :: SymbolicPath Pkg to -> FilePath
    path = getSymbolicPath

    -- The options of the first GHC action among the steps.
    firstOptions :: [Ghc.GhcStep] -> Maybe GhcOptions
    firstOptions steps =
        case [opts | step <- steps, opts <- stepOptions step] of
            opts : _ -> Just opts
            [] -> Nothing
    stepOptions step = case step of
        Ghc.Compile{Ghc.compileOptions = opts} -> [opts]
        Ghc.CompileExtra{Ghc.extraOptions = opts} -> [opts]
        Ghc.Link{Ghc.linkOptions = opts} -> [opts]
        _ -> []
    autogenDir = autogenComponentModulesDir lbi clbi

    -- A compile's objects and interfaces per way, or its interfaces
    -- alone without code.
    compileOutputsOf :: [BuildWay] -> [ModuleName.ModuleName] -> GhcOptions -> [FilePath]
    compileOutputsOf ways modules opts =
        [ path (odir </> makeRelativePathEx (ModuleName.toFilePath m <.> ext))
        | Flag odir <- [ghcOptObjDir opts]
        , way <- ways
        , ext <- [buildWayObjectExtension "o" way | not (fromFlagOrDefault False (ghcOptNoCode opts))] ++ [buildWayInterfaceExtension way]
        , m <- modules
        ]

    clbi = targetCLBI target0
    target = TargetInfo{targetCLBI = clbi, targetComponent = comp}
    bi = componentBuildInfo comp
    isLib = case comp of
        CLib{} -> True
        _ -> False

    -- See Note [Build Target Dir vs Target Dir] in Latti.Analysis.Sources
    targetDir :: SymbolicPath Pkg ('Dir Build)
    targetDir = case comp of
        CLib{} -> componentBuildDirectory unitOpts clbi
        CFLib{} -> componentBuildDirectory unitOpts clbi
        _ -> coerceSymbolicPath distPref </> makeRelativePathEx "bin"
    buildTargetDir :: SymbolicPath Pkg ('Dir Artifacts)
    buildTargetDir = coerceSymbolicPath (componentBuildDirectory unitOpts clbi)
    under :: FilePath -> SymbolicPath Pkg File
    under file = coerceSymbolicPath buildTargetDir </> makeRelativePathEx file
    ppOutputOf PreprocessedSource{ppsSourceFile} = under (dropExtension (getSymbolicPath ppsSourceFile) <.> "hs")

    (hsMainFile, nonHsMainFile) =
        case sourcesMain of
            Just mainFile
                | isHaskell (getSymbolicPath mainFile) -> (Just mainFile, Nothing)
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
    wantedWays@(wantedLibWays, wantedFLibWay, wantedExeWay) = buildWays (optBuildOptions unitOpts)

    -- Ways which are needed due to the compiler configuration
    doingTH =
        -- Does this component, or another component that (transitively) depends
        -- on this component, use TemplateHaskell or QuasiQuotes?
        --
        -- Ticket #7684 showed that we need to take into account intra-package
        -- dependencies.
        any usesTemplateHaskellOrQQ thisCompAndReverseDepsBuildInfos

    -- The BuildInfos for this component and all of the components of the
    -- unit that transitively depend on it (its reverse dependencies).
    thisCompAndReverseDepsBuildInfos =
        [ componentBuildInfo (targetComponent revDep)
        | -- 'revClosure' retrieves components that depend on this component.
        revDep <- fromMaybe [target0] $ Graph.revClosure (Graph.fromDistinctList (optComponents unitOpts)) [componentUnitId clbi]
        ]

    defaultGhcWay = compilerBuildWay (optCompiler unitOpts)
    isIndef = componentIsIndefinite clbi
    wantedModBuildWays = case comp of
        CLib _ -> wantedLibWays isIndef
        CFLib fl -> [wantedFLibWay (withDynFLib fl)]
        CExe _ -> [wantedExeWay]
        CTest _ -> [wantedExeWay]
        CBench _ -> [wantedExeWay]
    finalModBuildWays =
        wantedModBuildWays
            ++ [defaultGhcWay | doingTH && defaultGhcWay `notElem` wantedModBuildWays]

    -- If not building dynamically, we don't pass any runtime paths.
    rpaths
        | DynWay `elem` wantedModBuildWays = runtimePaths unitOpts target
        | otherwise = mempty

-- | Whether a GHC command names a compiler plugin, which GHC loads, from
-- the interface and the library of its unit, before it reads a module.
-- One a module names in its own @OPTIONS_GHC@ is not on the command.
namesCompilerPlugin :: [Arg p] -> Bool
namesCompilerPlugin command = any names [s | Just s <- map argText command]
  where
    names s = s == "-fplugin" || any (`isPrefixOf` s) ["-fplugin=", "-fplugin-library"]
