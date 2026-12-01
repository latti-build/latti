{-# LANGUAGE OverloadedStrings #-}

-- | What a component includes, before mix-in linking (DESIGN.md §8): the
-- libraries it depends on, each with the renaming its modules are seen
-- under, and the executables it runs. Read from the package model
-- configured (DESIGN.md §2), with the components the plan has made of
-- its dependencies.
--
-- A library is included explicitly by a @mixins@ entry, which says how
-- its modules are renamed, and implicitly by a @build-depends@ entry that
-- no @mixins@ entry names, with every module under its own name. Mix-in
-- linking ("Distribution.Backpack.LinkedComponent") takes the includes
-- from here.
module Latti.ComponentIncludes (
    Included (..),
    includedComponentId,
    includedName,
    includedPackageId,
    Available,
    extendAvailable,
    resolveIncludes,
    renderIncluded,

    -- * Errors
    IncludeError (..),
    renderIncludeError,
) where

import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T

import Distribution.CabalSpecVersion (CabalSpecVersion (CabalSpecV1_8))
import Distribution.Package (ComponentId, PackageId, PackageName, packageName)
import Distribution.Pretty (prettyShow)
import Distribution.Types.AnnotatedId (AnnotatedId (..))
import qualified Distribution.Types.Component as C
import Distribution.Types.ComponentInclude (ComponentInclude (..), ci_id)
import Distribution.Types.ComponentName (ComponentName (..))
import qualified Distribution.Types.Dependency as C
import Distribution.Types.IncludeRenaming (IncludeRenaming, defaultIncludeRenaming)
import Distribution.Types.LibraryName (LibraryName (..), showLibraryName)
import qualified Distribution.Types.Mixin as C
import Distribution.Utils.Generic (ordNub)

import Latti.Package (BuildFields (..), ExeDependency (..))
import Latti.Package.Configure (Validation (..))
import Latti.PackageDescription (ConfiguredPackage (..), cabalMixin, cabalPackageName, cabalSpecVersion, configuredFields, joinedDependencies)
import Latti.Unit.Model (unqualified)

-- | A component with what it includes: the record mix-in linking reads.
data Included = Included
    { includedId :: AnnotatedId ComponentId
    -- ^ The component: its id, its package and its name.
    , includedComponent :: C.Component
    -- ^ The component as Cabal's description has it, for the modules
    -- linking reads off it.
    , includedPublic :: Bool
    -- ^ Whether it is the package's main library, which an
    -- instantiation of the package applies to.
    , includedTools :: [AnnotatedId ComponentId]
    -- ^ The executables it runs, each once, in the order of its
    -- @build-tool-depends@.
    , includedLibraries :: [ComponentInclude ComponentId IncludeRenaming]
    -- ^ The libraries it includes: those @mixins@ names, in its order,
    -- then the other ones @build-depends@ names, in its order.
    }

includedComponentId :: Included -> ComponentId
includedComponentId = ann_id . includedId

includedName :: Included -> ComponentName
includedName = ann_cname . includedId

includedPackageId :: Included -> PackageId
includedPackageId = ann_pid . includedId

-- | The components a component may depend on, by package and by name:
-- those of its dependencies, and those of its own package already
-- configured.
type Available = Map PackageName (Map ComponentName (AnnotatedId ComponentId))

-- | The components available once this one is.
extendAvailable :: Included -> Available -> Available
extendAvailable c =
    Map.insertWith Map.union (packageName (includedPackageId c)) (Map.singleton (includedName c) (includedId c))

-- | Why a component's includes cannot be resolved.
data IncludeError
    = -- | @build-depends@ names a package that is no dependency.
      UnbuildablePackage PackageName
    | -- | @build-depends@ names a library of a dependency that it does
      -- not have, or that is not built.
      UnbuildableLibrary PackageName LibraryName
    | -- | @mixins@ names a library that @build-depends@ does not.
      MixinWithoutDependency PackageName LibraryName
    deriving (Eq, Show)

-- | The component's includes, with the libraries and the executables
-- available to it, or every library it names that is not available.
--
-- A package whose @cabal-version@ is below 1.8 has one set of
-- dependencies for the whole package: each of its components includes
-- the main library of every other package available, in the order of
-- their names.
resolveIncludes ::
    ConfiguredPackage ->
    PackageId ->
    -- | The component's id.
    ComponentId ->
    -- | The libraries available.
    Available ->
    -- | The executables available.
    Available ->
    C.Component ->
    Validation (NonEmpty IncludeError) Included
resolveIncludes cp pkgid cid libraries executables component =
    -- The @mixins@ entries name dependencies, so they are resolved
    -- only once those are.
    case libraryDependencies of
        Failure errors -> Failure errors
        Success deps -> included deps <$> explicit deps
  where
    failure :: e -> Validation (NonEmpty e) a
    failure = Failure . pure

    name = C.componentName component
    (fields, blocks) = maybe (error ("resolveIncludes: no component " ++ prettyShow name)) id (configuredFields cp name)

    libraryDependencies :: Validation (NonEmpty IncludeError) [AnnotatedId ComponentId]
    libraryDependencies
        | cabalSpecVersion (configuredPackage cp) >= CabalSpecV1_8 =
            concat
                <$> traverse
                    ( \(C.Dependency pn _ libs) -> case Map.lookup pn libraries of
                        Nothing -> failure (UnbuildablePackage pn)
                        Just available -> traverse (\l -> maybe (failure (UnbuildableLibrary pn l)) Success (Map.lookup (CLibName l) available)) (toList libs)
                    )
                    (if buildable fields then joinedDependencies blocks else [])
        | otherwise =
            Success
                [ aid
                | (pn, available) <- Map.toList libraries
                , pn /= packageName pkgid
                , (CLibName LMainLibName, aid) <- Map.toList available
                ]

    -- The @mixins@ entries, each the dependency it names.
    explicit deps =
        traverse
            ( \(C.Mixin pn ln rns) -> case Map.lookup (pn, CLibName ln) byName of
                Nothing -> failure (MixinWithoutDependency pn ln)
                Just aid -> Success (ComponentInclude aid rns False)
            )
            (map cabalMixin (mixins fields))
      where
        byName = Map.fromList [((packageName dep, ann_cname dep), dep) | dep <- deps]

    included deps explicitIncludes =
        let named = Set.fromList (map ci_id explicitIncludes)
         in Included
                { includedId = AnnotatedId{ann_id = cid, ann_pid = pkgid, ann_cname = name}
                , includedComponent = component
                , includedPublic = name == CLibName LMainLibName
                , includedTools = tools
                , includedLibraries =
                    explicitIncludes
                        ++ [ComponentInclude aid defaultIncludeRenaming True | aid <- deps, ann_id aid `Set.notMember` named]
                }

    -- A tool of a package the plan does not hold is a program on the
    -- search path, which the component runs but does not include.
    tools =
        ordNub
            [ aid
            | ExeDependency p e _ <- buildToolDepends fields
            , Just aid <- [Map.lookup (CExeName (unqualified e)) =<< Map.lookup (cabalPackageName p) executables]
            ]

-- | An error as the planner reports it.
renderIncludeError :: IncludeError -> Text
renderIncludeError e = case e of
    UnbuildablePackage pn -> "Dependency on unbuildable package " <> T.pack (prettyShow pn)
    UnbuildableLibrary pn l -> "Dependency on unbuildable " <> T.pack (showLibraryName l) <> " from " <> T.pack (prettyShow pn)
    MixinWithoutDependency pn l ->
        "Mix-in refers to non-existent library '"
            <> T.pack (prettyShow pn)
            <> (case l of LMainLibName -> ""; LSubLibName n -> ":" <> T.pack (prettyShow n))
            <> "'\n(did you forget to add the package to build-depends?)"

-- | A component and its includes, as the planner reports them: a line for
-- the component, and under it, indented, a line for each include.
renderIncluded :: Included -> [Text]
renderIncluded c =
    ("component " <> T.pack (prettyShow (includedComponentId c)))
        : ["    " <> T.unwords (filter (not . T.null) ["include", T.pack (prettyShow (ci_id i)), T.pack (prettyShow (ci_renaming i))]) | i <- includedLibraries c]
