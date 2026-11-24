{-# LANGUAGE MultiWayIf #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE PatternSynonyms #-}

-- | A GHC command, rendered from a unit's component (DESIGN.md §8, "A
-- configured unit is data, and commands are rendered from it").
--
-- A component's options are in the unit ("Latti.Unit"), and how it is
-- linked beside them ("Latti.Analysis.Linked"). A 'GhcInvocation' says
-- what one action adds: its mode, its way, where its outputs go, what it
-- reads. 'ghcCommand' is the one place the two become arguments, in the
-- order Cabal's @renderGhcOptions@ gives them, which is the order the
-- exports hold. Nothing reads an option back from a command.
--
-- An invocation over a component is at one of two levels, as Cabal's
-- options were. A link is given the component's options and what it sees
-- ('linkInvocation'). A compile is given, besides, where its sources and
-- headers are and where its outputs go ('componentInvocation').
module Latti.Analysis.Ghc (
    -- * An invocation
    GhcInvocation (..),
    Mode (..),
    DynLink (..),
    ProfAuto (..),
    Source (..),
    linkInvocation,
    componentInvocation,
    profAuto,

    -- * Its command
    ghcCommand,
    closureArguments,
    packageDbArguments,
    readsResponseFiles,
    sourceSearchPath,
) where

import Latti.Analysis.Linked (Linked (..))
import Latti.Analysis.Setting
import Latti.Cmd (Arg, inputArg, outputArg, pathArg, textArg)
import qualified Latti.Unit as Unit

import Data.List (intercalate)
import qualified Data.Map as Map
import Data.Maybe (fromMaybe, maybeToList)
import Distribution.Compiler (CompilerFlavor (GHC))
import Distribution.ModuleName (ModuleName)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.BuildPaths (cppHeaderName)
import Distribution.Simple.Compiler (
    Compiler,
    DebugInfoLevel (..),
    OptimisationLevel (..),
    PackageDBStackCWD,
    PackageDBX (..),
    ProfDetailLevel (..),
    bytecodeArtifactsSupported,
    compilerCompatVersion,
    jsemSupported,
    packageKeySupported,
    parmakeSupported,
    unitIdSupported,
 )
import Distribution.Simple.Flag (Flag, pattern Flag, pattern NoFlag)
import Distribution.Simple.GHC.ImplInfo (flagHie, flagProfLate, flagWarnMissingHomeModules, getImplInfo, unitIdForExes)
import Distribution.System (OS (OSX), Platform (..))
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Types.ParStrat (ParStrat, ParStratX (..))
import Distribution.Types.UnitId (unUnitId)
import Distribution.Utils.Generic (isAbsoluteOnAnyPlatform, ordNubRight)
import Distribution.Verbosity (VerbosityLevel (..))
import Distribution.Version (mkVersion)
import Language.Haskell.Extension (Language (Haskell98))
import System.FilePath ((</>))

--------------------------------------------------------------------------------
-- An invocation

-- | What GHC is asked to do.
data Mode
    = -- | @--make@: the modules, and the link unless told otherwise.
      Make
    | -- | @-c@: one source.
      CompileOne
    | -- | @-M@: the module graph, as a makefile.
      Dependencies
    deriving (Eq)

-- | How what is compiled or linked is linked.
data DynLink
    = -- | @-static@
      StaticOnly
    | -- | @-dynamic@
      DynamicOnly
    | -- | @-static -dynamic-too@: both ways in one invocation.
      StaticAndDynamic
    deriving (Eq)

-- | What a profiled compile annotates with cost centres.
data ProfAuto
    = ProfAutoAll
    | ProfAutoToplevel
    | ProfAutoExported
    | ProfLate
    deriving (Eq)

-- | Which of the component's C-side options a source's compile takes: a
-- C source's and a C++ source's each read their own compiler's options,
-- and the other's are replaced so that it finds its flags there (Cabal's
-- @splitCandCxxOptions@).
data Source
    = -- | Not one source alone.
      NoSource
    | -- | A C source: the C compiler named, and the C++ options replaced
      -- by these, the optimisation and debug flags, before them.
      CSource [String]
    | -- | A C++ source: the C++ compiler named, and the C options
      -- replaced the same way.
      CxxSource [String]
    | -- | An assembler, C-- or other source.
      OtherSource
    deriving (Eq)

-- | One invocation of GHC over a component: what the action adds to the
-- component's own options.
data GhcInvocation = GhcInvocation
    { ghcMode :: Maybe Mode
    -- ^ None for a link over objects.
    , ghcNoLink :: Bool
    -- ^ @--make@ without its link.
    , ghcProfiling :: Maybe (Maybe ProfAuto)
    -- ^ The profiled way, and what is annotated.
    , ghcHpcDir :: Maybe FilePath
    -- ^ With coverage, where the @.mix@ files go.
    , ghcJobs :: Flag ParStrat
    , ghcStaticLib :: Bool
    , ghcShared :: Bool
    , ghcBytecodeLib :: Bool
    , ghcDynLink :: Maybe DynLink
    , ghcBytecodeToo :: Bool
    -- ^ Bytecode objects beside the native ones.
    , ghcFPic :: Bool
    , ghcObjSuffix :: Maybe String
    , ghcHiSuffix :: Maybe String
    , ghcDynObjSuffix :: Maybe String
    , ghcDynHiSuffix :: Maybe String
    , ghcOutputDir :: Maybe FilePath
    -- ^ Where a compile's objects, interfaces and stubs go. With it the
    -- invocation is given the component's source and include paths.
    , ghcSource :: Source
    , ghcCcArguments :: [Arg FilePath]
    -- ^ More for the C compiler, with paths: its dependency file.
    , ghcCxxArguments :: [Arg FilePath]
    , ghcLinkOptions :: [String]
    -- ^ For the linker, after the component's @ld-options@.
    , ghcLinkLibraries :: [String]
    , ghcLinkLibraryPath :: [FilePath]
    , ghcFrameworks :: [String]
    , ghcFrameworkDirs :: [FilePath]
    , ghcNoHsMain :: Bool
    , ghcRuntimePaths :: [FilePath]
    , ghcNoAutoLinkPackages :: Bool
    , ghcInputFiles :: [FilePath]
    , ghcInputModules :: [ModuleName]
    , ghcOutputFile :: Maybe FilePath
    , ghcExtra :: [String]
    -- ^ The way's own options, after the component's @ghc-options@.
    }

-- | An invocation at the level of a link: nothing but the component's
-- options and what it sees. Cabal's @linkGhcOptions@.
linkInvocation :: GhcInvocation
linkInvocation =
    GhcInvocation
        { ghcMode = Nothing
        , ghcNoLink = False
        , ghcProfiling = Nothing
        , ghcHpcDir = Nothing
        , ghcJobs = NoFlag
        , ghcStaticLib = False
        , ghcShared = False
        , ghcBytecodeLib = False
        , ghcDynLink = Nothing
        , ghcBytecodeToo = False
        , ghcFPic = False
        , ghcObjSuffix = Nothing
        , ghcHiSuffix = Nothing
        , ghcDynObjSuffix = Nothing
        , ghcDynHiSuffix = Nothing
        , ghcOutputDir = Nothing
        , ghcSource = NoSource
        , ghcCcArguments = []
        , ghcCxxArguments = []
        , ghcLinkOptions = []
        , ghcLinkLibraries = []
        , ghcLinkLibraryPath = []
        , ghcFrameworks = []
        , ghcFrameworkDirs = []
        , ghcNoHsMain = False
        , ghcRuntimePaths = []
        , ghcNoAutoLinkPackages = False
        , ghcInputFiles = []
        , ghcInputModules = []
        , ghcOutputFile = Nothing
        , ghcExtra = []
        }

-- | An invocation at the level of a compile, with its outputs under the
-- directory. Cabal's @componentGhcOptions@.
componentInvocation :: FilePath -> GhcInvocation
componentInvocation odir = linkInvocation{ghcOutputDir = Just odir}

-- | What a profiling detail level annotates: Cabal's
-- @profDetailLevelFlag@.
profAuto :: Bool -> ProfDetailLevel -> Maybe ProfAuto
profAuto forLib level = case level of
    ProfDetailNone -> Nothing
    ProfDetailDefault
        | forLib -> Just ProfAutoExported
        | otherwise -> Just ProfAutoToplevel
    ProfDetailExportedFunctions -> Just ProfAutoExported
    ProfDetailToplevelFunctions -> Just ProfAutoToplevel
    ProfDetailAllFunctions -> Just ProfAutoAll
    ProfDetailTopLate -> Just ProfLate
    ProfDetailOther _ -> Nothing

--------------------------------------------------------------------------------
-- Its command

-- | Whether the compiler takes its arguments from a response file, as
-- Cabal decides it.
readsResponseFiles :: Compiler -> Bool
readsResponseFiles comp = case compilerCompatVersion GHC comp of
    Just version -> version >= mkVersion [9, 4]
    Nothing -> False

-- | What an invocation is told of the units it depends on: its package
-- db stack, and a @-package-id@ for each unit it sees. It is the same
-- for every invocation of a component (DESIGN.md §8, "A component's
-- closure is one node").
closureArguments :: Setting -> Linked -> [Arg FilePath]
closureArguments setting l =
    packageDbArguments (settingPackageDBs setting)
        ++ concat
            [ [textArg "-package-id", textArg (prettyShow uid ++ space (prettyShow renaming))]
            | (uid, renaming) <- ordNubRight (linkedSees l)
            ]
  where
    space "" = ""
    space xs = ' ' : xs

-- | A package db stack as GHC is told of it.
packageDbArguments :: PackageDBStackCWD -> [Arg FilePath]
packageDbArguments stack = case stack of
    (GlobalPackageDB : UserPackageDB : dbs)
        | all isSpecific dbs -> concatMap single dbs
    (GlobalPackageDB : dbs)
        | all isSpecific dbs -> textArg "-no-user-package-db" : concatMap single dbs
    dbs -> textArg "-clear-package-db" : concatMap single dbs
  where
    single (SpecificPackageDB db) = [textArg "-package-db", pathArg db]
    single GlobalPackageDB = [textArg "-global-package-db"]
    single UserPackageDB = [textArg "-user-package-db"]
    isSpecific (SpecificPackageDB _) = True
    isSpecific _ = False

-- | Where a compile of the component looks for a module: its source
-- directories, its output directory, and the directories of the
-- generated modules, the later of two equal ones kept.
sourceSearchPath :: Setting -> Target -> [FilePath] -> FilePath -> [FilePath]
sourceSearchPath setting target sourceDirs odir =
    ordNubRight $
        sourceDirs
            ++ [odir]
            ++ [componentAutogenDirectory setting (targetLinked target)]
            ++ [packageAutogenDirectory setting]

-- | The arguments of an invocation over a component, given where its
-- modules are looked for and what goes where the closure's arguments go:
-- those ('closureArguments'), or the response file that holds them.
--
-- Cabal's @renderGhcOptions@, argument for argument, over the unit's
-- component in place of an options record: a path is a piece of its own,
-- the input files tagged as inputs and the output file as an output.
ghcCommand :: Setting -> Target -> [FilePath] -> [Arg FilePath] -> GhcInvocation -> [Arg FilePath]
ghcCommand setting target sourceDirs closure inv =
    concat
        [ map t $ case ghcMode inv of
            Nothing -> []
            Just CompileOne -> ["-c"]
            Just Make -> ["--make"]
            Just Dependencies -> ["-M"]
        , [t "-no-link" | ghcNoLink inv]
        , ---------------
          -- Misc flags

          -- Respect -v0, but don't crank up verbosity on GHC if latti's
          -- is requested. For that, use ghc-options: -v instead!
          map t (verbosityArguments (min (settingToolVerbosity setting) Normal))
        , -- Let GHC know that it is a package's build that is calling it;
          -- it modifies some of its error messages.
          [t "-fbuilding-cabal-package"]
        , ----------------
          -- Compilation

          map t $ case withOptimization build of
            NoOptimisation -> []
            NormalOptimisation -> ["-O"]
            MaximumOptimisation -> ["-O2"]
        , map t $ case withDebugInfo build of
            NoDebugInfo -> []
            MinimalDebugInfo -> ["-g1"]
            NormalDebugInfo -> ["-g2"]
            MaximalDebugInfo -> ["-g3"]
        , [t "-prof" | Just _ <- [ghcProfiling inv]]
        , map t $ case ghcProfiling inv of
            Just (Just ProfAutoAll) -> ["-fprof-auto"]
            Just (Just ProfLate)
                | flagProfLate implInfo -> ["-fprof-late"]
                | otherwise -> ["-fprof-auto-top"] -- not the same, not very close, but what we have.
            Just (Just ProfAutoToplevel) -> ["-fprof-auto-top"]
            Just (Just ProfAutoExported) -> ["-fprof-auto-exported"]
            _ -> []
        , [t "-split-sections" | splitSections build]
        , map t $ case compilerCompatVersion GHC comp of
            -- the -split-objs flag was removed in GHC 9.8
            Just ver | ver >= mkVersion [9, 8] -> []
            _ -> ["-split-objs" | splitObjs build]
        , case ghcHpcDir inv of
            Nothing -> []
            Just hpcdir -> [t "-fhpc", t "-hpcdir", pathArg hpcdir]
        , map t $
            if parmakeSupported comp
                then case ghcJobs inv of
                    NoFlag -> []
                    Flag Serial -> []
                    Flag (UseSem name) -> ["-jsem " ++ name | jsemSupported comp]
                    Flag (NumJobs n) -> ["-j" ++ maybe "" show n]
                else []
        , --------------------
          -- Creating libraries

          [t "-staticlib" | ghcStaticLib inv]
        , [t "-shared" | ghcShared inv]
        , [t "-bytecodelib" | ghcBytecodeLib inv]
        , map t $ case ghcDynLink inv of
            Nothing -> []
            Just StaticOnly -> ["-static"]
            Just DynamicOnly -> ["-dynamic"]
            Just StaticAndDynamic -> ["-static", "-dynamic-too"]
        , [t "-fbyte-code-and-object-code" | ghcBytecodeToo inv]
        , [t "-fPIC" | ghcFPic inv]
        , ------------------------
          -- Redirecting outputs

          concat [[t "-osuf", t suf] | suf <- maybeToList (ghcObjSuffix inv)]
        , concat [[t "-hisuf", t suf] | suf <- maybeToList (ghcHiSuffix inv)]
        , concat [[t "-dynosuf", t suf] | suf <- maybeToList (ghcDynObjSuffix inv)]
        , concat [[t "-dynhisuf", t suf] | suf <- maybeToList (ghcDynHiSuffix inv)]
        , concat [[t "-outputdir", pathArg dir] | dir <- odir]
        , concat [[t "-odir", pathArg dir] | dir <- odir]
        , concat [[t "-hidir", pathArg dir] | dir <- odir]
        , concat [[t "-hiedir", pathArg (dir </> ("extra-compilation-artifacts" </> "hie"))] | flagHie implInfo, dir <- odir]
        , concat [[t "-gbcdir", pathArg dir] | bytecodeArtifactsSupported comp, dir <- odir]
        , concat [[t "-stubdir", pathArg dir] | dir <- odir]
        , -----------------------
          -- Source search path

          [t "-i"]
        , [t "-i" <> pathArg dir | dir0 <- odir, dir <- sourceSearchPath setting target sourceDirs dir0]
        , --------------------
          -- CPP, C, and C++ stuff

          [t "-I" <> pathArg dir | dir0 <- odir, dir <- includePath dir0]
        , [t ("-optP" ++ opt) | ghcSource inv == NoSource, opt <- Unit.buildCppOptions fields]
        , [t "-optP-include", t "-optP" <> pathArg (componentAutogenDirectory setting l </> cppHeaderName)]
        , [t ("-optc" ++ opt) | opt <- ccOptions]
        , [t "-optc" <> arg | arg <- ghcCcArguments inv]
        , -- C++ compiler options: GHC >= 8.10 requires -optcxx, older requires -optc
          -- https://gitlab.haskell.org/ghc/ghc/-/issues/16477
          let cxxflag = if since [8, 10] then "-optcxx" else "-optc"
           in [t (cxxflag ++ opt) | opt <- cxxOptions]
                ++ [t cxxflag <> arg | arg <- ghcCxxArguments inv]
        , [t ("-opta" ++ opt) | opt <- Unit.buildAsmOptions fields]
        , concat [[t "-pgmc", t cc] | cc <- ccProgram]
        , concat [[t "-pgmcxx", t cxx] | since [9, 4], cxx <- maybeToList (settingCxxCompiler setting)]
        , -----------------
          -- Linker stuff

          [t ("-optl" ++ opt) | opt <- Unit.buildLdOptions fields ++ ghcLinkOptions inv]
        , [t ("-l" ++ lib) | lib <- ghcLinkLibraries inv]
        , [t "-L" <> pathArg dir | dir <- ghcLinkLibraryPath inv]
        , concat [[t "-framework", t fmwk] | isOSX, fmwk <- ghcFrameworks inv]
        , concat [[t "-framework-path", pathArg path] | isOSX, path <- ghcFrameworkDirs inv]
        , [t "-no-hs-main" | ghcNoHsMain inv]
        , [t "-dynload deploy" | not (null (ghcRuntimePaths inv))]
        , -- An rpath is the loader's, relative to the binary or absolute,
          -- not a path the build names.
          [t ("-optl-Wl,-rpath," ++ dir) | dir <- ghcRuntimePaths inv]
        , -------------
          -- Packages

          concat
            [ [ t $
                    if
                        | unitIdSupported comp -> "-this-unit-id"
                        | packageKeySupported comp -> "-this-package-key"
                        | otherwise -> "-package-name"
              , t this
              ]
            | this <- thisUnit
            ]
        , concat
            [ [t "-this-component-id", t (prettyShow (linkedComponentId l))]
            | not (null (linkedInstantiation l))
            ]
        , map t $
            if null (linkedInstantiation l)
                then []
                else
                    [ "-instantiated-with"
                    , intercalate "," [prettyShow n ++ "=" ++ prettyShow m | (n, m) <- linkedInstantiation l]
                    ]
        , concat [[t "-fno-code", t "-fwrite-interface"] | linkedIndefinite l]
        , [t "-hide-all-packages"]
        , [t "-Wmissing-home-modules" | flagWarnMissingHomeModules implInfo]
        , [t "-no-auto-link-packages" | ghcNoAutoLinkPackages inv]
        , closure
        , ----------------------------
          -- Language and extensions

          [t ("-X" ++ prettyShow (fromMaybe Haskell98 (Unit.buildLanguage fields)))]
        , [ t flag
          | ext <- ordNubRight (Unit.buildExtensions fields)
          , flag <- case Map.lookup ext (settingExtensions setting) of
                Just (Just arg) -> [arg]
                Just Nothing -> []
                -- The unit's projection refuses an extension the compiler
                -- does not know ("Latti.Provider").
                Nothing -> error ("ghcCommand: " ++ prettyShow ext ++ " is no extension of the compiler's.")
          ]
        , ---------------
          -- Inputs

          -- The input files first, so that in ghci the main-is module
          -- is in scope instead of the first of other-modules.
          map inputArg (ghcInputFiles inv)
        , [t (prettyShow m) | m <- ghcInputModules inv]
        , concat [[t "-o", outputArg out] | out <- maybeToList (ghcOutputFile inv)]
        , ---------------
          -- Extra

          map t (Unit.buildGhcOptions fields ++ Unit.buildCmmOptions fields ++ ghcExtra inv)
        ]
  where
    t = textArg
    l = targetLinked target
    fields = Unit.componentBuild (targetComponent target)
    comp = settingCompiler setting
    Platform _ os = settingPlatform setting
    build = settingBuildOptions setting
    implInfo = getImplInfo comp
    isOSX = os == OSX
    odir = maybeToList (ghcOutputDir inv)
    since v = case compilerCompatVersion GHC comp of
        Just version -> version >= mkVersion v
        Nothing -> False

    -- The CPP include path: the generated header's directories, the
    -- output directory, the component's include directories, and each
    -- relative one of those again under the build directory, where a
    -- configure script may have written headers.
    includePath dir =
        ordNubRight $
            [componentAutogenDirectory setting l, packageAutogenDirectory setting, dir]
                ++ includeDirs
                ++ [buildDirectory setting </> d | d <- includeDirs, not (isAbsoluteOnAnyPlatform d)]
    includeDirs = map spell (Unit.buildIncludeDirs fields)

    -- A C source's compile reads the cc-options alone, and a C++
    -- source's the cxx-options alone; the optimisation flags go to the
    -- other, where neither reads them, as in Cabal.
    ccOptions = case ghcSource inv of
        CxxSource flags
            | since [8, 10] -> flags ++ Unit.buildCcOptions fields
            | otherwise -> []
        _ -> Unit.buildCcOptions fields
    cxxOptions = case ghcSource inv of
        CSource flags
            | since [8, 10] -> flags ++ Unit.buildCxxOptions fields
            | otherwise -> []
        _ -> Unit.buildCxxOptions fields

    -- -pgmc ensures that GHC respects cc-options and ld-options (#4435,
    -- #9801), which it can only do from 9.4
    -- (https://gitlab.haskell.org/ghc/ghc/-/merge_requests/6949); a C
    -- source's compile names it with any GHC. A C++ source's compile
    -- with a GHC before 9.4, which has no -pgmcxx, names the C++
    -- compiler as -pgmc (#11805).
    ccProgram = case ghcSource inv of
        CSource _ -> maybeToList (settingCCompiler setting)
        CxxSource _
            | since [9, 4] -> []
            | Just _ <- compilerCompatVersion GHC comp -> maybeToList (settingCxxCompiler setting)
            | otherwise -> []
        _
            | since [9, 4] -> maybeToList (settingCCompiler setting)
            | otherwise -> []

    -- A library's modules are compiled into its package key; a
    -- program's into its unit id, with a compiler that takes one for it.
    thisUnit = case linkedCompatKey l of
        Just key -> [key]
        Nothing
            | unitIdForExes implInfo -> [unUnitId (linkedUnitId l)]
            | otherwise -> []

verbosityArguments :: VerbosityLevel -> [String]
verbosityArguments verbosity
    | verbosity >= Deafening = ["-v"]
    | verbosity >= Normal = []
    -- Quiet, not silent: -q keeps the warnings (DESIGN.md §13), so no -w.
    | otherwise = ["-v0"]
