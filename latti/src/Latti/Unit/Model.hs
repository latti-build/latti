{-# LANGUAGE NamedFieldPuns #-}

-- | A unit's components ("Latti.Unit"), from the package model
-- configured (DESIGN.md §2): each component's fields joined, with what
-- the profile adds, its paths rooted and its text decoded.
--
-- The model's values become the unit's as they become Cabal's
-- description ("Latti.PackageDescription"), which the same commands were
-- rendered from: a name is its bytes as UTF-8, a path of the package is
-- its segments under the package's sources, a directory of the system
-- is kept as written, and an extension or a language is what
-- @Cabal-syntax@ classifies its name as.
module Latti.Unit.Model (
    componentsWith,
    searchDirs,
) where

import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Short as SBS
import Data.List (intercalate)
import Data.String (fromString)

import qualified Distribution.ModuleName as C (ModuleName)
import Distribution.Package (PackageId)
import qualified Distribution.Types.ComponentName as C
import qualified Distribution.Types.LibraryName as C
import qualified Distribution.Types.UnqualComponentName as C
import Distribution.Utils.Generic (fromUTF8BS)
import Language.Haskell.Extension (classifyExtension, classifyLanguage)

import Latti.Package
import qualified Latti.Package.Path as Model
import Latti.PackageDescription (Configured (..), ConfiguredPackage (..))
import Latti.Path (Rooted (..), relPath)
import Latti.Root (Root (..))
import Latti.Unit (Build (..), Profile (..), Scope (..))
import qualified Latti.Unit as Unit

-- | The components of a unit of this scope, from its package configured.
-- Each component's build fields are first joined with the search
-- directories the profile adds, as Cabal's configure adds them, and then
-- given to the function, by the component's name: the analysis joins
-- what it knows that the plan does not.
--
-- A unit that is a component the model does not hold, a foreign library,
-- has none (DESIGN.md §15).
componentsWith ::
    (C.ComponentName -> BuildFields -> BuildFields) ->
    PackageId ->
    Profile ->
    Scope ->
    ConfiguredPackage ->
    [Unit.Component]
componentsWith more pkgid profile scope cp =
    [ c
    | c <- every
    , case scope of
        OneComponent cname -> Unit.componentName c == cname
        WholePackage _ -> True
    ]
  where
    every =
        concat
            [ [library C.LMainLibName c | Just c <- [configuredLibrary cp]]
            , [library (C.LSubLibName (unqualified n)) c | (n, c) <- configuredSublibraries cp]
            , [program (C.CExeName (unqualified n)) c | (n, c) <- configuredExecutables cp]
            , [program (C.CTestName (unqualified n)) c | (n, c) <- configuredTestSuites cp]
            , [program (C.CBenchName (unqualified n)) c | (n, c) <- configuredBenchmarks cp]
            ]

    library :: C.LibraryName -> Configured LibraryFields -> Unit.Component
    library name (Configured (Component fs fields) _) =
        component
            (C.CLibName name)
            Unit.Library
                { Unit.libraryExposedModules = map moduleName (exposedModules fs)
                , Unit.librarySignatures = map moduleName (signatures fs)
                }
            fields

    program :: C.ComponentName -> Configured a -> Unit.Component
    program name (Configured (Component _ fields) _) = component name Unit.Program fields

    component :: C.ComponentName -> Unit.Kind -> BuildFields -> Unit.Component
    component name kind fields0 =
        Unit.Component
            { Unit.componentName = name
            , Unit.componentBuildable = buildable fields
            , Unit.componentKind = kind
            , Unit.componentBuild = build pkgid fields
            }
      where
        fields = more name (fields0 <> profileDirs)

    -- Cabal's @addExtraIncludeLibDirsFromConfigFlags@.
    profileDirs =
        mempty
            { extraLibDirs = searchDirs (profileExtraLibDirs profile)
            , extraLibDirsStatic = searchDirs (profileExtraLibDirsStatic profile)
            , extraFrameworkDirs = searchDirs (profileExtraFrameworkDirs profile)
            , includeDirs = searchDirs (profileExtraIncludeDirs profile)
            }

-- | Directories given outside a package's file (by the configuration,
-- by @pkg-config@) as the model has a search directory: one of the
-- system when it is absolute, and one of the package otherwise. A
-- relative one that climbs out of the package is kept as written.
searchDirs :: [FilePath] -> [SearchDir]
searchDirs = map dir
  where
    dir path = case Model.searchDir (B8.pack path) of
        Right d -> d
        Left _ -> SystemDir (SBS.toShort (B8.pack path))

build :: PackageId -> BuildFields -> Build
build pkgid fs =
    Build
        { buildOtherModules = map moduleName (otherModules fs)
        , buildSourceDirs = map packagePath (hsSourceDirs fs)
        , buildLanguage = (\(Language l) -> classifyLanguage (text l)) <$> defaultLanguage fs
        , buildExtensions = [classifyExtension (text e) | Extension e <- defaultExtensions fs]
        , buildGhcOptions = map text (ghcOptions fs)
        , buildGhcProfOptions = map text (ghcProfOptions fs)
        , buildGhcSharedOptions = map text (ghcSharedOptions fs)
        , buildGhcProfSharedOptions = map text (ghcProfSharedOptions fs)
        , buildCppOptions = map text (cppOptions fs)
        , buildCcOptions = map text (ccOptions fs)
        , buildCxxOptions = map text (cxxOptions fs)
        , buildAsmOptions = map text (asmOptions fs)
        , buildCmmOptions = map text (cmmOptions fs)
        , buildLdOptions = map text (ldOptions fs)
        , buildCSources = map packagePath (cSources fs)
        , buildCxxSources = map packagePath (cxxSources fs)
        , buildAsmSources = map packagePath (asmSources fs)
        , buildCmmSources = map packagePath (cmmSources fs)
        , buildIncludeDirs = map searchDir (includeDirs fs)
        , buildExtraLibraries = map text (extraLibraries fs)
        , buildExtraLibrariesStatic = map text (extraLibrariesStatic fs)
        , buildExtraLibDirs = map searchDir (extraLibDirs fs)
        , buildExtraLibDirsStatic = map searchDir (extraLibDirsStatic fs)
        , buildFrameworks = map text (frameworks fs)
        , buildFrameworkDirs = map searchDir (extraFrameworkDirs fs)
        }
  where
    -- A path of the package: below its sources. No segment of the
    -- model's is empty, @.@ or @..@, and none holds a separator of the
    -- model's; a path the platform does not read as one below a
    -- directory (a segment with a drive in it) is kept as written.
    packagePath :: PackagePath -> Rooted Root
    packagePath (PackagePath segments) =
        case relPath spelled of
            Right rel -> Rooted (Sources pkgid) rel
            Left _ -> Rooted (Unrooted spelled) mempty
      where
        spelled = intercalate "/" (map text segments)

    searchDir :: SearchDir -> Rooted Root
    searchDir d = case d of
        PackageDir p -> packagePath p
        SystemDir s -> Rooted (Unrooted (text s)) mempty

-- | Bytes of the file as cabal decodes them.
text :: SBS.ShortByteString -> String
text = fromUTF8BS . SBS.fromShort

moduleName :: ModuleName -> C.ModuleName
moduleName (ModuleName m) = fromString (text m)

unqualified :: ComponentName -> C.UnqualComponentName
unqualified (ComponentName n) = C.mkUnqualComponentName (text n)
