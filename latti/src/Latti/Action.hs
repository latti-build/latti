{-# LANGUAGE DeriveFunctor #-}
{-# LANGUAGE NamedFieldPuns #-}

-- | The actions of a component's build, as data (DESIGN.md §8,
-- 2026-10-14). "Latti.Analysis.Component" yields a component's actions,
-- in the order the export makes their nodes.
--
-- An action holds its command as a value (§8, commands are values,
-- 2026-10-26): a GHC action its arguments, with each path a piece
-- ("Latti.Cmd"), and what the command line does not say, its outputs
-- and what it discovers, as fields; a preprocessor keeps an
-- 'Invocation'; the others name the program by what it does and hold its
-- inputs. Nothing in an action is a closure or an options record, so a
-- component's list can be printed and compared without being run. The
-- path type is a parameter, as for the action graph.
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
    Dumps (..),
    Invocation (..),
    actionName,
    autogenFileName,
    actionOutputs,
) where

import Latti.Cmd (Arg)
import Latti.Invocation (Invocation (..))

import Distribution.ModuleName (ModuleName)
import qualified Distribution.ModuleName as ModuleName
import Distribution.Simple.Build (AutogenFile (..), AutogenFileContents)
import Distribution.Simple.BuildWay (BuildWay (..))
import Distribution.Simple.PreProcess.Types (Preprocessor (..), Suffix (..))
import Distribution.Types.ComponentName (ComponentName, showComponentName)
import Distribution.Utils.ShortText (fromShortText)

import Data.List (intercalate)
import Data.Maybe (maybeToList)
import System.FilePath ((<.>))

-- | One action of a component's build.
data Action p = Action
    { actionComponent :: ComponentName
    , actionStep :: Step p
    }
    deriving (Functor)

-- | The candidate objects an action may read: those of the C sources
-- @c2hs@ may have written, and the 'Discover' output that says which it
-- did.
data Candidates p = Candidates
    { candidatesDiscovered :: p
    , candidateObjects :: [(p, p)]
    -- ^ Each candidate source and its object.
    }
    deriving (Functor)

-- | Where a workspace compile dumps its interfaces, whose usages name
-- what Template Haskell read, and the module graph's makefile they are
-- read against (DESIGN.md §11, 2026-10-22).
data Dumps p = Dumps
    { dumpMakefile :: p
    , dumpDirectory :: p
    }
    deriving (Functor)

-- | What an action does. The vocabulary of DESIGN.md §8, per component;
-- the per-unit kinds are the unit record's ("Latti.Analysis").
data Step p
    = -- | The module graph of a workspace component, from the dependency
      -- plugin or @ghc -M@ (DESIGN.md §11, 2026-10-22): the makefile (and
      -- the plugin's JSON), and the dyndep file that gives every compile
      -- of the component its modules' sources and CPP includes.
      Depend
        { dependCommand :: [Arg p]
        , dependReads :: [p]
        -- ^ What loading the plugin reads, besides the command's inputs.
        , dependMakefile :: p
        , dependJson :: Maybe p
        -- ^ The plugin's JSON; none for @ghc -M@.
        , dependDyndep :: p
        , dependDepfile :: p
        -- ^ What writing the dyndep file read: the makefile.
        , dependTargets :: [p]
        -- ^ The compiles the dyndep file is for, by their first output.
        }
    | -- | Write the generated modules and the macros header into the
      -- component's autogen directory: a pure function of the plan.
      Autogen
        { autogenFiles :: [(AutogenFile, p, AutogenFileContents)]
        -- ^ Each file, where it goes, and what it holds.
        }
    | -- | Run one preprocessor over one source, writing the module into
      -- the component's build directory.
      Preprocess
        { ppPreprocessor :: Preprocessor
        , ppSource :: p
        , ppOutput :: p
        , ppExtraOutputs :: [p]
        -- ^ What else it is known to write: @hsc2hs@'s C file and header
        -- when the source has a @#def@.
        , ppInvocation :: Invocation
        }
    | -- | Copy one file: a module's @.hs-boot@ beside its preprocessed
      -- module, where GHC wants it.
      CopyFile
        { copyFileFrom :: p
        , copyFileTo :: p
        }
    | -- | After the preprocessing: which of the candidate C sources were
      -- written. Writes their paths, one per line, for the actions that
      -- name the file.
      Discover
        { discoverCandidates :: [p]
        , discoverOutput :: p
        }
    | -- | One @ghc --make@ over the component's modules and Haskell main
      -- file, in one way or a dynamic-too pair.
      Compile
        { compileWays :: [BuildWay]
        -- ^ One way, or the static and dynamic pair that @-dynamic-too@
        -- builds in one invocation, static first.
        , compileModules :: [ModuleName]
        , compileCommand :: [Arg p]
        , compileOutputs :: [p]
        -- ^ The modules' objects and interfaces per way, or the
        -- interfaces alone for an indefinite component, which is compiled
        -- without code; the stub headers and the HPC files it may also
        -- write are not listed.
        , compileDumps :: Maybe (Dumps p)
        }
    | -- | Copy a directory tree: the HPC @.mix@ files of a dynamic-too
      -- pair, written once, made available under the other way.
      CopyDirectory
        { copyFrom :: p
        , copyTo :: p
        }
    | -- | @ghc -c@ over one C, C++, JavaScript, assembler or C-- source,
      -- or a non-Haskell main file, in one way.
      CompileExtra
        { extraSource :: p
        , extraWay :: BuildWay
        , extraCandidate :: Maybe p
        -- ^ For a candidate source, the 'Discover' output that says
        -- whether it was written; the action runs only if it was.
        , extraCommand :: [Arg p]
        , extraObject :: p
        , extraDepfile :: Maybe p
        -- ^ The C compiler's dependency file, which a workspace C or C++
        -- source's compile writes beside its object.
        , extraReadsTree :: Bool
        -- ^ It reads what it reads of the source tree, with nothing to
        -- say what: a workspace source of another language.
        }
    | -- | The archive of a library's objects in one way, through @ar@.
      Archive
        { archiveTarget :: p
        , archiveObjects :: [p]
        , archiveCandidates :: Maybe (Candidates p)
        , archiveStrip :: Bool
        -- ^ Strip the archive once it is written: stripping libraries is
        -- on.
        }
    | -- | A library's objects combined into one for GHCi, through
      -- @ld -r@.
      CombineObjects
        { combineTarget :: p
        , combineObjects :: [p]
        , combineCandidates :: Maybe (Candidates p)
        }
    | -- | A link through GHC: a shared, static or bytecode library over
      -- the objects, an executable through @ghc --make@ over the inputs
      -- of its compile, or a foreign library.
      Link
        { linkWay :: BuildWay
        , linkCommand :: [Arg p]
        , linkInputs :: [p]
        -- ^ The files it names: the objects, or the main module's source.
        , linkOutput :: p
        , linkReadsTree :: Bool
        -- ^ It reads a library in a directory of the package that
        -- nothing names.
        , linkCandidates :: Maybe (Candidates p)
        , linkStrip :: Bool
        -- ^ Strip the output once it is linked: an executable, with
        -- stripping executables on.
        }
    | -- | A foreign library is linked under the name that gives it its
      -- soname and renamed to its target name.
      Rename
        { renameFrom :: p
        , renameTo :: p
        }
    deriving (Functor)

-- | One line naming the action, for the debug log.
actionName :: Action FilePath -> String
actionName Action{actionComponent, actionStep} =
    showComponentName actionComponent ++ ": " ++ case actionStep of
        Depend{dependJson} -> maybe "ghc -M" (const "module graph") dependJson
        Autogen{autogenFiles} -> "autogen " ++ unwords [autogenFileName file | (file, _, _) <- autogenFiles]
        Preprocess{ppPreprocessor, ppSource} -> "preprocess " ++ ppSource ++ " with " ++ preprocessorName ppPreprocessor
        CopyFile{copyFileFrom, copyFileTo} -> "copy " ++ copyFileFrom ++ " to " ++ copyFileTo
        Discover{discoverOutput} -> "discover the C sources written by preprocessing, into " ++ discoverOutput
        Compile{compileWays} -> "compile " ++ intercalate "+" (map way compileWays)
        CopyDirectory{copyFrom, copyTo} -> "copy " ++ copyFrom ++ " to " ++ copyTo
        CompileExtra{extraSource, extraWay, extraCandidate} ->
            "compile " ++ way extraWay ++ " " ++ extraSource ++ maybe "" (const " (if it was written)") extraCandidate
        Archive{archiveTarget} -> "archive " ++ archiveTarget
        CombineObjects{combineTarget} -> "combine objects into " ++ combineTarget
        Link{linkWay, linkOutput} -> "link " ++ way linkWay ++ " " ++ linkOutput
        Rename{renameFrom, renameTo} -> "rename " ++ renameFrom ++ " to " ++ renameTo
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

-- | The files an action writes, the explicit ones first: a discovery's
-- dyndep file, then its makefile and JSON.
actionOutputs :: Step p -> [p]
actionOutputs step = case step of
    Depend{dependDyndep, dependMakefile, dependJson} -> dependDyndep : dependMakefile : maybeToList dependJson
    Autogen{autogenFiles} -> [path | (_, path, _) <- autogenFiles]
    Preprocess{ppOutput, ppExtraOutputs} -> ppOutput : ppExtraOutputs
    CopyFile{copyFileTo} -> [copyFileTo]
    Discover{discoverOutput} -> [discoverOutput]
    Compile{compileOutputs} -> compileOutputs
    CopyDirectory{copyTo} -> [copyTo]
    CompileExtra{extraObject} -> [extraObject]
    Archive{archiveTarget} -> [archiveTarget]
    CombineObjects{combineTarget} -> [combineTarget]
    Link{linkOutput} -> [linkOutput]
    Rename{renameTo} -> [renameTo]

autogenFileName :: AutogenFile -> FilePath
autogenFileName (AutogenModule modName (Suffix ext)) = ModuleName.toFilePath modName <.> ext
autogenFileName (AutogenFile fileName) = fromShortText fileName
