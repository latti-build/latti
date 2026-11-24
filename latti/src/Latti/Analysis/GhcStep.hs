-- | The steps of a component's build that run GHC or work on what it
-- wrote, as the analysis decides them: each GHC invocation as what the
-- action adds to the component's options ("Latti.Analysis.Ghc"), each
-- path as a step spells it, relative to the package's sources or
-- absolute. "Latti.Analysis.Compile", "Latti.Analysis.ExtraSources" and
-- "Latti.Analysis.Link" make them; "Latti.Analysis.Component" turns
-- them into 'Latti.Action.Step's, which hold commands (DESIGN.md §8,
-- commands are values).
module Latti.Analysis.GhcStep
  ( GhcStep (..)
  ) where

import Distribution.ModuleName (ModuleName)
import Distribution.Simple.BuildWay (BuildWay)
import Latti.Analysis.Ghc (GhcInvocation)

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
      , compileInvocation :: GhcInvocation
      }
  | -- | Copy a directory tree: the HPC @.mix@ files of a dynamic-too
    -- pair, written once, made available under the other way.
    CopyDirectory
      { copyFrom :: FilePath
      , copyTo :: FilePath
      }
  | -- | @ghc -c@ over one C, C++, assembler or C-- source, or a
    -- non-Haskell main file, in one way.
    CompileExtra
      { extraSource :: FilePath
      , extraWay :: BuildWay
      , extraInvocation :: GhcInvocation
      }
  | -- | The archive of a library's objects in one way, through @ar@.
    Archive
      { archiveTarget :: FilePath
      , archiveObjects :: [FilePath]
      }
  | -- | A library's objects combined into one for GHCi, through
    -- @ld -r@.
    CombineObjects
      { combineTarget :: FilePath
      , combineObjects :: [FilePath]
      }
  | -- | A link through GHC: a shared, static or bytecode library over
    -- the objects, or a program through @ghc --make@ over the inputs of
    -- its compile. The output is the invocation's output file.
    Link
      { linkWay :: BuildWay
      , linkInvocation :: GhcInvocation
      }
