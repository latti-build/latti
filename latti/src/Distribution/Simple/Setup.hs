{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RankNTypes #-}

-- |
-- Module      :  Distribution.Simple.Setup
-- Copyright   :  Isaac Jones 2003-2004
--                Duncan Coutts 2007
-- License     :  BSD3
--
-- Portability :  portable
--
-- This module defines the command line interface for all the Cabal
-- commands. For each command (like @configure@, @build@ etc) it defines a type
-- that holds all the flags, the default set of flags and a 'CommandUI' that
-- maps command line flags to and from the corresponding flags type.
--
-- All the flags types are instances of 'Monoid', see
-- <http://www.haskell.org/pipermail/cabal-devel/2007-December/001509.html>
-- for an explanation.
--
-- The types defined here get used in the front end and especially in
-- @cabal-install@ which has to do quite a bit of manipulating sets of command
-- line flags.
--
-- This is actually relatively nice, it works quite well. The main change it
-- needs is to unify it with the code for managing sets of fields that can be
-- read and written from files. This would allow us to save configure flags in
-- config files.
module Distribution.Simple.Setup
  ( GlobalFlags (..)
  , defaultGlobalFlags
  , globalCommand
  , CommonSetupFlags (..)
  , defaultCommonSetupFlags
  , ConfigFlags (..)
  , emptyConfigFlags
  , defaultConfigFlags
  , configureCommand
  , readPackageDb
  , readPackageDbList
  , showPackageDb
  , showPackageDbList
  , HaddockTarget (..)
  , BuildFlags (..)
  , defaultBuildFlags
  , buildCommand
  , DumpBuildInfo (..)
  , RegisterFlags (..)
  , defaultRegisterFlags
  , registerCommand
  , TestFlags (..)
  , defaultTestFlags
  , testCommand
  , TestShowDetails (..)
  , CopyDest (..)
  , configureArgs
  , configureOptions
  , configureCCompiler
  , buildOptions
  , installDirsOptions
  , testOptions'
  , programDbOptions
  , programDbPaths'
  , programFlagsDescription
  , splitArgs
  , defaultDistPref
  , optionDistPref
  , Flag
  , pattern Flag
  , pattern NoFlag
  , toFlag
  , fromFlag
  , fromFlagOrDefault
  , flagToMaybe
  , flagToList
  , maybeToFlag
  , boolOpt
  , boolOpt'
  , trueArg
  , optionVerbosity
  ) where


import Distribution.Simple.Flag
import Distribution.Simple.InstallDirs
import Distribution.Types.DumpBuildInfo

import Distribution.Simple.Setup.Build
import Distribution.Simple.Setup.Common
import Distribution.Simple.Setup.Config
import Distribution.Simple.Setup.Global
import Distribution.Simple.Setup.Haddock
import Distribution.Simple.Setup.Register
  ( RegisterFlags (..)
  , defaultRegisterFlags
  , registerCommand
  )
import Distribution.Simple.Setup.Test
