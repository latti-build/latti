{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | Running one action (DESIGN.md §8; PLAN.md, action graph step 3). The
-- one place the in-library build spawns a program or writes a file, given
-- the unit's 'LocalBuildInfo' for what the environment holds: the
-- programs, the compiler, the platform, the working directory.
--
-- The executor is sequential: "Distribution.Client.InLibrary" runs a
-- component's actions in the order the analysis listed them. Two
-- decisions that will be the executor's for good are taken here rather
-- than in the actions: a candidate source that was not written is
-- skipped, and so is its object among a link's inputs (the discovery of
-- §8, by existence, until step 4 writes it as edges); and an extra
-- source whose object is newer than it is not recompiled, which is the
-- rebuilder's, wrapped around the action.
module Latti.Execute (
    execute,
) where

import Latti.Action
import Latti.Logger (Logger, logDebug)
import Latti.Process (Stdio)

import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.Simple.GHC.Build.Utils (checkNeedsRecompilation)
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.PreProcess (knownSuffixHandlers, preprocessComponent)
import Distribution.Simple.Program (ghcProgram, ldProgram, requireProgram)
import qualified Distribution.Simple.Program.Ar as Ar
import Distribution.Simple.Program.GHC (GhcOptions (..), runGHCWithResponseFile)
import qualified Distribution.Simple.Program.HcPkg as HcPkg
import qualified Distribution.Simple.Program.Ld as Ld
import Distribution.Simple.Register (registerPackage)
import Distribution.Simple.Setup (configCommonFlags)
import Distribution.Simple.Setup.Common (commonSetupTempFileOptions)
import Distribution.Simple.Utils (copyDirectoryRecursive, rewriteFileLBS)
import Distribution.Types.TargetInfo (TargetInfo (..))
import Distribution.Utils.NubList (toNubListR)
import Distribution.Utils.Path

import Control.Monad (filterM, when)
import Data.Foldable (for_)
import qualified Data.Map as Map
import System.Directory (createDirectoryIfMissing, doesFileExist, renameFile)
import System.FilePath (takeDirectory)

-- | Run one action. The directories of its outputs are created first.
execute :: Logger -> Stdio -> LocalBuildInfo -> Action -> IO ()
execute logger stdio lbi action@Action{actionStep = step} = do
    logDebug logger (actionName action)
    for_ (actionOutputs step) $ \out ->
        createDirectoryIfMissing True (takeDirectory (interpretSymbolicPath mbWorkDir (makeSymbolicPath out :: SymbolicPath Pkg File)))
    case step of
        Autogen{autogenDir, autogenFiles} ->
            for_ (Map.assocs autogenFiles) $ \(file, contents) ->
                rewriteFileLBS (i autogenDir </> autogenFileName file) contents
        Preprocess TargetInfo{targetCLBI, targetComponent} ->
            preprocessComponent (localPkgDescr lbi) targetComponent lbi targetCLBI False logger stdio knownSuffixHandlers
        Compile{compileOptions} ->
            runGhc compileOptions
        CopyDirectory{copyFrom, copyTo} ->
            copyDirectoryRecursive logger (i copyFrom) (i copyTo)
        CompileExtra{extraSource, extraCandidate, extraOptions} -> do
            written <- if extraCandidate then doesFileExist (i extraSource) else return True
            when written $ do
                needsRecomp <- checkNeedsRecompilation mbWorkDir extraSource extraOptions
                when needsRecomp $ runGhc extraOptions
        Archive{archiveTarget, archiveObjects, archiveCandidates} -> do
            found <- existing archiveCandidates
            Ar.createArLibArchive logger stdio lbi archiveTarget (archiveObjects ++ found)
        CombineObjects{combineTarget, combineObjects, combineCandidates} -> do
            (ldProg, _) <- requireProgram logger ldProgram (withPrograms lbi)
            found <- existing combineCandidates
            Ld.combineObjectFiles logger stdio lbi ldProg combineTarget (combineObjects ++ found)
        Link{linkOptions, linkCandidates} -> do
            found <- existing linkCandidates
            runGhc linkOptions{ghcOptInputFiles = ghcOptInputFiles linkOptions <> toNubListR found}
        Rename{renameFrom, renameTo} ->
            renameFile (i renameFrom) (i renameTo)
        RegisterInplace ipi -> do
            logDebug logger $ "Registering inplace:\n" ++ IPI.showInstalledPackageInfo ipi
            registerPackage
                logger
                stdio
                (compiler lbi)
                (withPrograms lbi)
                mbWorkDir
                (withPackageDB lbi)
                ipi
                HcPkg.defaultRegisterOptions{HcPkg.registerMultiInstance = True}
  where
    mbWorkDir = mbWorkDirLBI lbi
    i :: SymbolicPath Pkg to -> FilePath
    i = interpretSymbolicPathLBI lbi

    existing = filterM (doesFileExist . i)

    runGhc opts = do
        (ghcProg, _) <- requireProgram logger ghcProgram (withPrograms lbi)
        runGHCWithResponseFile
            "ghc.rsp"
            Nothing
            (commonSetupTempFileOptions (configCommonFlags (configFlags lbi)))
            logger
            stdio
            ghcProg
            (compiler lbi)
            (hostPlatform lbi)
            mbWorkDir
            opts
