-- | Translate the Setup flags that latti builds for the Cabal library it links
-- into flags an older Cabal library understands.
--
-- Extracted from cabal-install's "Distribution.Client.Setup", which is
-- otherwise cabal-install's command-line interface and is not carried over.
-- The functions are unchanged.
module Distribution.Client.SetupCompat (
    filterCommonFlags,
    filterConfigureFlags,
    filterBuildFlags,
    filterTestFlags,
    filterReplFlags,
    filterBenchmarkFlags,
    filterHaddockArgs,
    filterHaddockFlags,
    filterRegisterFlags,
    filterCopyFlags,
) where

import Control.Exception (assert)
import Data.Maybe (mapMaybe)
import Distribution.Simple.Configure (computeEffectiveProfiling)
import Distribution.Simple.InstallDirs (
    InstallDirs (..),
    combinePathTemplate,
 )
import Distribution.Simple.Setup
import qualified Distribution.Simple.Setup as Cabal
import Distribution.Types.GivenComponent
import Distribution.Types.LibraryName
import Distribution.Types.PackageId
import Distribution.Types.UnqualComponentName
import Distribution.Utils.NubList (toNubList)
import Distribution.Verbosity
import Distribution.Version (Version, mkVersion, nullVersion)

filterCommonFlags :: CommonSetupFlags -> Version -> CommonSetupFlags
filterCommonFlags flags cabalLibVersion
    -- NB: we expect the latest version to be the most common case,
    -- so test it first.
    | cabalLibVersion >= mkVersion [3, 13, 0] = flags_latest
    | cabalLibVersion < mkVersion [1, 2, 5] = flags_1_2_5
    | cabalLibVersion < mkVersion [2, 1, 0] = flags_2_1_0
    | cabalLibVersion < mkVersion [3, 13, 0] = flags_3_13_0
    | otherwise = error "the impossible just happened" -- see first guard
  where
    flags_latest = flags
    flags_3_13_0 =
        flags_latest
            { -- Cabal < 3.13 does not support the --working-dir flag.
              setupWorkingDir = NoFlag
            , -- Or the --keep-temp-files flag.
              setupKeepTempFiles = NoFlag
            }
    flags_2_1_0 =
        flags_3_13_0
            { -- Cabal < 2.1 doesn't know about -v +timestamp modifier
              setupVerbosity = fmap verboseNoTimestamp (setupVerbosity flags_3_13_0)
            }
    flags_1_2_5 =
        flags_2_1_0
            { -- Cabal < 1.25 doesn't have extended verbosity syntax
              setupVerbosity =
                fmap verboseNoFlags (setupVerbosity flags_2_1_0)
            }

-- | Given some 'ConfigFlags' for the version of Cabal that
-- cabal-install was built with, and a target older 'Version' of
-- Cabal that we want to pass these flags to, convert the
-- flags into a form that will be accepted by the older
-- Setup script.  Generally speaking, this just means filtering
-- out flags that the old Cabal library doesn't understand, but
-- in some cases it may also mean "emulating" a feature using
-- some more legacy flags.
filterConfigureFlags :: ConfigFlags -> Version -> ConfigFlags
filterConfigureFlags flags cabalLibVersion =
    let flags' = filterConfigureFlags' flags cabalLibVersion
     in flags'
            { configCommonFlags =
                filterCommonFlags (configCommonFlags flags') cabalLibVersion
            }

filterConfigureFlags' :: ConfigFlags -> Version -> ConfigFlags
filterConfigureFlags' flags cabalLibVersion
    -- NB: we expect the latest version to be the most common case,
    -- so test it first.
    | cabalLibVersion >= mkVersion [3, 17, 0] = flags_latest
    -- The naming convention is that flags_version gives flags with
    -- all flags *introduced* in version eliminated.
    -- It is NOT the latest version of Cabal library that
    -- these flags work for; version of introduction is a more
    -- natural metric.
    | cabalLibVersion < mkVersion [1, 3, 10] = flags_1_3_10
    | cabalLibVersion < mkVersion [1, 10, 0] = flags_1_10_0
    | cabalLibVersion < mkVersion [1, 12, 0] = flags_1_12_0
    | cabalLibVersion < mkVersion [1, 14, 0] = flags_1_14_0
    | cabalLibVersion < mkVersion [1, 18, 0] = flags_1_18_0
    | cabalLibVersion < mkVersion [1, 19, 1] = flags_1_19_1
    | cabalLibVersion < mkVersion [1, 19, 2] = flags_1_19_2
    | cabalLibVersion < mkVersion [1, 21, 1] = flags_1_21_1
    | cabalLibVersion < mkVersion [1, 22, 0] = flags_1_22_0
    | cabalLibVersion < mkVersion [1, 22, 1] = flags_1_22_1
    | cabalLibVersion < mkVersion [1, 23, 0] = flags_1_23_0
    | cabalLibVersion < mkVersion [1, 25, 0] = flags_1_25_0
    | cabalLibVersion < mkVersion [2, 1, 0] = flags_2_1_0
    | cabalLibVersion < mkVersion [2, 5, 0] = flags_2_5_0
    | cabalLibVersion < mkVersion [3, 7, 0] = flags_3_7_0
    | cabalLibVersion < mkVersion [3, 11, 0] = flags_3_11_0
    | cabalLibVersion < mkVersion [3, 13, 0] = flags_3_13_0
    | cabalLibVersion < mkVersion [3, 17, 0] = flags_3_17_0
    | otherwise = error "the impossible just happened" -- see first guard
  where
    flags_latest =
        flags
            { -- Cabal >= 1.19.1 uses '--dependency' and does not need '--constraint'.
              -- Note: this is not in the wrong place. configConstraints gets
              -- repopulated in flags_1_19_1 but it needs to be set to empty for
              -- newer versions first.
              configConstraints = []
            }

    flags_3_17_0 =
        flags_latest
            { configBytecodeLib = NoFlag
            , configInstallDirs = (configInstallDirs flags){bytecodelibdir = NoFlag}
            }

    flags_3_13_0 =
        let scrubVersion pc =
                pc
                    { promisedComponentPackage =
                        (promisedComponentPackage pc){pkgVersion = nullVersion}
                    }
         in -- Earlier Cabal versions don't understand about ..
            flags_3_17_0
                { -- Building profiled shared libraries
                  configProfShared = NoFlag
                , configIgnoreBuildTools = NoFlag
                , -- Older versions of Cabal don't include the package version in the
                  -- --promised-dependency flag, by setting the version to nullVersion,
                  -- it won't be printed.
                  configPromisedDependencies =
                    map scrubVersion (configPromisedDependencies flags)
                }

    flags_3_11_0 =
        flags_3_13_0
            { -- It's too late to convert configPromisedDependencies to anything
              -- meaningful, so we just assert that it's empty.
              -- We add a Cabal>=3.11 constraint before solving when multi-repl is
              -- enabled, so this should never trigger.
              configPromisedDependencies = assert (null $ configPromisedDependencies flags) []
            , -- Cabal < 3.11 does not understand '--coverage-for', which is OK
              -- because previous versions of Cabal using coverage implied
              -- whole-package builds (cuz_coverage), and determine the path to
              -- libraries mix dirs from the testsuite root with a small hack.
              configCoverageFor = NoFlag
            }

    flags_3_7_0 =
        flags_3_11_0
            { -- Cabal < 3.7 does not know about --extra-lib-dirs-static
              configExtraLibDirsStatic = []
            , -- Cabal < 3.7 does not understand '--enable-build-info' or '--disable-build-info'
              configDumpBuildInfo = NoFlag
            }

    flags_2_5_0 =
        flags_3_7_0
            { -- Cabal < 2.5 does not understand --dependency=pkg:component=cid
              -- (public sublibraries), so we convert it to the legacy
              -- --dependency=pkg_or_internal_component=cid
              configDependencies =
                let convertToLegacyInternalDep (GivenComponent _ (LSubLibName cn) cid) =
                        Just $
                            GivenComponent
                                (unqualComponentNameToPackageName cn)
                                LMainLibName
                                cid
                    convertToLegacyInternalDep (GivenComponent pn LMainLibName cid) =
                        Just $ GivenComponent pn LMainLibName cid
                 in mapMaybe convertToLegacyInternalDep (configDependencies flags)
            , -- Cabal < 2.5 doesn't know about '--allow-depending-on-private-libs'.
              configAllowDependingOnPrivateLibs = NoFlag
            , -- Cabal < 2.5 doesn't know about '--enable/disable-executable-static'.
              configFullyStaticExe = NoFlag
            }

    flags_2_1_0 =
        flags_2_5_0
            { -- Cabal < 2.1 doesn't know about --<enable|disable>-static
              configStaticLib = NoFlag
            , configSplitSections = NoFlag
            }

    flags_1_25_0 =
        flags_2_1_0
            { -- Cabal < 1.25.0 doesn't know about --dynlibdir.
              configInstallDirs = configInstallDirs_1_25_0
            , -- Cabal < 1.25 doesn't support --deterministic
              configDeterministic = mempty
            }
    configInstallDirs_1_25_0 =
        let dirs = configInstallDirs flags
         in dirs
                { dynlibdir = NoFlag
                , libexecsubdir = NoFlag
                , libexecdir =
                    maybeToFlag $
                        combinePathTemplate
                            <$> flagToMaybe (libexecdir dirs)
                            <*> flagToMaybe (libexecsubdir dirs)
                }
    -- Cabal < 1.23 doesn't know about '--profiling-detail'.
    -- Cabal < 1.23 has a hacked up version of 'enable-profiling'
    -- which we shouldn't use.
    (tryLibProfiling, _tryLibProfilingShared, tryExeProfiling) = computeEffectiveProfiling flags
    flags_1_23_0 =
        flags_1_25_0
            { configProfDetail = NoFlag
            , configProfLibDetail = NoFlag
            , configIPID = NoFlag
            , configProf = NoFlag
            , configProfExe = Flag tryExeProfiling
            , configProfLib = Flag tryLibProfiling
            }

    -- Cabal == 1.22.0.* had a discontinuity (see #5946 or e9a8d48a3adce34d)
    -- due to temporary amnesia of the --*-executable-profiling flags
    flags_1_22_1 =
        flags_1_23_0
            { configDebugInfo = NoFlag
            , configProfExe = NoFlag
            }

    -- Cabal < 1.22 doesn't know about '--disable-debug-info'.
    flags_1_22_0 = flags_1_23_0{configDebugInfo = NoFlag}

    -- Cabal < 1.21.1 doesn't know about 'disable-relocatable'
    -- Cabal < 1.21.1 doesn't know about 'enable-profiling'
    -- (but we already dealt with it in flags_1_23_0)
    flags_1_21_1 =
        flags_1_22_0
            { configRelocatable = NoFlag
            , configCoverage = NoFlag
            , configLibCoverage = configCoverage flags
            }
    -- Cabal < 1.19.2 doesn't know about '--exact-configuration' and
    -- '--enable-library-stripping'.
    flags_1_19_2 =
        flags_1_21_1
            { configExactConfiguration = NoFlag
            , configStripLibs = NoFlag
            }
    -- Cabal < 1.19.1 uses '--constraint' instead of '--dependency'.
    flags_1_19_1 =
        flags_1_19_2
            { configDependencies = []
            , configConstraints = configConstraints flags
            }
    -- Cabal < 1.18.0 doesn't know about --extra-prog-path and --sysconfdir.
    flags_1_18_0 =
        flags_1_19_1
            { configProgramPathExtra = toNubList []
            , configInstallDirs = configInstallDirs_1_18_0
            }
    configInstallDirs_1_18_0 = (configInstallDirs flags_1_19_1){sysconfdir = NoFlag}
    -- Cabal < 1.14.0 doesn't know about '--disable-benchmarks'.
    flags_1_14_0 = flags_1_18_0{configBenchmarks = NoFlag}
    -- Cabal < 1.12.0 doesn't know about '--enable/disable-executable-dynamic'
    -- and '--enable/disable-library-coverage'.
    flags_1_12_0 =
        flags_1_14_0
            { configLibCoverage = NoFlag
            , configDynExe = NoFlag
            }
    -- Cabal < 1.10.0 doesn't know about '--disable-tests'.
    flags_1_10_0 = flags_1_12_0{configTests = NoFlag}
    -- Cabal < 1.3.10 does not grok the '--constraints' flag.
    flags_1_3_10 = flags_1_10_0{configConstraints = []}

-- | Given some 'BuildFlags' for the version of @Cabal@ that
-- @cabal-install@ was built with, and a target older 'Version' of
-- @Cabal@ that we want to pass these flags to, convert the
-- flags into a form that will be accepted by the older
-- @Setup@ script.  Generally speaking, this just means filtering
-- out flags that the old @Cabal@ library doesn't understand, but
-- in some cases it may also mean "emulating" a feature using
-- some more legacy flags.
filterBuildFlags :: BuildFlags -> Version -> BuildFlags
filterBuildFlags flags cabalLibVersion =
    flags
        { buildCommonFlags =
            filterCommonFlags (buildCommonFlags flags) cabalLibVersion
        }

-- | Given some 'TestFlags' for the version of Cabal that
-- cabal-install was built with, and a target older 'Version' of
-- Cabal that we want to pass these flags to, convert the
-- flags into a form that will be accepted by the older
-- Setup script.  Generally speaking, this just means filtering
-- out flags that the old Cabal library doesn't understand, but
-- in some cases it may also mean "emulating" a feature using
-- some more legacy flags.
filterTestFlags :: TestFlags -> Version -> TestFlags
filterTestFlags flags cabalLibVersion =
    let flags' = filterTestFlags' flags cabalLibVersion
     in flags'
            { testCommonFlags =
                filterCommonFlags (testCommonFlags flags') cabalLibVersion
            }

filterTestFlags' :: TestFlags -> Version -> TestFlags
filterTestFlags' flags cabalLibVersion
    -- NB: we expect the latest version to be the most common case,
    -- so test it first.
    | cabalLibVersion >= mkVersion [3, 0, 0] = flags_latest
    -- The naming convention is that flags_version gives flags with
    -- all flags *introduced* in version eliminated.
    -- It is NOT the latest version of Cabal library that
    -- these flags work for; version of introduction is a more
    -- natural metric.
    | cabalLibVersion < mkVersion [3, 0, 0] = flags_3_0_0
    | otherwise = error "the impossible just happened" -- see first guard
  where
    flags_latest = flags
    flags_3_0_0 =
        flags_latest
            { -- Cabal < 3.0 doesn't know about --test-wrapper
              Cabal.testWrapper = NoFlag
            }

-- | Given some 'ReplFlags' for the version of @Cabal@ that
-- @cabal-install@ was built with, and a target older 'Version' of
-- @Cabal@ that we want to pass these flags to, convert the
-- flags into a form that will be accepted by the older
-- @Setup@ script.  Generally speaking, this just means filtering
-- out flags that the old @Cabal@ library doesn't understand, but
-- in some cases it may also mean "emulating" a feature using
-- some more legacy flags.
filterReplFlags :: ReplFlags -> Version -> ReplFlags
filterReplFlags flags cabalLibVersion =
    flags
        { replCommonFlags =
            (filterCommonFlags (replCommonFlags flags) cabalLibVersion)
                { -- `cabal repl` knew about `--keep-temp-files` before other commands did.
                  setupKeepTempFiles = setupKeepTempFiles (replCommonFlags flags)
                }
        }

-- | Given some 'BenchmarkFlags' for the version of @Cabal@ that
-- @cabal-install@ was built with, and a target older 'Version' of
-- @Cabal@ that we want to pass these flags to, convert the
-- flags into a form that will be accepted by the older
-- @Setup@ script.  Generally speaking, this just means filtering
-- out flags that the old @Cabal@ library doesn't understand, but
-- in some cases it may also mean "emulating" a feature using
-- some more legacy flags.
filterBenchmarkFlags :: BenchmarkFlags -> Version -> BenchmarkFlags
filterBenchmarkFlags flags cabalLibVersion =
    flags
        { benchmarkCommonFlags =
            filterCommonFlags (benchmarkCommonFlags flags) cabalLibVersion
        }

filterHaddockArgs :: [String] -> Version -> [String]
filterHaddockArgs args cabalLibVersion
    | cabalLibVersion >= mkVersion [2, 3, 0] = args_latest
    | cabalLibVersion < mkVersion [2, 3, 0] = args_2_3_0
    | otherwise = args_latest
  where
    args_latest = args

    -- Cabal < 2.3 doesn't know about per-component haddock
    args_2_3_0 = []

-- | Given some 'HaddockFlags' for the version of @Cabal@ that
-- @cabal-install@ was built with, and a target older 'Version' of
-- @Cabal@ that we want to pass these flags to, convert the
-- flags into a form that will be accepted by the older
-- @Setup@ script.  Generally speaking, this just means filtering
-- out flags that the old @Cabal@ library doesn't understand, but
-- in some cases it may also mean "emulating" a feature using
-- some more legacy flags.
filterHaddockFlags :: HaddockFlags -> Version -> HaddockFlags
filterHaddockFlags flags cabalLibVersion
    | cabalLibVersion >= mkVersion [2, 3, 0] = flags_latest
    | cabalLibVersion < mkVersion [2, 3, 0] = flags_2_3_0
    | otherwise = flags_latest
  where
    flags_latest =
        flags
            { haddockCommonFlags =
                (filterCommonFlags (haddockCommonFlags flags) cabalLibVersion)
                    { -- `cabal haddock` knew about `--keep-temp-files` before other commands did.
                      setupKeepTempFiles = setupKeepTempFiles (haddockCommonFlags flags)
                    }
            }

    flags_2_3_0 =
        flags_latest
            { -- Cabal < 2.3 doesn't know about per-component haddock
              haddockCommonFlags =
                (haddockCommonFlags flags_latest)
                    { setupTargets = []
                    }
            }

-- | Given some 'RegisterFlags' for the version of @Cabal@ that
-- @cabal-install@ was built with, and a target older 'Version' of
-- @Cabal@ that we want to pass these flags to, convert the
-- flags into a form that will be accepted by the older
-- @Setup@ script.  Generally speaking, this just means filtering
-- out flags that the old @Cabal@ library doesn't understand, but
-- in some cases it may also mean "emulating" a feature using
-- some more legacy flags.
filterRegisterFlags :: RegisterFlags -> Version -> RegisterFlags
filterRegisterFlags flags cabalLibVersion =
    flags
        { registerCommonFlags =
            filterCommonFlags (registerCommonFlags flags) cabalLibVersion
        }

-- | Given some 'CopyFlags' for the version of @Cabal@ that
-- @cabal-install@ was built with, and a target older 'Version' of
-- @Cabal@ that we want to pass these flags to, convert the
-- flags into a form that will be accepted by the older
-- @Setup@ script.  Generally speaking, this just means filtering
-- out flags that the old @Cabal@ library doesn't understand, but
-- in some cases it may also mean "emulating" a feature using
-- some more legacy flags.
filterCopyFlags :: CopyFlags -> Version -> CopyFlags
filterCopyFlags flags cabalLibVersion =
    flags
        { copyCommonFlags = filterCommonFlags (copyCommonFlags flags) cabalLibVersion
        }
