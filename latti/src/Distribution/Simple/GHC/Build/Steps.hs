{-# LANGUAGE DataKinds #-}

-- | The steps of a component's build as Cabal's GHC build code decides
-- them: each GHC invocation as its options record, each path as Cabal
-- names it, relative to the package directory or absolute.
-- "Distribution.Simple.GHC.Build.Modules", @.ExtraSources@ and @.Link@
-- make them; "Latti.Analysis.Component" turns them into
-- 'Latti.Action.Step's, which hold commands (DESIGN.md §8, commands are
-- values). 'GhcOptions' goes no further than that.
module Distribution.Simple.GHC.Build.Steps
  ( GhcStep (..)
  , Candidates (..)
  ) where

import Distribution.ModuleName (ModuleName)
import Distribution.Simple.BuildWay (BuildWay)
import Distribution.Simple.Program.GHC (GhcOptions)
import Distribution.Utils.Path
import Latti.Action (Candidates (..))

data GhcStep
  = -- | One @ghc --make@ over the component's modules and Haskell main
    -- file, in one way or a dynamic-too pair.
    Compile
      { compileWays :: [BuildWay]
      -- ^ One way, or the pair that @-dynamic-too@ builds in one
      -- invocation (static and dynamic, or profiled and profiled
      -- dynamic), the non-dynamic way first.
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
      -- whether it was written.
      , extraOptions :: GhcOptions
      }
  | -- | The archive of a library's objects in one way, through @ar@.
    Archive
      { archiveTarget :: SymbolicPath Pkg File
      , archiveObjects :: [SymbolicPath Pkg File]
      , archiveCandidates :: Maybe (Candidates (SymbolicPath Pkg File))
      }
  | -- | A library's objects combined into one for GHCi, through
    -- @ld -r@.
    CombineObjects
      { combineTarget :: SymbolicPath Pkg File
      , combineObjects :: [SymbolicPath Pkg File]
      , combineCandidates :: Maybe (Candidates (SymbolicPath Pkg File))
      }
  | -- | A link through GHC: a shared, static or bytecode library over
    -- the objects, an executable through @ghc --make@ over the inputs
    -- of its compile, or a foreign library. The output is the options'
    -- output file.
    Link
      { linkWay :: BuildWay
      , linkOptions :: GhcOptions
      , linkCandidates :: Maybe (Candidates (SymbolicPath Pkg File))
      }
  | -- | A foreign library is linked under the name that gives it its
    -- soname and renamed to its target name.
    Rename
      { renameFrom :: SymbolicPath Pkg File
      , renameTo :: SymbolicPath Pkg File
      }
