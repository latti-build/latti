{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | Functions to calculate nix-style hashes for package ids.
--
-- The basic idea is simple, hash the combination of:
--
--   * the package tarball
--   * the ids of all the direct dependencies
--   * other local configuration (flags, profiling, etc)
--
-- See 'PackageHashInputs' for a detailed list of what determines the hash.
module Distribution.Client.PackageHash (
    -- * Calculating package hashes
    PackageHashInputs (..),
    PackageHashConfigInputs (..),
    PackageSourceHash,
    hashedInstalledPackageId,
    hashPackageHashInputs,
    renderPackageHashInputs,
) where

import Distribution.Pretty (prettyShow)

import Distribution.Client.HashValue
import Distribution.Client.Types.ConfiguredId
    ( InstalledPackageId )
import Distribution.Package (
    PackageId,
    PkgconfigName,
    mkComponentId,
 )
import Distribution.Simple.Compiler (
    AbiTag (..),
    CompilerId,
    DebugInfoLevel (..),
    OptimisationLevel (..),
    PackageDBCWD,
    ProfDetailLevel (..),
    showProfDetailLevel,
 )
import Distribution.Simple.InstallDirs (
    PathTemplate,
    fromPathTemplate,
 )
import qualified Distribution.Solver.Types.ComponentDeps as CD
import Distribution.System (Platform)
import Distribution.Types.Flag (
    FlagAssignment,
    showFlagAssignment,
 )
import Distribution.Types.PkgconfigVersion (PkgconfigVersion)

import qualified Data.ByteString.Lazy.Char8 as LBS
import Data.List (intercalate)
import qualified Data.Map as Map
import Data.Map.Strict (Map)
import Data.Maybe (catMaybes, fromMaybe)
import Data.Set (Set)
import qualified Data.Set as Set

-------------------------------
-- Calculating package hashes
--

-- | The unit id of a package or component: its package id, its component,
-- and the first 16 hex digits (64 bits) of the hash of its inputs, the
-- same on every platform. The package id and the component are there for
-- people to read; the hash covers them. 64 bits is ample for an id that
-- only has to be unique among the units that meet in one plan, one
-- package db or one link: nothing addresses content by it (the store's
-- keys are action digests, DESIGN.md §9). Short ids keep the paths that
-- carry them (a unit's directory, its record, its library) within
-- Windows' 260 characters (DESIGN.md §14).
--
-- cabal-install has three forms instead: the full SHA-256 on Linux, a
-- name, version and hash cut to 64 characters on Windows, and on macOS a
-- name without vowels and a 4-byte hash, for the Mach-O linker's limit on
-- load commands. One form makes a plan's ids the same on every platform.
hashedInstalledPackageId :: PackageHashInputs -> InstalledPackageId
hashedInstalledPackageId
    pkghashinputs@PackageHashInputs{pkgHashPkgId, pkgHashComponent} =
        mkComponentId $
            prettyShow pkgHashPkgId
                ++ maybe "" displayComponent pkgHashComponent
                ++ "-"
                ++ showHashValue (truncateHash 8 (hashPackageHashInputs pkghashinputs))
      where
        displayComponent :: CD.Component -> String
        displayComponent CD.ComponentLib = ""
        displayComponent (CD.ComponentSubLib s) = "-l-" ++ prettyShow s
        displayComponent (CD.ComponentFLib s) = "-f-" ++ prettyShow s
        displayComponent (CD.ComponentExe s) = "-e-" ++ prettyShow s
        displayComponent (CD.ComponentTest s) = "-t-" ++ prettyShow s
        displayComponent (CD.ComponentBench s) = "-b-" ++ prettyShow s
        displayComponent CD.ComponentSetup = "-setup"

-- | All the information that contributes to a package's hash, and thus its
-- 'InstalledPackageId'.
data PackageHashInputs = PackageHashInputs
    { pkgHashPkgId :: PackageId
    , pkgHashComponent :: Maybe CD.Component
    , pkgHashSourceHash :: Maybe PackageSourceHash
    -- ^ The tarball's hash; a workspace package has none, so its id is
    -- stable across edits and distinct per configuration.
    , pkgHashPkgConfigDeps :: Set (PkgconfigName, Maybe PkgconfigVersion)
    , pkgHashDirectDeps :: Set InstalledPackageId
    , pkgHashOtherConfig :: PackageHashConfigInputs
    }

type PackageSourceHash = HashValue

-- | Those parts of the package configuration that contribute to the
-- package hash.
data PackageHashConfigInputs = PackageHashConfigInputs
    { pkgHashCompilerId :: CompilerId
    , pkgHashCompilerABI :: AbiTag
    , pkgHashPlatform :: Platform
    , pkgHashFlagAssignment :: FlagAssignment -- complete not partial
    , pkgHashConfigureScriptArgs :: [String] -- just ./configure for build-type Configure
    , pkgHashVanillaLib :: Bool
    , pkgHashSharedLib :: Bool
    , pkgHashDynExe :: Bool
    , pkgHashFullyStaticExe :: Bool
    , pkgHashGHCiLib :: Bool
    , pkgHashProfLib :: Bool
    , pkgHashProfExe :: Bool
    , pkgHashProfLibDetail :: ProfDetailLevel
    , pkgHashProfExeDetail :: ProfDetailLevel
    , pkgHashBytecodeLib :: Bool
    , pkgHashCoverage :: Bool
    , pkgHashOptimization :: OptimisationLevel
    , pkgHashSplitObjs :: Bool
    , pkgHashSplitSections :: Bool
    , pkgHashStripLibs :: Bool
    , pkgHashStripExes :: Bool
    , pkgHashDebugInfo :: DebugInfoLevel
    , pkgHashProgramArgs :: Map String [String]
    , pkgHashExtraLibDirs :: [FilePath]
    , pkgHashExtraLibDirsStatic :: [FilePath]
    , pkgHashExtraFrameworkDirs :: [FilePath]
    , pkgHashExtraIncludeDirs :: [FilePath]
    , pkgHashProgPrefix :: Maybe PathTemplate
    , pkgHashProgSuffix :: Maybe PathTemplate
    , pkgHashPackageDbs :: [Maybe PackageDBCWD]
    , -- Haddock options
      pkgHashDocumentation :: Bool
    , pkgHashHaddockHoogle :: Bool
    , pkgHashHaddockHtml :: Bool
    , pkgHashHaddockHtmlLocation :: Maybe String
    , pkgHashHaddockForeignLibs :: Bool
    , pkgHashHaddockExecutables :: Bool
    , pkgHashHaddockTestSuites :: Bool
    , pkgHashHaddockBenchmarks :: Bool
    , pkgHashHaddockInternal :: Bool
    , pkgHashHaddockCss :: Maybe FilePath
    , pkgHashHaddockLinkedSource :: Bool
    , pkgHashHaddockQuickJump :: Bool
    , pkgHashHaddockContents :: Maybe PathTemplate
    , pkgHashHaddockIndex :: Maybe PathTemplate
    , pkgHashHaddockBaseUrl :: Maybe String
    , pkgHashHaddockResourcesDir :: Maybe String
    , pkgHashHaddockOutputDir :: Maybe FilePath
    , pkgHashHaddockUseUnicode :: Bool
    --     TODO: [required eventually] pkgHashToolsVersions     ?
    --     TODO: [required eventually] pkgHashToolsExtraOptions ?
    }
    deriving Show

-- | Calculate the overall hash to be used for an 'InstalledPackageId'.
hashPackageHashInputs :: PackageHashInputs -> HashValue
hashPackageHashInputs = hashValue . renderPackageHashInputs

-- | Render a textual representation of the 'PackageHashInputs'.
--
-- The 'hashValue' of this text is the overall package hash.
renderPackageHashInputs :: PackageHashInputs -> LBS.ByteString
renderPackageHashInputs
    PackageHashInputs
        { pkgHashPkgId
        , pkgHashComponent
        , pkgHashSourceHash
        , pkgHashDirectDeps
        , pkgHashPkgConfigDeps
        , pkgHashOtherConfig =
            PackageHashConfigInputs{..}
        } =
        -- The purpose of this somewhat laboured rendering (e.g. why not just
        -- use show?) is so that existing package hashes do not change
        -- unnecessarily when new configuration inputs are added into the hash.

        -- In particular, the assumption is that when a new configuration input
        -- is included into the hash, that existing packages will typically get
        -- the default value for that feature. So if we avoid adding entries with
        -- the default value then most of the time adding new features will not
        -- change the hashes of existing packages and so fewer packages will need
        -- to be rebuilt.

        -- TODO: [nice to have] ultimately we probably want to put this config info
        -- into the ghc-pkg db. At that point this should probably be changed to
        -- use the config file infrastructure so it can be read back in again.
        LBS.pack
            $ unlines
            $ catMaybes
            $ [ entry "pkgid" prettyShow pkgHashPkgId
              , mentry "component" show pkgHashComponent
              , mentry "src" showHashValue pkgHashSourceHash
              , entry
                    "pkg-config-deps"
                    ( intercalate ", "
                        . map
                            ( \(pn, mb_v) ->
                                prettyShow pn
                                    ++ case mb_v of
                                        Nothing -> ""
                                        Just v -> " " ++ prettyShow v
                            )
                        . Set.toList
                    )
                    pkgHashPkgConfigDeps
              , entry
                    "deps"
                    ( intercalate ", "
                        . map prettyShow
                        . Set.toList
                    )
                    pkgHashDirectDeps
              , -- and then all the config
                entry "compilerid" prettyShow pkgHashCompilerId
              , entry "compilerabi" prettyShow pkgHashCompilerABI
              , entry "platform" prettyShow pkgHashPlatform
              , opt "flags" mempty showFlagAssignment pkgHashFlagAssignment
              , opt "configure-script" [] unwords pkgHashConfigureScriptArgs
              , opt "vanilla-lib" True prettyShow pkgHashVanillaLib
              , opt "shared-lib" False prettyShow pkgHashSharedLib
              , opt "dynamic-exe" False prettyShow pkgHashDynExe
              , opt "fully-static-exe" False prettyShow pkgHashFullyStaticExe
              , opt "ghci-lib" False prettyShow pkgHashGHCiLib
              , opt "prof-lib" False prettyShow pkgHashProfLib
              , opt "prof-exe" False prettyShow pkgHashProfExe
              , opt "prof-lib-detail" ProfDetailDefault showProfDetailLevel pkgHashProfLibDetail
              , opt "prof-exe-detail" ProfDetailDefault showProfDetailLevel pkgHashProfExeDetail
              , opt "bytecode-lib" False prettyShow pkgHashBytecodeLib
              , opt "hpc" False prettyShow pkgHashCoverage
              , opt "optimisation" NormalOptimisation (show . fromEnum) pkgHashOptimization
              , opt "split-objs" False prettyShow pkgHashSplitObjs
              , opt "split-sections" False prettyShow pkgHashSplitSections
              , opt "stripped-lib" False prettyShow pkgHashStripLibs
              , opt "stripped-exe" True prettyShow pkgHashStripExes
              , opt "debug-info" NormalDebugInfo (show . fromEnum) pkgHashDebugInfo
              , opt "extra-lib-dirs" [] unwords pkgHashExtraLibDirs
              , opt "extra-lib-dirs-static" [] unwords pkgHashExtraLibDirsStatic
              , opt "extra-framework-dirs" [] unwords pkgHashExtraFrameworkDirs
              , opt "extra-include-dirs" [] unwords pkgHashExtraIncludeDirs
              , opt "prog-prefix" Nothing (maybe "" fromPathTemplate) pkgHashProgPrefix
              , opt "prog-suffix" Nothing (maybe "" fromPathTemplate) pkgHashProgSuffix
              , opt "package-dbs" [] (unwords . map show) pkgHashPackageDbs
              , opt "documentation" False prettyShow pkgHashDocumentation
              , opt "haddock-hoogle" False prettyShow pkgHashHaddockHoogle
              , opt "haddock-html" False prettyShow pkgHashHaddockHtml
              , opt "haddock-html-location" Nothing (fromMaybe "") pkgHashHaddockHtmlLocation
              , opt "haddock-foreign-libraries" False prettyShow pkgHashHaddockForeignLibs
              , opt "haddock-executables" False prettyShow pkgHashHaddockExecutables
              , opt "haddock-tests" False prettyShow pkgHashHaddockTestSuites
              , opt "haddock-benchmarks" False prettyShow pkgHashHaddockBenchmarks
              , opt "haddock-internal" False prettyShow pkgHashHaddockInternal
              , opt "haddock-css" Nothing (fromMaybe "") pkgHashHaddockCss
              , opt "haddock-hyperlink-source" False prettyShow pkgHashHaddockLinkedSource
              , opt "haddock-quickjump" False prettyShow pkgHashHaddockQuickJump
              , opt "haddock-contents-location" Nothing (maybe "" fromPathTemplate) pkgHashHaddockContents
              , opt "haddock-index-location" Nothing (maybe "" fromPathTemplate) pkgHashHaddockIndex
              , opt "haddock-base-url" Nothing (fromMaybe "") pkgHashHaddockBaseUrl
              , opt "haddock-resources-dir" Nothing (fromMaybe "") pkgHashHaddockResourcesDir
              , opt "haddock-output-dir" Nothing (fromMaybe "") pkgHashHaddockOutputDir
              , opt "haddock-use-unicode" False prettyShow pkgHashHaddockUseUnicode
              ]
                ++ Map.foldrWithKey (\prog args acc -> opt (prog ++ "-options") [] unwords args : acc) [] pkgHashProgramArgs
      where
        entry key format value = Just (key ++ ": " ++ format value)
        mentry key format value = fmap (\v -> key ++ ": " ++ format v) value
        opt key def format value
            | value == def = Nothing
            | otherwise = entry key format value
