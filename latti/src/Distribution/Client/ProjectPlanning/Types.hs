{-# LANGUAGE DeriveGeneric #-}

-- | Types shared by planning and what reads its plan: what the plan is
-- for, and how a package's phases run.
module Distribution.Client.ProjectPlanning.Types (
    ElaboratedSharedConfig (..),

    -- * Setup script
    SetupScriptStyle (..),
) where

import Distribution.Simple.Compiler (Compiler)
import Distribution.System (Platform)
import GHC.Generics (Generic)

-- | What the plan is for, shared by every node: the compiler and the
-- platform. Both are inputs of every unit hash. Nothing here says where
-- anything is on this machine: the program paths and the package dbs are
-- the 'Latti.ConcretePlan.BuildEnvironment', which is never
-- part of the plan, and the project's build directory is laid out onto the
-- plan by 'Latti.ConcretePlan.concretise'.
data ElaboratedSharedConfig = ElaboratedSharedConfig
    { pkgConfigPlatform :: Platform
    , pkgConfigCompiler :: Compiler -- TODO: [code cleanup] replace with CompilerInfo
    }
    deriving (Eq, Generic, Show)

---------------------------
-- Setup.hs script policy
--

-- | How a package is built: in-library, by the Cabal build code latti
-- carries, for Simple and Configure packages; or through a Setup
-- executable compiled against the package's own @setup-depends@, for
-- Custom and Hooks packages (DESIGN.md §3). A Custom or Hooks package
-- without a @custom-setup@ stanza is rejected after solving
-- ('Distribution.Client.ProjectPlanning.SetupPolicy.checkCustomSetup'), so
-- every Setup executable's dependencies are the package's own.
data SetupScriptStyle
    = SetupCustomExplicitDeps
    | SetupNonCustomInternalLib
    deriving (Eq, Generic, Show)
