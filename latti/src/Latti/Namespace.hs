-- | The namespaces of a plan (@DESIGN.md@ §5, 2026-10-14 and 2026-10-19).
--
-- The main plan is one namespace: one version per name, one assignment of
-- automatic flags. Each distinct set of setup dependencies, and each
-- distinct set of build tools, is a namespace of its own, solved apart
-- from the main plan. A namespace is named by its requirement set, as its
-- solve is, so packages that ask for the same set share it.
--
-- Two namespaces may hold different versions of one name. The lock names
-- the namespaces each entry is in, so that planning can resolve an edge
-- among the entries of the depender's namespace; this module is the one
-- place both the solver and the lock reader compute a package's
-- namespaces from its description.
module Latti.Namespace (
    Namespace (..),
    Namespaces,
    renderNamespace,
    parseNamespace,
    setupNamespace,
    toolsNamespace,
) where

import Data.Binary (Binary (..))
import Data.Function (on)
import Data.List (intercalate, nubBy, sortOn)
import Data.Map.Strict (Map)
import Data.Ord (comparing)
import Data.Set (Set)

import Distribution.Package (PackageIdentifier (..))
import Distribution.Parsec (Parsec, explicitEitherParsec, parsec, parsecCommaList)
import Distribution.Pretty (Pretty, prettyShow)
import Distribution.Simple.BuildToolDepends (getAllToolDependencies)
import Distribution.Types.Component (componentBuildInfo, componentBuildable)
import Distribution.Types.ComponentRequestedSpec (ComponentRequestedSpec, componentEnabled)
import Distribution.Types.Dependency (Dependency (..))
import Distribution.Types.ExeDependency (ExeDependency (..))
import Distribution.Types.GenericPackageDescription (GenericPackageDescription (..))
import Distribution.Types.PackageDescription (PackageDescription (..), pkgComponents)
import Distribution.Types.PackageName (PackageName)
import Distribution.Types.SetupBuildInfo (SetupBuildInfo (..))
import Distribution.Utils.Structured (Structured (..), nominalStructure)

-- | A namespace. The lists are kept canonical (sorted by their printed
-- form, without repetitions) by the functions that make them, and two
-- namespaces are equal when they print the same.
data Namespace
    = -- | The project's own resolution.
      MainPlan
    | -- | The Setup of every package with these setup dependencies.
      SetupOf [Dependency]
    | -- | The build tools of every package with these tools.
      ToolsOf [ExeDependency]

instance Eq Namespace where
    (==) = (==) `on` renderNamespace

instance Ord Namespace where
    compare = comparing renderNamespace

instance Show Namespace where
    show = renderNamespace

-- | By its printed form, which 'parseNamespace' reads back.
instance Binary Namespace where
    put = put . renderNamespace
    get = get >>= either fail pure . parseNamespace

instance Structured Namespace where
    structure = nominalStructure

-- | The namespaces each package of a plan was reached in.
type Namespaces = Map PackageIdentifier (Set Namespace)

-- | @main@, @setup: DEPS@ or @tools: TOOLS@, with the requirements in
-- @.cabal@ syntax and separated by commas.
renderNamespace :: Namespace -> String
renderNamespace MainPlan = "main"
renderNamespace (SetupOf deps) = "setup: " ++ commaList deps
renderNamespace (ToolsOf tools) = "tools: " ++ commaList tools

-- | Read what 'renderNamespace' writes. The requirements may come in any
-- order; the result is canonical.
parseNamespace :: String -> Either String Namespace
parseNamespace s = case break (== ':') s of
    _ | s == "main" -> Right MainPlan
    ("setup", _ : rest) -> SetupOf . canonical <$> requirements rest
    ("tools", _ : rest) -> ToolsOf . canonical <$> requirements rest
    _ -> Left ("expected 'main', 'setup: DEPENDENCIES' or 'tools: TOOLS', found '" ++ s ++ "'")
  where
    requirements :: Parsec a => String -> Either String [a]
    requirements rest = case explicitEitherParsec (parsecCommaList parsec) (dropWhile (== ' ') rest) of
        Left _ -> Left ("invalid requirements '" ++ dropWhile (== ' ') rest ++ "'")
        Right [] -> Left "expected at least one requirement"
        Right xs -> Right xs

-- | The namespace a package's Setup is resolved in: its @setup-depends@,
-- less any on the package itself, which are dropped as the solver drops
-- them. 'Nothing' when it declares none.
setupNamespace :: PackageName -> GenericPackageDescription -> Maybe Namespace
setupNamespace self gpd = case setupBuildInfo (packageDescription gpd) of
    Just sbi
        | deps@(_ : _) <- [d | d@(Dependency name _ _) <- setupDepends sbi, name /= self] ->
            Just (SetupOf (canonical deps))
    _ -> Nothing

-- | The namespace a package's build tools are resolved in: the tools of
-- its components that are buildable and enabled once it is configured
-- (the description given, and the components requested), less its own
-- executables. Legacy @build-tools@ are desugared against the unconfigured
-- description, which lists no executables, as the solver desugars them.
-- 'Nothing' when there are none.
toolsNamespace :: GenericPackageDescription -> PackageDescription -> ComponentRequestedSpec -> Maybe Namespace
toolsNamespace gpd configured enabled =
    case tools of
        [] -> Nothing
        _ -> Just (ToolsOf (canonical tools))
  where
    self = pkgName (package configured)
    tools =
        [ t
        | c <- pkgComponents configured
        , componentBuildable c
        , componentEnabled enabled c
        , t@(ExeDependency name _ _) <- getAllToolDependencies (packageDescription gpd) (componentBuildInfo c)
        , name /= self
        ]

canonical :: Pretty a => [a] -> [a]
canonical = nubBy ((==) `on` prettyShow) . sortOn prettyShow

commaList :: Pretty a => [a] -> String
commaList = intercalate ", " . map prettyShow
