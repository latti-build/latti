-- | Tests for "Latti.MixinLinking", over components and the libraries they
-- include written as Cabal's types.
--
-- The properties: a signature library is filled by a library that
-- provides its module; a requirement renamed is a hole under its new
-- name; a unit unified with a definite unit reads back as the definite
-- one; a module hidden is not in scope to fill a requirement; and the
-- errors, in the words the test pins: requirements hidden, a requirement
-- filled by a module of the component itself, two different modules
-- provided under one requirement's name, requirements left in an
-- executable, and two indefinite libraries that fill each other.
--
-- That the units and shapes are the ones Cabal's linker gave was checked
-- against it over every component of up to three includes these
-- libraries and renamings make.
module Main (main) where

import Control.Monad (unless)
import Data.List.NonEmpty (NonEmpty, toList)
import qualified Data.Map as Map
import qualified Data.Set as Set
import qualified Data.Text as T
import Distribution.Backpack
import Distribution.Backpack.FullUnitId (FullDb, FullUnitId (..))
import Distribution.Backpack.ModuleShape (ModuleShape (..))
import Distribution.ModuleName (ModuleName, fromString)
import Distribution.Package
import Distribution.Pretty (prettyShow)
import Distribution.Types.AnnotatedId (AnnotatedId (..))
import Distribution.Types.BuildInfo (emptyBuildInfo, otherModules)
import Distribution.Types.Component (Component (..))
import Distribution.Types.ComponentInclude (ComponentInclude (..))
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.Executable (buildInfo, emptyExecutable)
import Distribution.Types.IncludeRenaming (IncludeRenaming (..), defaultIncludeRenaming)
import Distribution.Types.Library (Library (..), emptyLibrary)
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.ModuleReexport (ModuleReexport (..))
import Distribution.Types.ModuleRenaming (ModuleRenaming (..))
import Distribution.Types.UnqualComponentName (mkUnqualComponentName)
import Distribution.Types.Version (mkVersion)
import Latti.ComponentIncludes (Included (..))
import Latti.MixinLinking
import Latti.Package.Configure (Validation (..))
import System.Exit (exitFailure)

main :: IO ()
main = do
    results <- sequence cases
    let failed = length (filter not results)
    unless (failed == 0) $ do
        putStrLn (show failed ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

check :: String -> [(String, Bool)] -> IO Bool
check label cs = and <$> mapM (\(what, ok) -> ok <$ unless ok (putStrLn ("FAIL: " ++ label ++ ": " ++ what))) cs

mn :: String -> ModuleName
mn = fromString

definite :: String -> OpenUnitId
definite = DefiniteUnitId . unsafeMkDefUnitId . mkUnitId

indefinite :: String -> [String] -> OpenUnitId
indefinite n holes = IndefFullUnitId (mkComponentId n) (Map.fromList [(mn h, OpenModuleVar (mn h)) | h <- holes])

-- | The libraries a component may include: their units and shapes.
libraries :: LinkedMap
libraries =
    Map.fromList
        [ (mkComponentId "impl", (definite "impl", shape [("A", OpenModule (definite "impl") (mn "A"))] []))
        , (mkComponentId "other", (definite "other", shape [("A", OpenModule (definite "other") (mn "A"))] []))
        , (mkComponentId "sig", (indefinite "sig" ["A"], shape [] ["A"]))
        , (mkComponentId "indef", (indefinite "indef" ["A"], shape [("B", OpenModule (indefinite "indef" ["A"]) (mn "B"))] ["A"]))
        , (mkComponentId "back", (indefinite "back" ["B"], shape [("A", OpenModule (indefinite "back" ["B"]) (mn "A"))] ["B"]))
        , -- indef instantiated with impl's A.
          (mkComponentId "inst", (definite "inst", shape [("B", OpenModule (definite "inst") (mn "B"))] []))
        ]
  where
    shape ps rs = ModuleShape (Map.fromList [(mn k, v) | (k, v) <- ps]) (Set.fromList (map mn rs))

expand :: FullDb
expand d = case unUnitId (unDefUnitId d) of
    "inst" -> FullUnitId (mkComponentId "indef") (Map.fromList [(mn "A", OpenModule (definite "impl") (mn "A"))])
    n -> FullUnitId (mkComponentId n) Map.empty

this :: PackageId
this = PackageIdentifier (mkPackageName "this") (mkVersion [1])

library :: [String] -> [String] -> [ModuleReexport] -> Component
library exposed sigs reexports =
    CLib emptyLibrary{exposedModules = map mn exposed, signatures = map mn sigs, reexportedModules = reexports}

executable :: Component
executable = CExe emptyExecutable{buildInfo = emptyBuildInfo{otherModules = [mn "Main"]}}

-- | Include a library by @build-depends@, or by @mixins@ with a renaming.
dependsOn :: String -> ComponentInclude ComponentId IncludeRenaming
dependsOn n = ComponentInclude (AnnotatedId (PackageIdentifier (mkPackageName n) (mkVersion [1])) (CLibName LMainLibName) (mkComponentId n)) defaultIncludeRenaming True

mixin :: String -> IncludeRenaming -> ComponentInclude ComponentId IncludeRenaming
mixin n r = (dependsOn n){ci_renaming = r, ci_implicit = False}

link :: Component -> [ComponentInclude ComponentId IncludeRenaming] -> Validation (NonEmpty LinkError) LinkedComponent
link c is =
    linkComponent
        expand
        this
        libraries
        Included
            { includedId = AnnotatedId this (case c of CLib _ -> CLibName LMainLibName; _ -> CExeName (mkUnqualComponentName "main")) (mkComponentId "this")
            , includedComponent = c
            , includedPublic = True
            , includedTools = []
            , includedLibraries = is
            }

units :: LinkedComponent -> [String]
units l = [prettyShow (ann_id (ci_ann_id i)) | i <- linkedLibraries l ++ linkedSignatures l]

errors :: Validation (NonEmpty LinkError) LinkedComponent -> Maybe [String]
errors (Failure es) = Just [T.unpack (renderLinkError e) | e <- toList es]
errors (Success _) = Nothing

cases :: [IO Bool]
cases =
    [ case link (library ["M"] [] []) [dependsOn "sig", dependsOn "impl"] of
        Failure es -> check "a signature filled" [("links: " ++ show (map renderLinkError (toList es)), False)]
        Success l ->
            check
                "a signature filled"
                [ ("the signature library is instantiated with the implementation, after the other includes", units l == ["impl", "sig[A=impl:A]"])
                , ("no requirement is left", Set.null (modShapeRequires (linkedShape l)))
                , ("the unit has no hole", linkedUnit l == indefinite "this" [])
                ]
    , case link (library ["M"] [] []) [mixin "indef" (IncludeRenaming DefaultRenaming (ModuleRenaming [(mn "A", mn "X")]))] of
        Failure es -> check "a requirement renamed" [("links: " ++ show (map renderLinkError (toList es)), False)]
        Success l ->
            check
                "a requirement renamed"
                [ ("the library's hole is the new name", units l == ["indef[A=<X>]"])
                , ("the component requires the new name", modShapeRequires (linkedShape l) == Set.singleton (mn "X"))
                , ("its unit has the hole", linkedUnit l == indefinite "this" ["X"])
                ]
    , -- B is required, and provided by indef and by inst, which is indef
      -- instantiated: unifying them fills indef's A with impl's.
      case link (library ["M"] ["B"] [ModuleReexport Nothing (mn "B") (mn "RB")]) [dependsOn "indef", dependsOn "inst"] of
        Failure es -> check "a definite unit" [("links: " ++ show (map renderLinkError (toList es)), False)]
        Success l ->
            check
                "a definite unit"
                [ ("the module unified reads back as the definite unit's", Map.lookup (mn "RB") (modShapeProvides (linkedShape l)) == Just (OpenModule (definite "inst") (mn "B")))
                , ("the library's hole is filled", units l == ["indef[A=impl:A]", "inst"])
                ]
    , -- A is required, and provided by impl and by other: hiding impl's
      -- leaves other's alone to fill it, where both in scope are ambiguous
      -- (below).
      case link (library ["M"] ["A"] [ModuleReexport Nothing (mn "A") (mn "RA")]) [mixin "impl" (IncludeRenaming (HidingRenaming [mn "A"]) DefaultRenaming), dependsOn "other"] of
        Failure es -> check "a provided module hidden" [("links: " ++ show (map renderLinkError (toList es)), False)]
        Success l ->
            check
                "a provided module hidden"
                [ ("the requirement is filled by the library that still provides it", Map.lookup (mn "RA") (modShapeProvides (linkedShape l)) == Just (OpenModule (definite "other") (mn "A")))
                , ("no requirement is left", Set.null (modShapeRequires (linkedShape l)))
                ]
    , check
        "requirements hidden"
        [
            ( "the message"
            , errors (link (library ["M"] [] []) [mixin "sig" (IncludeRenaming DefaultRenaming (HidingRenaming [mn "A"]))])
                == Just
                    [ unlines'
                        [ "Unsupported syntax 'requires hiding (...)'"
                        , "In mixins: sig requires hiding (A)"
                        ]
                    ]
            )
        ]
    , check
        "a requirement filled by the component's own module"
        [
            ( "the message"
            , errors (link (library ["A"] [] []) [dependsOn "sig"])
                == Just
                    [ unlines'
                        [ "Cannot instantiate requirement 'A' brought into scope by build-depends: sig"
                        , "with locally defined module brought into scope by exposed-modules: A"
                        , "as this would create a cyclic dependency, which GHC does not support."
                        , "Try moving this module to a separate library, e.g.,"
                        , "create a new stanza: library 'sublib'."
                        ]
                    ]
            )
        ]
    , check
        "two modules under one requirement's name"
        [
            ( "the message"
            , errors (link (library ["M"] ["A"] []) [dependsOn "impl", dependsOn "other"])
                == Just
                    [ unlines'
                        [ "Ambiguous module 'A'"
                        , "It could refer to"
                        , "    'impl:A' brought into scope by build-depends: impl"
                        , " or 'other:A' brought into scope by build-depends: other"
                        , "Couldn't match unit IDs: impl and other"
                        , "While filling requirements of signatures: A"
                        ]
                    ]
            )
        ]
    , check
        "requirements left in an executable"
        [
            ( "the message"
            , errors (link executable [mixin "sig" (IncludeRenaming DefaultRenaming (ModuleRenaming [(mn "A", mn "Str")]))])
                == Just
                    [ unlines'
                        [ "Non-library component has unfilled requirements:"
                        , "    Str brought into scope by mixins: sig requires (A as Str)"
                        ]
                    ]
            )
        ]
    , check
        "libraries that fill each other"
        [
            ( "the message"
            , errors (link (library ["M"] [] []) [dependsOn "indef", dependsOn "back"])
                == Just
                    [ unlines'
                        [ "Cannot instantiate requirement 'A'"
                        , "Ensure \"build-depends:\" doesn't include any library with signatures: 'B'"
                        , "as this creates a cyclic dependency, which GHC does not support."
                        ]
                    ]
            )
        ]
    ]
  where
    unlines' = T.unpack . T.intercalate (T.pack "\n") . map T.pack
