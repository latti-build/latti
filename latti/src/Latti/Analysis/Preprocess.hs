{-# LANGUAGE NamedFieldPuns #-}

-- | The preprocessors of a component's sources, and the invocation of
-- each over one source: @hsc2hs@, @c2hs@, @alex@, @happy@ and the C
-- preprocessor through GHC. What Cabal's @Distribution.Simple.PreProcess@
-- gives each, argument for argument, from the unit's component
-- ("Latti.Unit"), how it is linked, the unit's setting and its programs.
--
-- @hsc2hs@ and @c2hs@ compile against the headers of the units the
-- component depends on, so they read the records of the dependency
-- closure (DESIGN.md §8, "Analysis yields a provider").
module Latti.Analysis.Preprocess (
    Preprocessor (..),
    suffixPreprocessors,
    preprocessorInvocation,
) where

import Latti.Analysis.Linked (Linked (..))
import Latti.Analysis.Setting
import Latti.Invocation (Invocation (..))
import qualified Latti.Unit as Unit

import qualified Distribution.InstalledPackageInfo as Installed
import Distribution.Package (mkPackageName)
import Distribution.Simple.BuildPaths (cppHeaderName)
import Distribution.Simple.Compiler (CompilerFlavor (..), compilerCompatVersion, compilerFlavor, compilerVersion)
import Distribution.Simple.Errors (CabalException (..))
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.PreProcess.Types (Preprocessor (..), Suffix (..))
import Distribution.Simple.Program
import Distribution.Simple.Utils (ordNub)
import Distribution.System
import Distribution.Types.LocalBuildConfig (BuildOptions (..))
import Distribution.Utils.Generic (isAbsoluteOnAnyPlatform)
import Distribution.Version
import System.FilePath (normalise, (</>))
import System.Info (arch, os)

-- | The preprocessor of each source suffix it runs on, in the order a
-- module's source is looked for.
suffixPreprocessors :: [(Suffix, Preprocessor)]
suffixPreprocessors =
    [ (Suffix "chs", C2hs)
    , (Suffix "hsc", Hsc2hs)
    , (Suffix "x", Alex)
    , (Suffix "y", Happy)
    , (Suffix "ly", Happy)
    , (Suffix "cpphs", Cpphs)
    ]

-- | A preprocessor's invocation over one source: the file under a
-- source directory, and the Haskell file it writes under the
-- component's build directory. Fails when the program is not among the
-- unit's, or is of a version the preprocessing cannot use.
preprocessorInvocation ::
    Preprocessor ->
    Setting ->
    ProgramDb ->
    Target ->
    -- | The source directory, and the file under it.
    (FilePath, FilePath) ->
    -- | The directory the output goes under, and the file under it.
    (FilePath, FilePath) ->
    Either CabalException Invocation
preprocessorInvocation pp setting progdb target (inBaseDir, inRelativeFile) (outBaseDir, outRelativeFile) =
    case pp of
        Hsc2hs -> hsc2hs
        C2hs -> c2hs
        Alex -> standard alexProgram ["-g"]
        Happy -> standard happyProgram ["-agc"]
        Cpphs -> ghcCpp
  where
    inFile = normalise (inBaseDir </> inRelativeFile)
    outFile = normalise (outBaseDir </> outRelativeFile)
    l = targetLinked target
    fields = Unit.componentBuild (targetComponent target)
    build = settingBuildOptions setting
    autogen = componentAutogenDirectory setting l
    includeDirs = map spell (Unit.buildIncludeDirs fields)

    simple prog args = Invocation{invocationProgram = prog, invocationArgs = args, invocationResponseFile = Nothing}

    standard program args = do
        prog <- configured program
        return (simple prog (args ++ ["-o", outFile, inFile]))

    -- cpphs: GHC's own preprocessor, with the component's macros header.
    ghcCpp = do
        prog <- configured ghcProgram
        return $
            simple prog $
                ["-E", "-cpp"]
                    ++ ["-x", "hs"]
                    ++ ["-optP-include", "-optP" ++ (autogen </> cppHeaderName)]
                    ++ ["-o", outFile, inFile]
                    ++ cppOptions

    hsc2hs = do
        gccProg <- configured gccProgram
        (hsc2hsProg, hsc2hsVersion) <- configuredVersion hsc2hsProgram anyVersion
        let isCross = settingPlatform setting /= buildPlatform
            crossFlags = ["-x" | isCross]
            -- A response file, with an hsc2hs that reads one: its
            -- command line outgrows the limit on Windows.
            hsc2hsSupportsResponseFiles = hsc2hsVersion >= mkVersion [0, 68, 4]
            pureArgs = hsc2hsArgs hsc2hsVersion gccProg
        return $
            if hsc2hsSupportsResponseFiles
                then
                    Invocation
                        { invocationProgram = hsc2hsProg
                        , invocationArgs = crossFlags
                        , invocationResponseFile = Just ("hsc2hs-response.txt", pureArgs)
                        }
                else simple hsc2hsProg (crossFlags ++ pureArgs)

    hsc2hsArgs :: Version -> ConfiguredProgram -> [String]
    hsc2hsArgs hsc2hsVersion gccProg =
        cflags
            ++ ldflags
            ++ preccldFlags
            ++ Unit.buildHsc2hsOptions fields
            ++ postccldFlags
            ++ ["-o", outFile, inFile]
      where
        libDirs =
            map spell $
                if withFullyStaticExe build
                    then Unit.buildExtraLibDirsStatic fields
                    else Unit.buildExtraLibDirs fields
        ldflags =
            map ("--lflag=" ++) $
                ordNub $
                    concat
                        [ programDefaultArgs gccProg ++ programOverrideArgs gccProg
                        , osxFrameworkDirs
                        , [ arg
                          | isOSX
                          , opt <- Unit.buildFrameworks fields ++ concatMap Installed.frameworks pkgs
                          , arg <- ["-framework", opt]
                          ]
                        , -- Note that on ELF systems, wherever we use -L, we must also use -R
                          -- because presumably that -L dir is not on the normal path for the
                          -- system's dynamic linker. This is needed because hsc2hs works by
                          -- compiling a C program and then running it.
                          ["-L" ++ opt | opt <- libDirs]
                        , ["-Wl,-R," ++ opt | isELF, opt <- libDirs]
                        , ["-l" ++ opt | opt <- Unit.buildExtraLibraries fields]
                        , Unit.buildLdOptions fields
                        , -- Options from dependent packages
                          [ opt
                          | pkg <- pkgs
                          , opt <-
                                ["-L" ++ opt | opt <- Installed.libraryDirs pkg]
                                    ++ ["-Wl,-R," ++ opt | isELF, opt <- Installed.libraryDirs pkg]
                                    ++ [ "-l" ++ opt
                                       | opt <-
                                            if withFullyStaticExe build
                                                then Installed.extraLibrariesStatic pkg
                                                else Installed.extraLibraries pkg
                                       ]
                                    ++ Installed.ldOptions pkg
                          ]
                        ]
        cflags =
            map ("--cflag=" ++) $
                ordNub $
                    concat
                        [ programDefaultArgs gccProg ++ programOverrideArgs gccProg
                        , osxFrameworkDirs
                        , platformDefines setting
                        , -- Options from the current package:
                          ["-I" ++ dir | dir <- includeDirs]
                        , ["-I" ++ (buildDirectory setting </> dir) | dir <- includeDirs, not (isAbsoluteOnAnyPlatform dir)]
                        , -- hsc2hs uses the C ABI. We assume that there are only C
                          -- sources, and that C++ functions are exported through
                          -- a C interface and wrapped in a C source file, so no
                          -- C++ flags are given.
                          Unit.buildCcOptions fields ++ Unit.buildCppOptions fields
                        ,
                            [ "-I" ++ autogen
                            , "-I" ++ packageAutogenDirectory setting
                            , "-include"
                            , autogen </> cppHeaderName
                            ]
                        , -- Options from dependent packages
                          [ opt
                          | pkg <- pkgs
                          , opt <-
                                ["-I" ++ opt | opt <- Installed.includeDirs pkg]
                                    ++ Installed.ccOptions pkg
                          ]
                        ]

        osxFrameworkDirs =
            [ "-F" ++ opt
            | isOSX
            , opt <- ordNub (concatMap Installed.frameworkDirs pkgs)
            ]

        -- hsc2hs's flag parsing was wrong before 0.68.8
        -- (https://github.com/haskell/hsc2hs/issues/35), so for those
        -- --cc and --ld go after the hsc2hs-options, where they can be
        -- overridden.
        ccldFlags =
            [ "--cc=" ++ programPath gccProg
            , "--ld=" ++ programPath gccProg
            ]
        (preccldFlags, postccldFlags)
            | hsc2hsVersion >= mkVersion [0, 68, 8] = (ccldFlags, [])
            | otherwise = ([], ccldFlags)

        -- The records of the libraries the component depends on and of
        -- theirs, the dependencies first, the rts without its linker
        -- options: it is linked by GHC, not by hsc2hs's C program.
        pkgs = PackageIndex.topologicalOrder $
            case PackageIndex.dependencyClosure hackedIndex (linkedLibraries l) of
                Left index' -> index'
                Right inf ->
                    error ("hsc2hs: broken closure: " ++ show inf)
        hackedIndex = case compilerFlavor (settingCompiler setting) of
            GHC -> hackRtsPackage (settingDependencies setting)
            GHCJS -> hackRtsPackage (settingDependencies setting)
            _ -> settingDependencies setting
        hackRtsPackage index =
            case PackageIndex.lookupPackageName index (mkPackageName "rts") of
                [(_, [rts])] ->
                    PackageIndex.insert rts{Installed.ldOptions = []} index
                _ -> error "No (or multiple) ghc rts package is registered!!"
        isOSX = case buildOS of OSX -> True; _ -> False
        isELF = case buildOS of OSX -> False; Windows -> False; AIX -> False; _ -> True

    c2hs = do
        c2hsProg <- fst <$> configuredVersion c2hsProgram (orLaterVersion (mkVersion [0, 15]))
        gccProg <- configured gccProgram
        let pkgs = PackageIndex.topologicalOrder (settingDependencies setting)
        return $
            simple c2hsProg $
                ["--cpp=" ++ programPath gccProg, "--cppopts=-E"]
                    ++ ["--cppopts=" ++ opt | opt <- cppOptions]
                    ++ ["--cppopts=-include" ++ (autogen </> cppHeaderName)]
                    ++ ["--include=" ++ outBaseDir]
                    ++ [ "--cppopts=" ++ opt
                       | pkg <- pkgs
                       , opt <-
                            ["-I" ++ opt | opt <- Installed.includeDirs pkg]
                                ++ [opt | opt@('-' : c : _) <- Installed.ccOptions pkg, c `elem` "DIU"]
                       ]
                    ++ [ "--output-dir=" ++ outBaseDir
                       , "--output=" ++ outRelativeFile
                       , inFile
                       ]

    -- What a C preprocessor is given for the component: the platform's
    -- macros, its cpp-options, its include directories, and the
    -- defines, includes and undefines among its C and C++ options.
    cppOptions =
        platformDefines setting
            ++ Unit.buildCppOptions fields
            ++ ["-I" ++ dir | dir <- includeDirs]
            ++ [opt | opt@('-' : c : _) <- Unit.buildCcOptions fields ++ Unit.buildCxxOptions fields, c `elem` "DIU"]

    configured :: Program -> Either CabalException ConfiguredProgram
    configured program =
        maybe (Left (RequireProgram (programName program))) Right (lookupProgram program progdb)

    configuredVersion :: Program -> VersionRange -> Either CabalException (ConfiguredProgram, Version)
    configuredVersion program range =
        case lookupProgram program progdb of
            Nothing -> Left (NoProgramFound (programName program) range)
            Just prog@ConfiguredProgram{programLocation = location} ->
                case programVersion prog of
                    Just version
                        | withinRange version range -> Right (prog, version)
                        | otherwise -> Left (BadVersionDb (programName program) version range (locationPath location))
                    Nothing -> Left (UnknownVersionDb (programName program) range (locationPath location))

-- | The macros GHC's own CPP defines for the compiler and the platform,
-- for a preprocessor that runs another: the compiler's version, the
-- operating system and architecture latti was built for, and the
-- target's.
platformDefines :: Setting -> [String]
platformDefines setting =
    case compilerFlavor comp of
        GHC ->
            ["-D__GLASGOW_HASKELL__=" ++ versionInt version]
                ++ ["-D" ++ os ++ "_BUILD_OS=1"]
                ++ ["-D" ++ arch ++ "_BUILD_ARCH=1"]
                ++ map (\os' -> "-D" ++ os' ++ "_HOST_OS=1") osStr
                ++ map (\arch' -> "-D" ++ arch' ++ "_HOST_ARCH=1") archStr
        GHCJS ->
            compatGlasgowHaskell
                ++ ["-D__GHCJS__=" ++ versionInt version]
                ++ ["-D" ++ os ++ "_BUILD_OS=1"]
                ++ ["-D" ++ arch ++ "_BUILD_ARCH=1"]
                ++ map (\os' -> "-D" ++ os' ++ "_HOST_OS=1") osStr
                ++ map (\arch' -> "-D" ++ arch' ++ "_HOST_ARCH=1") archStr
        _ -> []
  where
    comp = settingCompiler setting
    Platform hostArch hostOS = settingPlatform setting
    version = compilerVersion comp
    compatGlasgowHaskell =
        maybe
            []
            (\v -> ["-D__GLASGOW_HASKELL__=" ++ versionInt v])
            (compilerCompatVersion GHC comp)
    -- TODO: move this into the compiler abstraction
    -- FIXME: this forces GHC's crazy 4.8.2 -> 408 convention on all
    -- the other compilers. Check if that's really what they want.
    versionInt :: Version -> String
    versionInt v = case versionNumbers v of
        [] -> "1"
        [n] -> show n
        n1 : n2 : _ ->
            -- 6.8.x -> 608
            -- 6.10.x -> 610
            let s1 = show n1
                s2 = show n2
                middle = case s2 of
                    _ : _ : _ -> ""
                    _ -> "0"
             in s1 ++ middle ++ s2
    osStr = case hostOS of
        Linux -> ["linux"]
        Windows -> ["mingw32"]
        OSX -> ["darwin"]
        FreeBSD -> ["freebsd"]
        OpenBSD -> ["openbsd"]
        NetBSD -> ["netbsd"]
        DragonFly -> ["dragonfly"]
        Solaris -> ["solaris2"]
        AIX -> ["aix"]
        HPUX -> ["hpux"]
        IRIX -> ["irix"]
        HaLVM -> []
        IOS -> ["ios"]
        Android -> ["android"]
        Ghcjs -> ["ghcjs"]
        Wasi -> ["wasi"]
        Hurd -> ["gnu"]
        Haiku -> ["haiku"]
        OtherOS _ -> []
    archStr = case hostArch of
        I386 -> ["i386"]
        X86_64 -> ["x86_64"]
        PPC -> ["powerpc"]
        PPC64 -> ["powerpc64"]
        PPC64LE -> ["powerpc64le"]
        Sparc -> ["sparc"]
        Sparc64 -> ["sparc64"]
        Arm -> ["arm"]
        AArch64 -> ["aarch64"]
        Mips -> ["mips"]
        SH -> []
        IA64 -> ["ia64"]
        S390 -> ["s390"]
        S390X -> ["s390x"]
        Alpha -> ["alpha"]
        Hppa -> ["hppa"]
        Rs6000 -> ["rs6000"]
        M68k -> ["m68k"]
        Vax -> ["vax"]
        RISCV64 -> ["riscv64"]
        LoongArch64 -> ["loongarch64"]
        JavaScript -> ["javascript"]
        Wasm32 -> ["wasm32"]
        OtherArch _ -> []
