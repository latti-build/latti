{-# LANGUAGE DataKinds #-}
{-# LANGUAGE RankNTypes #-}

module Distribution.Simple.GHC.Build.Utils where


import Distribution.PackageDescription as PD
import Distribution.Simple.BuildPaths
import Distribution.Simple.BuildWay
import Distribution.Simple.Compiler
import qualified Distribution.Simple.GHC.Internal as Internal
import Distribution.System
import Distribution.Utils.Path
import System.FilePath
  ( takeExtension
  )


-- | Does this compiler support the @-dynamic-too@ option
supportsDynamicToo :: Compiler -> Bool
supportsDynamicToo = Internal.ghcLookupProperty "Support dynamic-too"

compilerBuildWay :: Compiler -> BuildWay
compilerBuildWay c =
  case (isDynamic c, isProfiled c) of
    (True, True) -> ProfDynWay
    (True, False) -> DynWay
    (False, True) -> ProfWay
    (False, False) -> StaticWay

-- | Is this compiler's RTS dynamically linked?
isDynamic :: Compiler -> Bool
isDynamic = Internal.ghcLookupProperty "GHC Dynamic"

isProfiled :: Compiler -> Bool
isProfiled = Internal.ghcLookupProperty "GHC Profiled"

-- | Is the extension of the file in the list of extensions?
extensionIn :: [String] -> FilePath -> Bool
extensionIn exts fp = takeExtension fp `elem` exts

-- | Is this file a C++ source file, i.e. ends with .cpp, .cxx, or .c++?
isCxx :: FilePath -> Bool
isCxx = extensionIn [".cpp", ".cxx", ".c++"]

-- | Is this a C source file, i.e. ends with .c?
isC :: FilePath -> Bool
isC = extensionIn [".c"]

-- | FilePath has a Haskell extension: .hs or .lhs
isHaskell :: FilePath -> Bool
isHaskell = extensionIn [".hs", ".lhs"]


-- | Gets the target name (name of actual executable file) from the name of an
-- executable-like component ('Executable', 'TestSuite', 'Benchmark').
exeTargetName :: Platform -> UnqualComponentName -> String
exeTargetName platform name = unUnqualComponentName name `withExt` exeExtension platform
  where
    withExt :: FilePath -> String -> FilePath
    withExt fp ext = fp <.> if takeExtension fp /= ('.' : ext) then ext else ""
