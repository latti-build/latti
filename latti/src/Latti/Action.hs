{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The actions of a component's build, as data (DESIGN.md §8,
-- 2026-10-14). "Latti.Analysis.Component" yields a component's actions in
-- the order the in-library build runs them, and "Latti.Execute" runs one.
--
-- An action holds its invocation as data. A GHC action keeps its
-- 'GhcOptions', from which the command line is rendered when it runs or
-- is exported; a preprocessor keeps an 'Invocation'; the others name the
-- program by what it does and hold its inputs. Nothing in an action is a
-- closure, so a component's list can be printed and compared without
-- being run. Its key is the component, the kind, the way, and the source
-- file for the per-file kinds.
--
-- The one thing not known until the build runs is whether @c2hs@ wrote a
-- C file beside a module. Its compile action exists from the start, a
-- candidate, and the component's 'Discover' action, run after the
-- preprocessing, writes which candidates were written; the actions that
-- would read a candidate's object name that file and read it (§8:
-- dynamic outputs add edges, never nodes). @hsc2hs@ needs none of this:
-- it writes its C file exactly when the source has a @#def@, which the
-- inventory reads off the source (2026-10-15).
module Latti.Action (
    Action (..),
    Step (..),
    Candidates (..),
    Invocation (..),
    actionName,
    autogenFileName,
    actionInputs,
    actionOutputs,
) where

import Latti.Invocation (Invocation (..))

import Distribution.InstalledPackageInfo (InstalledPackageInfo)
import qualified Distribution.InstalledPackageInfo as IPI
import Distribution.ModuleName (ModuleName)
import qualified Distribution.ModuleName as ModuleName
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Build (AutogenFile (..), AutogenFileContents)
import Distribution.Simple.BuildWay (BuildWay (..), buildWayInterfaceExtension, buildWayObjectExtension)
import Distribution.Simple.Flag (flagToList, fromFlagOrDefault, pattern Flag)
import Distribution.Simple.GHC.Build.Utils (objectFilePath)
import Distribution.Simple.PreProcess.Types (Preprocessor (..), Suffix (..))
import Distribution.Simple.Program.GHC (GhcOptions (..))
import Distribution.Types.ComponentName (ComponentName, showComponentName)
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

-- | The candidate objects an action may read: those of the C sources
-- @c2hs@ may have written, and the 'Discover' output that says which it
-- did.
data Candidates = Candidates
    { candidatesDiscovered :: SymbolicPath Pkg File
    , candidateObjects :: [(SymbolicPath Pkg File, SymbolicPath Pkg File)]
    -- ^ Each candidate source and its object.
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
    | -- | Run one preprocessor over one source, writing the module into
      -- the component's build directory.
      Preprocess
        { ppPreprocessor :: Preprocessor
        , ppSource :: SymbolicPath Pkg File
        , ppOutput :: SymbolicPath Pkg File
        , ppExtraOutputs :: [SymbolicPath Pkg File]
        -- ^ What else it is known to write: @hsc2hs@'s C file and header
        -- when the source has a @#def@.
        , ppInvocation :: Invocation
        }
    | -- | Copy one file: a module's @.hs-boot@ beside its preprocessed
      -- module, where GHC wants it.
      CopyFile
        { copyFileFrom :: SymbolicPath Pkg File
        , copyFileTo :: SymbolicPath Pkg File
        }
    | -- | After the preprocessing: which of the candidate C sources were
      -- written. Writes their paths, one per line, for the actions that
      -- name the file.
      Discover
        { discoverCandidates :: [SymbolicPath Pkg File]
        , discoverOutput :: SymbolicPath Pkg File
        }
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
        , extraCandidate :: Maybe (SymbolicPath Pkg File)
        -- ^ For a candidate source, the 'Discover' output that says
        -- whether it was written; the action runs only if it was.
        , extraOptions :: GhcOptions
        }
    | -- | The archive of a library's objects in one way, through @ar@.
      Archive
        { archiveTarget :: SymbolicPath Pkg File
        , archiveObjects :: [SymbolicPath Pkg File]
        , archiveCandidates :: Maybe Candidates
        }
    | -- | A library's objects combined into one for GHCi, through
      -- @ld -r@.
      CombineObjects
        { combineTarget :: SymbolicPath Pkg File
        , combineObjects :: [SymbolicPath Pkg File]
        , combineCandidates :: Maybe Candidates
        }
    | -- | A link through GHC: a shared, static or bytecode library over
      -- the objects, an executable through @ghc --make@ over the inputs
      -- of its compile, or a foreign library. The output is the options'
      -- output file.
      Link
        { linkWay :: BuildWay
        , linkOptions :: GhcOptions
        , linkCandidates :: Maybe Candidates
        }
    | -- | A foreign library is linked under the name that gives it its
      -- soname and renamed to its target name.
      Rename
        { renameFrom :: SymbolicPath Pkg File
        , renameTo :: SymbolicPath Pkg File
        }
    | -- | @ghc --abi-hash@ over a library's exposed modules, reading its
      -- interfaces; writes the hash into a file the registration reads.
      -- Store units only.
      AbiHash
        { abiHashOptions :: GhcOptions
        , abiHashOutput :: SymbolicPath Pkg File
        }
    | -- | A per-package build registers each library into the package's
      -- internal db, so that the components after it see it.
      RegisterInplace InstalledPackageInfo

-- | One line naming the action, for the debug log.
actionName :: Action -> String
actionName Action{actionComponent, actionStep} =
    showComponentName actionComponent ++ ": " ++ case actionStep of
        Autogen{autogenFiles} -> "autogen " ++ unwords (map autogenFileName (Map.keys autogenFiles))
        Preprocess{ppPreprocessor, ppSource} -> "preprocess " ++ getSymbolicPath ppSource ++ " with " ++ preprocessorName ppPreprocessor
        CopyFile{copyFileFrom, copyFileTo} -> "copy " ++ getSymbolicPath copyFileFrom ++ " to " ++ getSymbolicPath copyFileTo
        Discover{discoverOutput} -> "discover the C sources written by preprocessing, into " ++ getSymbolicPath discoverOutput
        Compile{compileWays} -> "compile " ++ intercalate "+" (map way compileWays)
        CopyDirectory{copyFrom, copyTo} -> "copy " ++ getSymbolicPath copyFrom ++ " to " ++ getSymbolicPath copyTo
        CompileExtra{extraSource, extraWay, extraCandidate} ->
            "compile " ++ way extraWay ++ " " ++ getSymbolicPath extraSource ++ maybe "" (const " (if it was written)") extraCandidate
        Archive{archiveTarget} -> "archive " ++ getSymbolicPath archiveTarget
        CombineObjects{combineTarget} -> "combine objects into " ++ getSymbolicPath combineTarget
        Link{linkWay, linkOptions} ->
            "link " ++ way linkWay ++ " " ++ concatMap getSymbolicPath (flagToList (ghcOptOutputFile linkOptions))
        Rename{renameFrom, renameTo} -> "rename " ++ getSymbolicPath renameFrom ++ " to " ++ getSymbolicPath renameTo
        AbiHash{abiHashOutput} -> "abi hash into " ++ getSymbolicPath abiHashOutput
        RegisterInplace ipi -> "register inplace " ++ prettyShow (IPI.installedUnitId ipi)
  where
    way StaticWay = "static"
    way DynWay = "dynamic"
    way ProfWay = "profiled"
    way ProfDynWay = "profiled dynamic"
    preprocessorName Hsc2hs = "hsc2hs"
    preprocessorName C2hs = "c2hs"
    preprocessorName Alex = "alex"
    preprocessorName Happy = "happy"
    preprocessorName Cpphs = "cpp"

-- | The files an action reads, as far as its data says: a @--make@ finds
-- its sources itself, and a candidate's object counts when its source
-- was written. Relative to the package directory unless absolute.
actionInputs :: Step -> [FilePath]
actionInputs step = case step of
    Autogen{} -> []
    Preprocess{ppSource} -> [getSymbolicPath ppSource]
    CopyFile{copyFileFrom} -> [getSymbolicPath copyFileFrom]
    Discover{discoverCandidates} -> map getSymbolicPath discoverCandidates
    Compile{compileOptions} -> ghcInputs compileOptions
    CopyDirectory{copyFrom} -> [getSymbolicPath copyFrom]
    CompileExtra{extraSource, extraCandidate} -> getSymbolicPath extraSource : maybe [] (pure . getSymbolicPath) extraCandidate
    Archive{archiveObjects, archiveCandidates} -> map getSymbolicPath archiveObjects ++ candidates archiveCandidates
    CombineObjects{combineObjects, combineCandidates} -> map getSymbolicPath combineObjects ++ candidates combineCandidates
    Link{linkOptions, linkCandidates} -> ghcInputs linkOptions ++ candidates linkCandidates
    Rename{renameFrom} -> [getSymbolicPath renameFrom]
    AbiHash{} -> []
    RegisterInplace _ -> []
  where
    ghcInputs opts = map getSymbolicPath (fromNubListR (ghcOptInputFiles opts))
    candidates Nothing = []
    candidates (Just Candidates{candidatesDiscovered, candidateObjects}) =
        getSymbolicPath candidatesDiscovered : map (getSymbolicPath . snd) candidateObjects

-- | The files an action writes. A compile's are its modules' objects and
-- interfaces per way; the stub headers and the HPC files it may also
-- write are not listed. The register writes into the internal package
-- db and names no file.
actionOutputs :: Step -> [FilePath]
actionOutputs step = case step of
    Autogen{autogenDir, autogenFiles} ->
        [getSymbolicPath autogenDir </> autogenFileName file | file <- Map.keys autogenFiles]
    Preprocess{ppOutput, ppExtraOutputs} -> map getSymbolicPath (ppOutput : ppExtraOutputs)
    CopyFile{copyFileTo} -> [getSymbolicPath copyFileTo]
    Discover{discoverOutput} -> [getSymbolicPath discoverOutput]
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
    AbiHash{abiHashOutput} -> [getSymbolicPath abiHashOutput]
    RegisterInplace _ -> []

autogenFileName :: AutogenFile -> FilePath
autogenFileName (AutogenModule modName (Suffix ext)) = ModuleName.toFilePath modName <.> ext
autogenFileName (AutogenFile fileName) = fromShortText fileName
