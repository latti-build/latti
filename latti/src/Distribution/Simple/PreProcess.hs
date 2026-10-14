{-# LANGUAGE DataKinds #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE RankNTypes #-}

-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Simple.PreProcess
-- Copyright   :  (c) 2003-2005, Isaac Jones, Malcolm Wallace
-- License     :  BSD3
--
-- Portability :  portable
--
-- The preprocessors, as data: which suffix each takes, and the
-- invocation that turns one source into a Haskell module
-- ('preprocessorInvocation'), a pure function of the configuration.
-- Cabal's driver over a component's sources (@preprocessComponent@,
-- @preprocessFile@) and its 'PreProcessor' closures are gone: the
-- inventory ("Latti.Analysis.Sources") finds the sources, the analysis
-- ("Latti.Analysis.Component") makes one action per source, and the
-- executor runs it (PLAN.md, action graph step 4).
module Distribution.Simple.PreProcess
  ( Preprocessor (..)
  , PPSuffixHandler
  , knownSuffixHandlers
  , ppSuffixes
  , Suffix (..)
  , builtinHaskellSuffixes
  , builtinHaskellBootSuffixes
  , preprocessorInvocation
  , unlitFile
  , platformDefines
  )
where

import Data.Maybe (mapMaybe)

import qualified Distribution.InstalledPackageInfo as Installed
import Distribution.Package
import Distribution.PackageDescription as PD
import Distribution.Simple.BuildPaths
import Distribution.Simple.Compiler
import Distribution.Simple.Errors
import Distribution.Simple.LocalBuildInfo
import qualified Distribution.Simple.PackageIndex as PackageIndex
import Distribution.Simple.PreProcess.Types
import Distribution.Simple.PreProcess.Unlit
import Distribution.Simple.Program
import Distribution.Simple.Utils
import Distribution.System
import Distribution.Utils.Path
import Distribution.Version
import Latti.Invocation (Invocation (..))

import System.FilePath (normalise)
import System.Info (arch, os)

-- | A preprocessor and the suffix of the sources it takes.
type PPSuffixHandler = (Suffix, Preprocessor)

-- | Standard preprocessors: GreenCard, c2hs, hsc2hs, happy, alex and cpphs.
knownSuffixHandlers :: [PPSuffixHandler]
knownSuffixHandlers =
  [ (Suffix "chs", C2hs)
  , (Suffix "hsc", Hsc2hs)
  , (Suffix "x", Alex)
  , (Suffix "y", Happy)
  , (Suffix "ly", Happy)
  , (Suffix "cpphs", Cpphs)
  ]

-- | Convenience function; get the suffixes of these preprocessors.
ppSuffixes :: [PPSuffixHandler] -> [Suffix]
ppSuffixes = map fst

-- | Unlit a literate Haskell file into another: how a @Setup.lhs@ becomes
-- the Setup executable's source.
unlitFile :: FilePath -> FilePath -> IO ()
unlitFile inFile outFile =
  withUTF8FileContents inFile $ \contents ->
    either (writeUTF8File outFile) dieWithException (unlit inFile contents)

-- | The invocation of a preprocessor on one source. The input is a source
-- directory and the file under it; the output is the build directory and
-- the file under it. Both are relative to the package directory, where
-- the program runs. Fails when the program, or the version of it the
-- preprocessor needs, is not configured.
preprocessorInvocation
  :: Preprocessor
  -> BuildInfo
  -> LocalBuildInfo
  -> ComponentLocalBuildInfo
  -> (SymbolicPath Pkg (Dir Source), RelativePath Source File)
  -> (SymbolicPath Pkg (Dir Build), FilePath)
  -> Either CabalException Invocation
preprocessorInvocation pp bi lbi clbi (inBaseDir, inRelativeFile) (outBaseDir, outRelativeFile) =
  case pp of
    Hsc2hs -> hsc2hs
    C2hs -> c2hs
    Alex -> standard alexProgram ["-g"]
    Happy -> standard happyProgram ["-agc"]
    Cpphs -> ghcCpp
  where
    inFile = normalise (getSymbolicPath inBaseDir </> getSymbolicPath inRelativeFile)
    outFile = normalise (getSymbolicPath outBaseDir </> outRelativeFile)
    progdb = withPrograms lbi
    -- See Note [Symbolic paths] in Distribution.Utils.Path
    u :: SymbolicPathX allowAbs Pkg to -> FilePath
    u = interpretSymbolicPathCWD

    simple prog args = Invocation{invocationProgram = prog, invocationArgs = args, invocationResponseFile = Nothing}

    -- alex and happy: the program with its flags, the output and the input.
    standard program args = do
      prog <- configured program
      return (simple prog (args ++ ["-o", outFile, inFile]))

    -- cpphs sources go through GHC's own preprocessor.
    ghcCpp = do
      prog <- configured ghcProgram
      return $
        simple prog $
          ["-E", "-cpp"]
            -- This is a bit of an ugly hack. We're going to
            -- unlit the file ourselves later on if appropriate,
            -- so we need GHC not to unlit it now or it'll get
            -- double-unlitted. In the future we might switch to
            -- using cpphs --unlit instead.
            ++ ["-x", "hs"]
            ++ ["-optP-include", "-optP" ++ u (autogenComponentModulesDir lbi clbi </> makeRelativePathEx cppHeaderName)]
            ++ ["-o", outFile, inFile]
            ++ getCppOptions bi lbi

    hsc2hs = do
      gccProg <- configured gccProgram
      (hsc2hsProg, hsc2hsVersion) <- configuredVersion hsc2hsProgram anyVersion
      -- See Trac #13896 and https://github.com/haskell/cabal/issues/3122.
      let isCross = hostPlatform lbi /= buildPlatform
          crossFlags = ["-x" | isCross]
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

    -- Returns a list of command line arguments that can either be passed
    -- directly, or via a response file.
    hsc2hsArgs :: Version -> ConfiguredProgram -> [String]
    hsc2hsArgs hsc2hsVersion gccProg =
      cflags
        ++ ldflags
        ++ preccldFlags
        ++ hsc2hsOptions bi
        ++ postccldFlags
        ++ ["-o", outFile, inFile]
      where
        ldflags =
          map ("--lflag=" ++) $
            ordNub $
              concat
                [ programDefaultArgs gccProg ++ programOverrideArgs gccProg
                , osxFrameworkDirs
                , [ arg
                  | isOSX
                  , opt <- map getSymbolicPath (PD.frameworks bi) ++ concatMap Installed.frameworks pkgs
                  , arg <- ["-framework", opt]
                  ]
                , -- Note that on ELF systems, wherever we use -L, we must also use -R
                  -- because presumably that -L dir is not on the normal path for the
                  -- system's dynamic linker. This is needed because hsc2hs works by
                  -- compiling a C program and then running it.

                  -- Options from the current package:
                  [ "-L" ++ u opt
                  | opt <-
                      if withFullyStaticExe lbi
                        then PD.extraLibDirsStatic bi
                        else PD.extraLibDirs bi
                  ]
                , [ "-Wl,-R," ++ u opt
                  | isELF
                  , opt <-
                      if withFullyStaticExe lbi
                        then PD.extraLibDirsStatic bi
                        else PD.extraLibDirs bi
                  ]
                , ["-l" ++ opt | opt <- PD.extraLibs bi]
                , PD.ldOptions bi
                , -- Options from dependent packages
                  [ opt
                  | pkg <- pkgs
                  , opt <-
                      ["-L" ++ opt | opt <- Installed.libraryDirs pkg]
                        ++ [ "-Wl,-R," ++ opt | isELF, opt <- Installed.libraryDirs pkg
                           ]
                        ++ [ "-l" ++ opt
                           | opt <-
                              if withFullyStaticExe lbi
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
                , platformDefines lbi
                , -- Options from the current package:
                  ["-I" ++ u dir | dir <- PD.includeDirs bi]
                , [ "-I" ++ u (buildDir lbi </> unsafeCoerceSymbolicPath relDir)
                  | relDir <- mapMaybe symbolicPathRelative_maybe $ PD.includeDirs bi
                  ]
                , -- hsc2hs uses the C ABI
                  -- We assume that there are only C sources
                  -- and C++ functions are exported via a C
                  -- interface and wrapped in a C source file.
                  -- Therefore we do not supply C++ flags
                  -- because there will not be C++ sources.
                  --
                  -- DO NOT add PD.cxxOptions unless this changes!
                  PD.ccOptions bi ++ PD.cppOptions bi
                ,
                  [ "-I" ++ u (autogenComponentModulesDir lbi clbi)
                  , "-I" ++ u (autogenPackageModulesDir lbi)
                  , "-include"
                  , u $ autogenComponentModulesDir lbi clbi </> makeRelativePathEx cppHeaderName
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

        -- hsc2hs flag parsing was wrong
        -- (see -- https://github.com/haskell/hsc2hs/issues/35)
        -- so we need to put -- --cc/--ld *after* hsc2hsOptions,
        -- for older hsc2hs (pre 0.68.8) so that they can be overridden.
        ccldFlags =
          [ "--cc=" ++ programPath gccProg
          , "--ld=" ++ programPath gccProg
          ]

        (preccldFlags, postccldFlags)
          | hsc2hsVersion >= mkVersion [0, 68, 8] = (ccldFlags, [])
          | otherwise = ([], ccldFlags)

        hacked_index = packageHacks (installedPkgs lbi)
        -- Look only at the dependencies of the current component
        -- being built!  This relies on 'installedPkgs' maintaining
        -- 'InstalledPackageInfo' for internal deps too; see #2971.
        pkgs = PackageIndex.topologicalOrder $
          case PackageIndex.dependencyClosure
            hacked_index
            (map fst (componentPackageDeps clbi)) of
            Left index' -> index'
            Right inf ->
              error ("ppHsc2hs: broken closure: " ++ show inf)
        isOSX = case buildOS of OSX -> True; _ -> False
        isELF = case buildOS of OSX -> False; Windows -> False; AIX -> False; _ -> True
        packageHacks = case compilerFlavor (compiler lbi) of
          GHC -> hackRtsPackage
          GHCJS -> hackRtsPackage
          _ -> id
        -- We don't link in the actual Haskell libraries of our dependencies, so
        -- the -u flags in the ldOptions of the rts package mean linking fails on
        -- OS X (its ld is a tad stricter than gnu ld). Thus we remove the
        -- ldOptions for GHC's rts package:
        hackRtsPackage index =
          case PackageIndex.lookupPackageName index (mkPackageName "rts") of
            [(_, [rts])] ->
              PackageIndex.insert rts{Installed.ldOptions = []} index
            _ -> error "No (or multiple) ghc rts package is registered!!"

    c2hs = do
      c2hsProg <- fst <$> configuredVersion c2hsProgram (orLaterVersion (mkVersion [0, 15]))
      gccProg <- configured gccProgram
      let pkgs = PackageIndex.topologicalOrder (installedPkgs lbi)
      return $
        simple c2hsProg $
          -- Options from the current package:
          ["--cpp=" ++ programPath gccProg, "--cppopts=-E"]
            ++ ["--cppopts=" ++ opt | opt <- getCppOptions bi lbi]
            ++ ["--cppopts=-include" ++ u (autogenComponentModulesDir lbi clbi </> makeRelativePathEx cppHeaderName)]
            ++ ["--include=" ++ getSymbolicPath outBaseDir]
            -- Options from dependent packages
            ++ [ "--cppopts=" ++ opt
               | pkg <- pkgs
               , opt <-
                  ["-I" ++ opt | opt <- Installed.includeDirs pkg]
                    ++ [ opt | opt@('-' : c : _) <- Installed.ccOptions pkg,
                       -- c2hs uses the C ABI
                       -- We assume that there are only C sources
                       -- and C++ functions are exported via a C
                       -- interface and wrapped in a C source file.
                       -- Therefore we do not supply C++ flags
                       -- because there will not be C++ sources.
                       --
                       --
                       -- DO NOT add Installed.cxxOptions unless this changes!
                       c `elem` "DIU"
                       ]
               ]
            -- TODO: install .chi files for packages, so we can --include
            -- those dirs here, for the dependencies

            -- input and output files
            ++ [ "--output-dir=" ++ getSymbolicPath outBaseDir
               , "--output=" ++ outRelativeFile
               , inFile
               ]

    -- The program, as configured; Cabal looked it up again on the search
    -- path here, which the environment did once.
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

-- TODO: perhaps use this with hsc2hs too
-- TODO: remove cc-options from cpphs for cabal-version: >= 1.10
-- TODO: Refactor and add separate getCppOptionsForHs, getCppOptionsForCxx, & getCppOptionsForC
--      instead of combining all these cases in a single function. This blind combination can
--      potentially lead to compilation inconsistencies.
getCppOptions :: BuildInfo -> LocalBuildInfo -> [String]
getCppOptions bi lbi =
  platformDefines lbi
    ++ cppOptions bi
    ++ ["-I" ++ getSymbolicPath dir | dir <- PD.includeDirs bi]
    ++ [opt | opt@('-' : c : _) <- PD.ccOptions bi ++ PD.cxxOptions bi, c `elem` "DIU"]

platformDefines :: LocalBuildInfo -> [String]
platformDefines lbi =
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
    comp = compiler lbi
    Platform hostArch hostOS = hostPlatform lbi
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
