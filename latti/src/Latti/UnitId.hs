{-# LANGUAGE NamedFieldPuns #-}

-- | A unit's id (DESIGN.md §8): its package id, its component, and the
-- first 16 hex digits (64 bits) of the SHA-256 of its inputs, the same on
-- every platform.
--
-- The inputs and their encoding are cabal-install's, so that an id is the
-- one cabal-install's code gave: a line @key: value@ per input, in a fixed
-- order, where an input at its default value has no line, so that adding
-- an input with a default moves no id. cabal-install hashes inputs that
-- @latti@ never sets (the Haddock options and the package databases);
-- each is at its default, has no line, and is not an input here.
--
-- The package id and the component are in the id for people to read; the
-- hash covers them. 64 bits is ample for an id that only has to be unique
-- among the units that meet in one plan, one package db or one link:
-- nothing addresses content by it (the store's keys are action digests,
-- DESIGN.md §9). Short ids keep the paths that carry them (a unit's
-- directory, its record, its library) within Windows' 260 characters
-- (DESIGN.md §14). cabal-install has three forms instead: the full
-- SHA-256 on Linux, a name, version and hash cut to 64 characters on
-- Windows, and on macOS a name without vowels and a 4-byte hash, for the
-- Mach-O linker's limit on load commands.
module Latti.UnitId (
    UnitIdInputs (..),
    hashedComponentId,
    renderUnitIdInputs,
) where

import qualified Data.ByteString.Lazy.Char8 as LBS
import Data.List (intercalate)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (catMaybes)
import Data.Set (Set)
import qualified Data.Set as Set

import Distribution.Compiler (AbiTag, CompilerId)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (DebugInfoLevel (..), OptimisationLevel (..), ProfDetailLevel (..), showProfDetailLevel)
import Distribution.Simple.InstallDirs (PathTemplate, fromPathTemplate)
import Distribution.System (Platform)
import Distribution.Types.ComponentId (ComponentId, mkComponentId)
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.Flag (FlagAssignment, showFlagAssignment)
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.PackageId (PackageId)
import Distribution.Types.PkgconfigName (PkgconfigName)
import Distribution.Types.LibraryName (LibraryName (..))
import qualified Distribution.Solver.Types.ComponentDeps as CD

import Distribution.Client.HashValue (HashValue, hashValue, showHashValue, truncateHash)

-- | What a unit's id is a hash of.
data UnitIdInputs = UnitIdInputs
    { inputsPackage :: PackageId
    , inputsComponent :: Maybe ComponentName
    -- ^ The unit's component; none for a unit that is the package whole.
    , inputsSourceHash :: Maybe HashValue
    -- ^ The tarball's hash; a workspace package has none, so its id is
    -- stable across edits and distinct per configuration.
    , inputsPkgconfigDepends :: Set PkgconfigName
    -- ^ The names only: the version of a system library is the machine's,
    -- an input of the actions that use it, not of the unit's identity,
    -- which nothing compiles into code (DESIGN.md §8). cabal-install
    -- hashes the version too.
    , inputsDependencies :: Set ComponentId
    -- ^ The ids of the units it depends on, libraries and tools.
    , inputsCompiler :: CompilerId
    , inputsAbi :: AbiTag
    , inputsPlatform :: Platform
    , inputsFlags :: FlagAssignment
    -- ^ The package's flags, every one of them.
    , inputsConfigureArgs :: [String]
    -- ^ The arguments of a Configure package's @configure@ script.
    , inputsBuildOptions :: LBC.BuildOptions
    , inputsProgramArgs :: Map String [String]
    -- ^ The extra arguments of each program, as the planner normalises
    -- them.
    , inputsExtraLibDirs :: [FilePath]
    , inputsExtraLibDirsStatic :: [FilePath]
    , inputsExtraFrameworkDirs :: [FilePath]
    , inputsExtraIncludeDirs :: [FilePath]
    , inputsProgPrefix :: Maybe PathTemplate
    , inputsProgSuffix :: Maybe PathTemplate
    }

-- | The unit's id: @<package id>[<component>]-<hash>@, where a component
-- other than the main library is @-l-@, @-e-@, @-t-@, @-b-@ or @-f-@ and
-- its name.
hashedComponentId :: UnitIdInputs -> ComponentId
hashedComponentId inputs@UnitIdInputs{inputsPackage, inputsComponent} =
    mkComponentId $
        prettyShow inputsPackage
            ++ maybe "" component inputsComponent
            ++ "-"
            ++ showHashValue (truncateHash 8 (hashValue (renderUnitIdInputs inputs)))
  where
    component c = case c of
        CLibName LMainLibName -> ""
        CLibName (LSubLibName s) -> "-l-" ++ prettyShow s
        CFLibName s -> "-f-" ++ prettyShow s
        CExeName s -> "-e-" ++ prettyShow s
        CTestName s -> "-t-" ++ prettyShow s
        CBenchName s -> "-b-" ++ prettyShow s

-- | The text the id hashes. Each character is written as its low eight
-- bits, as cabal-install wrote it ('LBS.pack').
renderUnitIdInputs :: UnitIdInputs -> LBS.ByteString
renderUnitIdInputs
    UnitIdInputs
        { inputsPackage
        , inputsComponent
        , inputsSourceHash
        , inputsPkgconfigDepends
        , inputsDependencies
        , inputsCompiler
        , inputsAbi
        , inputsPlatform
        , inputsFlags
        , inputsConfigureArgs
        , inputsBuildOptions = o
        , inputsProgramArgs
        , inputsExtraLibDirs
        , inputsExtraLibDirsStatic
        , inputsExtraFrameworkDirs
        , inputsExtraIncludeDirs
        , inputsProgPrefix
        , inputsProgSuffix
        } =
        LBS.pack . unlines . catMaybes $
            [ entry "pkgid" prettyShow inputsPackage
            , -- cabal-install's 'Show' of its component type.
              (\c -> "component: " ++ show (CD.componentNameToComponent c)) <$> inputsComponent
            , ("src: " ++) . showHashValue <$> inputsSourceHash
            , entry "pkg-config-deps" (intercalate ", " . map prettyShow . Set.toList) inputsPkgconfigDepends
            , entry "deps" (intercalate ", " . map prettyShow . Set.toList) inputsDependencies
            , entry "compilerid" prettyShow inputsCompiler
            , entry "compilerabi" prettyShow inputsAbi
            , entry "platform" prettyShow inputsPlatform
            , opt "flags" mempty showFlagAssignment inputsFlags
            , opt "configure-script" [] unwords inputsConfigureArgs
            , opt "vanilla-lib" True prettyShow (LBC.withVanillaLib o)
            , opt "shared-lib" False prettyShow (LBC.withSharedLib o)
            , opt "dynamic-exe" False prettyShow (LBC.withDynExe o)
            , opt "fully-static-exe" False prettyShow (LBC.withFullyStaticExe o)
            , opt "ghci-lib" False prettyShow (LBC.withGHCiLib o)
            , opt "prof-lib" False prettyShow (LBC.withProfLib o)
            , opt "prof-exe" False prettyShow (LBC.withProfExe o)
            , opt "prof-lib-detail" ProfDetailDefault showProfDetailLevel (LBC.withProfLibDetail o)
            , opt "prof-exe-detail" ProfDetailDefault showProfDetailLevel (LBC.withProfExeDetail o)
            , opt "bytecode-lib" False prettyShow (LBC.withBytecodeLib o)
            , opt "hpc" False prettyShow (LBC.exeCoverage o)
            , opt "optimisation" NormalOptimisation (show . fromEnum) (LBC.withOptimization o)
            , opt "split-objs" False prettyShow (LBC.splitObjs o)
            , opt "split-sections" False prettyShow (LBC.splitSections o)
            , opt "stripped-lib" False prettyShow (LBC.stripLibs o)
            , opt "stripped-exe" True prettyShow (LBC.stripExes o)
            , opt "debug-info" NormalDebugInfo (show . fromEnum) (LBC.withDebugInfo o)
            , opt "extra-lib-dirs" [] unwords inputsExtraLibDirs
            , opt "extra-lib-dirs-static" [] unwords inputsExtraLibDirsStatic
            , opt "extra-framework-dirs" [] unwords inputsExtraFrameworkDirs
            , opt "extra-include-dirs" [] unwords inputsExtraIncludeDirs
            , opt "prog-prefix" Nothing (maybe "" fromPathTemplate) inputsProgPrefix
            , opt "prog-suffix" Nothing (maybe "" fromPathTemplate) inputsProgSuffix
            ]
                -- In the order of the programs' names, the map's.
                ++ [opt (prog ++ "-options") [] unwords args | (prog, args) <- Map.toAscList inputsProgramArgs]
  where
    entry key format value = Just (key ++ ": " ++ format value)
    opt key def format value
        | value == def = Nothing
        | otherwise = entry key format value
