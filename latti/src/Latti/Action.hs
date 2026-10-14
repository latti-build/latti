{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The actions of a component's build, as data (DESIGN.md §8,
-- 2026-10-14). "Latti.Analysis.Component" yields a component's actions in
-- the order the in-library build runs them, and "Latti.Execute" runs one.
--
-- An action holds its invocation as data. A GHC action keeps its
-- 'GhcOptions', from which the command line is rendered when it runs or
-- is exported; the others name the program by what it does and hold its
-- inputs. Nothing in an action is a closure, so a component's list can be
-- printed and compared without being run. Its key is the component, the
-- kind, the way, and the source file for the per-file kinds.
--
-- Two kinds are not yet what §8 names, and step 4 of the plan makes them
-- so. 'Preprocess' is one opaque action per component, running Cabal's
-- preprocessor driver; splitting it per source needs the suffix lookup
-- as a plan field. And the C source that @hsc2hs@ or @c2hs@ may write
-- for a module is a 'CompileExtra' marked a candidate: its action exists
-- from the start, and whether it has anything to compile is found after
-- preprocessing, by the executor today, by a discovery node's edges
-- later. The link actions list a candidate's object apart from the
-- objects they always have, for the same reason.
module Latti.Action (
    Action (..),
    Step (..),
    actionName,
    autogenFileName,
    actionInputs,
    actionOutputs,
) where

import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.ModuleName (ModuleName)
import qualified Distribution.ModuleName as ModuleName
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Build (AutogenFile (..), AutogenFileContents)
import Distribution.Simple.BuildWay (BuildWay (..), buildWayInterfaceExtension, buildWayObjectExtension)
import Distribution.Simple.Flag (flagToList, fromFlagOrDefault, pattern Flag)
import Distribution.Simple.GHC.Build.Utils (objectFilePath)
import Distribution.Simple.PreProcess.Types (Suffix (..))
import Distribution.Simple.Program.GHC (GhcOptions (..))
import Distribution.Types.ComponentName (ComponentName, showComponentName)
import Distribution.Types.TargetInfo (TargetInfo)
import Distribution.Utils.NubList (fromNubListR)
import Distribution.Utils.Path
import Distribution.Utils.ShortText (fromShortText)

import Data.List (intercalate)
import Data.Map (Map)
import qualified Data.Map as Map

-- | One action of a component's build.
data Action = Action
    { actionComponent :: ComponentName
    , actionStep :: Step
    }

-- | What an action does. The vocabulary of DESIGN.md §8, per component;
-- the per-unit kinds are the unit record's ("Latti.Analysis").
data Step
    = -- | Write the generated modules and the macros header into the
      -- component's autogen directory: a pure function of the plan.
      Autogen
        { autogenDir :: SymbolicPath Pkg (Dir Source)
        , autogenFiles :: Map AutogenFile AutogenFileContents
        }
    | -- | Run the preprocessors over the component's sources. Opaque: one
      -- per component, through Cabal's driver, until step 4 of the plan.
      Preprocess TargetInfo
    | -- | One @ghc --make@ over the component's modules and Haskell main
      -- file, in one way or a dynamic-too pair.
      Compile
        { compileWays :: [BuildWay]
        -- ^ One way, or the static and dynamic pair that @-dynamic-too@
        -- builds in one invocation, static first.
        , compileModules :: [ModuleName]
        -- ^ The modules, the main module among them when the main file
        -- is Haskell: what the invocation writes objects for.
        , compileOptions :: GhcOptions
        }
    | -- | Copy a directory tree: the HPC @.mix@ files of a dynamic-too
      -- pair, written once, made available under the other way.
      CopyDirectory
        { copyFrom :: SymbolicPath Pkg (Dir Mix)
        , copyTo :: SymbolicPath Pkg (Dir Mix)
        }
    | -- | @ghc -c@ over one C, C++, JavaScript, assembler or C-- source,
      -- or a non-Haskell main file, in one way.
      CompileExtra
        { extraSource :: SymbolicPath Pkg File
        , extraWay :: BuildWay
        , extraCandidate :: Bool
        -- ^ The source may not exist: it is what @hsc2hs@ or @c2hs@
        -- writes beside a preprocessed module, when the module has C
        -- in it. The action runs only if it does.
        , extraOptions :: GhcOptions
        }
    | -- | The archive of a library's objects in one way, through @ar@.
      Archive
        { archiveTarget :: SymbolicPath Pkg File
        , archiveObjects :: [SymbolicPath Pkg File]
        , archiveCandidates :: [SymbolicPath Pkg File]
        -- ^ The objects of candidate sources, members if they exist.
        }
    | -- | A library's objects combined into one for GHCi, through
      -- @ld -r@.
      CombineObjects
        { combineTarget :: SymbolicPath Pkg File
        , combineObjects :: [SymbolicPath Pkg File]
        , combineCandidates :: [SymbolicPath Pkg File]
        }
    | -- | A link through GHC: a shared, static or bytecode library over
      -- the objects, an executable through @ghc --make@ over the inputs
      -- of its compile, or a foreign library. The output is the options'
      -- output file.
      Link
        { linkWay :: BuildWay
        , linkOptions :: GhcOptions
        , linkCandidates :: [SymbolicPath Pkg File]
        -- ^ The objects of candidate sources, inputs if they exist.
        }
    | -- | A foreign library is linked under the name that gives it its
      -- soname and renamed to its target name.
      Rename
        { renameFrom :: SymbolicPath Pkg File
        , renameTo :: SymbolicPath Pkg File
        }
    | -- | A per-package build registers each library into the package's
      -- internal db, so that the components after it see it.
      RegisterInplace InstalledPackageInfo

-- | One line naming the action, for the debug log.
actionName :: Action -> String
actionName Action{actionComponent, actionStep} =
    showComponentName actionComponent ++ ": " ++ case actionStep of
        Autogen{autogenFiles} -> "autogen " ++ unwords (map autogenFileName (Map.keys autogenFiles))
        Preprocess _ -> "preprocess"
        Compile{compileWays} -> "compile " ++ intercalate "+" (map way compileWays)
        CopyDirectory{copyFrom, copyTo} -> "copy " ++ getSymbolicPath copyFrom ++ " to " ++ getSymbolicPath copyTo
        CompileExtra{extraSource, extraWay, extraCandidate} ->
            "compile " ++ way extraWay ++ " " ++ getSymbolicPath extraSource ++ (if extraCandidate then " (if it exists)" else "")
        Archive{archiveTarget} -> "archive " ++ getSymbolicPath archiveTarget
        CombineObjects{combineTarget} -> "combine objects into " ++ getSymbolicPath combineTarget
        Link{linkWay, linkOptions} ->
            "link " ++ way linkWay ++ " " ++ concatMap getSymbolicPath (flagToList (ghcOptOutputFile linkOptions))
        Rename{renameFrom, renameTo} -> "rename " ++ getSymbolicPath renameFrom ++ " to " ++ getSymbolicPath renameTo
        RegisterInplace ipi -> "register inplace " ++ prettyShow (IPI.installedUnitId ipi)
  where
    way StaticWay = "static"
    way DynWay = "dynamic"
    way ProfWay = "profiled"
    way ProfDynWay = "profiled dynamic"

-- | The files an action reads, as far as its data says: a @--make@ finds
-- its sources itself, and the opaque 'Preprocess' reads the source
-- directories. Relative to the package directory unless absolute.
actionInputs :: Step -> [FilePath]
actionInputs step = case step of
    Autogen{} -> []
    Preprocess _ -> []
    Compile{compileOptions} -> ghcInputs compileOptions
    CopyDirectory{copyFrom} -> [getSymbolicPath copyFrom]
    CompileExtra{extraSource} -> [getSymbolicPath extraSource]
    Archive{archiveObjects, archiveCandidates} -> map getSymbolicPath (archiveObjects ++ archiveCandidates)
    CombineObjects{combineObjects, combineCandidates} -> map getSymbolicPath (combineObjects ++ combineCandidates)
    Link{linkOptions, linkCandidates} -> ghcInputs linkOptions ++ map getSymbolicPath linkCandidates
    Rename{renameFrom} -> [getSymbolicPath renameFrom]
    RegisterInplace _ -> []
  where
    ghcInputs opts = map getSymbolicPath (fromNubListR (ghcOptInputFiles opts))

-- | The files an action writes. A compile's are its modules' objects and
-- interfaces per way; the stub headers and the HPC files it may also
-- write are not listed. The opaque 'Preprocess' writes into the build
-- directory, and the register writes into the internal package db;
-- neither names its files.
actionOutputs :: Step -> [FilePath]
actionOutputs step = case step of
    Autogen{autogenDir, autogenFiles} ->
        [getSymbolicPath autogenDir </> autogenFileName file | file <- Map.keys autogenFiles]
    Preprocess _ -> []
    Compile{compileWays, compileModules, compileOptions} ->
        [ getSymbolicPath (odir </> makeRelativePathEx (ModuleName.toFilePath m <.> ext))
        | Flag odir <- [ghcOptObjDir compileOptions]
        , way <- compileWays
        , ext <- [buildWayObjectExtension "o" way, buildWayInterfaceExtension way]
        , m <- compileModules
        ]
    CopyDirectory{copyTo} -> [getSymbolicPath copyTo]
    CompileExtra{extraSource, extraOptions} ->
        [ getSymbolicPath (objectFilePath odir (fromFlagOrDefault "o" (ghcOptObjSuffix extraOptions)) extraSource)
        | Flag odir <- [ghcOptObjDir extraOptions]
        ]
    Archive{archiveTarget} -> [getSymbolicPath archiveTarget]
    CombineObjects{combineTarget} -> [getSymbolicPath combineTarget]
    Link{linkOptions} -> map getSymbolicPath (flagToList (ghcOptOutputFile linkOptions))
    Rename{renameTo} -> [getSymbolicPath renameTo]
    RegisterInplace _ -> []

autogenFileName :: AutogenFile -> FilePath
autogenFileName (AutogenModule modName (Suffix ext)) = ModuleName.toFilePath modName <.> ext
autogenFileName (AutogenFile fileName) = fromShortText fileName
