{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | Running one action (DESIGN.md §8; PLAN.md, action graph step 3). The
-- one place the in-library build spawns a program or writes a file, given
-- the unit's 'LocalBuildInfo' for what the environment holds: the
-- programs, the compiler, the platform, the working directory.
--
-- The executor is sequential: "Distribution.Client.InLibrary" runs a
-- component's actions in the order the analysis listed them. Two
-- decisions that are the executor's are taken here rather than in the
-- actions. A candidate source's compile, and its object among a link's
-- inputs, go by what the component's 'Discover' action wrote, which the
-- action names: the edges a dynamic output adds. And a preprocessed
-- module or an extra source whose output is newer than its source is not
-- redone, which is the rebuilder's, wrapped around the action.
module Latti.Execute (
    execute,
) where

import Latti.Action
import Latti.Invocation (runInvocation)
import Latti.Logger (Logger, logDebug)
import Latti.Process (Stdio)

import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.Simple.GHC.Build.Utils (checkNeedsRecompilation)
import Distribution.Simple.LocalBuildInfo
import Distribution.Simple.Program (ghcProgram, ldProgram, requireProgram)
import qualified Distribution.Simple.Program.Ar as Ar
import Distribution.Simple.Program.GHC (GhcOptions (..), ghcInvocation, runGHCWithResponseFile)
import qualified Distribution.Simple.Program.HcPkg as HcPkg
import qualified Distribution.Simple.Program.Ld as Ld
import Distribution.Simple.Program.Run (getProgramInvocationOutput)
import Distribution.Simple.Register (registerPackage)
import Distribution.Simple.Setup (configCommonFlags)
import Distribution.Simple.Setup.Common (commonSetupTempFileOptions)
import Distribution.Simple.Utils (copyDirectoryRecursive, moreRecentFile, rewriteFileLBS, writeFileAtomic)
import Distribution.Utils.NubList (toNubListR)
import Distribution.Utils.Path

import Control.Monad (filterM, when)
import qualified Data.ByteString.Lazy.Char8 as LBS8
import Data.Char (isSpace)
import Data.Foldable (for_)
import qualified Data.Map as Map
import qualified Data.Set as Set
import System.Directory (copyFile, createDirectoryIfMissing, doesFileExist, renameFile)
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
        Preprocess{ppSource, ppOutput, ppInvocation} -> do
            -- Look for an existing preprocessed source in the dest dir to
            -- see if we really have to re-run the preprocessor.
            stale <- i ppSource `moreRecentFile` i ppOutput
            when stale $ runInvocation logger stdio mbWorkDir ppInvocation
        CopyFile{copyFileFrom, copyFileTo} ->
            copyFile (i copyFileFrom) (i copyFileTo)
        Discover{discoverCandidates, discoverOutput} -> do
            written <- filterM (doesFileExist . i) discoverCandidates
            writeFileAtomic (i discoverOutput) (LBS8.pack (unlines (map getSymbolicPath written)))
        Compile{compileOptions} ->
            runGhc compileOptions
        CopyDirectory{copyFrom, copyTo} ->
            copyDirectoryRecursive logger (i copyFrom) (i copyTo)
        CompileExtra{extraSource, extraCandidate, extraOptions} -> do
            written <- case extraCandidate of
                Nothing -> return True
                Just discovered -> Set.member (getSymbolicPath extraSource) <$> readDiscovered discovered
            when written $ do
                needsRecomp <- checkNeedsRecompilation mbWorkDir extraSource extraOptions
                when needsRecomp $ runGhc extraOptions
        Archive{archiveTarget, archiveObjects, archiveCandidates} -> do
            found <- candidateObjectsWritten archiveCandidates
            Ar.createArLibArchive logger stdio lbi archiveTarget (archiveObjects ++ found)
        CombineObjects{combineTarget, combineObjects, combineCandidates} -> do
            (ldProg, _) <- requireProgram logger ldProgram (withPrograms lbi)
            found <- candidateObjectsWritten combineCandidates
            Ld.combineObjectFiles logger stdio lbi ldProg combineTarget (combineObjects ++ found)
        Link{linkOptions, linkCandidates} -> do
            found <- candidateObjectsWritten linkCandidates
            runGhc linkOptions{ghcOptInputFiles = ghcOptInputFiles linkOptions <> toNubListR found}
        Rename{renameFrom, renameTo} ->
            renameFile (i renameFrom) (i renameTo)
        AbiHash{abiHashOptions, abiHashOutput} -> do
            (ghcProg, _) <- requireProgram logger ghcProgram (withPrograms lbi)
            invocation <- ghcInvocation logger ghcProg (compiler lbi) (hostPlatform lbi) mbWorkDir abiHashOptions
            hash <- getProgramInvocationOutput logger invocation
            writeFileAtomic (i abiHashOutput) (LBS8.pack (takeWhile (not . isSpace) hash))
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

    -- The candidate sources a 'Discover' action found written.
    readDiscovered :: SymbolicPath Pkg File -> IO (Set.Set FilePath)
    readDiscovered discovered = Set.fromList . lines <$> readFile (i discovered)

    candidateObjectsWritten :: Maybe Candidates -> IO [SymbolicPath Pkg File]
    candidateObjectsWritten Nothing = return []
    candidateObjectsWritten (Just Candidates{candidatesDiscovered, candidateObjects}) = do
        written <- readDiscovered candidatesDiscovered
        return [object | (source, object) <- candidateObjects, getSymbolicPath source `Set.member` written]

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
