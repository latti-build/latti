-- | Tests for "Latti.ComponentGraph", over packages written as @.cabal@
-- files and configured by the package model.
--
-- The properties: a component comes after the components of its package
-- it depends on, through @build-depends@ and @build-tool-depends@; the
-- components not requested or not buildable are left out, and a
-- dependency on one stays a dependency; the components that need a
-- library are the libraries and what depends on them; and a cycle is
-- reported, in the words the test pins.
--
-- That the order is the one Cabal's @mkComponentsGraph@ gives was checked
-- against it over the Hackage index, where it was the planner's.
module Main (main) where

import Control.Monad (unless)
import qualified Data.ByteString.Char8 as B8
import Data.List (elemIndex)
import qualified Data.Set as Set
import qualified Data.Text as T
import Distribution.Compiler (CompilerFlavor (..), CompilerId (..))
import Distribution.System (Arch (..), OS (..), Platform (..))
import Distribution.Types.ComponentName
import Distribution.Types.ComponentRequestedSpec (ComponentRequestedSpec (..))
import Distribution.Types.Flag (mkFlagAssignment)
import Distribution.Types.LibraryName (LibraryName (..))
import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Types.PackageName (mkPackageName)
import Distribution.Types.UnqualComponentName (mkUnqualComponentName)
import Distribution.Types.Version (mkVersion)
import Latti.ComponentGraph
import Latti.Package.Configure (Validation (..))
import Latti.Package.Read (workspacePackage)
import Latti.PackageDescription (ConfiguredPackage, configurePackage, environmentFor)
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

configured :: String -> ConfiguredPackage
configured text = case workspacePackage (B8.pack text) of
    Left errors -> error (show errors)
    Right (pkg, _) -> case configurePackage (environmentFor (Platform X86_64 Linux) (CompilerId GHC (mkVersion [9, 12, 2])) (mkFlagAssignment []) pkg) pkg of
        Success cp -> cp
        Failure errors -> error (show errors)

-- | A library over a sublibrary, an executable over the library, a test
-- suite over both and over the executable as a tool, a benchmark over
-- nothing of its package, and an executable that is not buildable.
app :: ConfiguredPackage
app =
    configured . unlines $
        [ "cabal-version: 3.0"
        , "name: app"
        , "version: 1"
        , "library"
        , "  build-depends: base, app:internal"
        , "library internal"
        , "  build-depends: base"
        , "executable tool"
        , "  main-is: Main.hs"
        , "  build-depends: base, app"
        , "test-suite t"
        , "  type: exitcode-stdio-1.0"
        , "  main-is: T.hs"
        , "  build-depends: app, app:internal"
        , "  build-tool-depends: app:tool"
        , "benchmark b"
        , "  type: exitcode-stdio-1.0"
        , "  main-is: B.hs"
        , "  build-depends: base"
        , "executable off"
        , "  main-is: Off.hs"
        , "  buildable: False"
        , "  build-depends: app"
        ]

lib, internal, tool, t, b, off :: ComponentName
lib = CLibName LMainLibName
internal = CLibName (LSubLibName (mkUnqualComponentName "internal"))
tool = CExeName (mkUnqualComponentName "tool")
t = CTestName (mkUnqualComponentName "t")
b = CBenchName (mkUnqualComponentName "b")
off = CExeName (mkUnqualComponentName "off")

-- | Each component after those of the graph it depends on.
ordered :: [(ComponentName, [ComponentName])] -> Bool
ordered cs = and [maybe True (< i) (elemIndex d names) | (i, (_, ds)) <- zip [0 :: Int ..] cs, d <- ds]
  where
    names = map fst cs

cases :: [IO Bool]
cases =
    [ case packageComponentGraph (ComponentRequestedSpec True True) app of
        Left c -> check "every component" [("no cycle: " ++ show c, False)]
        Right g ->
            check
                "every component"
                [ ("the buildable components", Set.fromList (map fst (graphComponents g)) == Set.fromList [lib, internal, tool, t, b])
                , ("in dependency order", ordered (graphComponents g))
                , ("the dependencies: tools in the file's order, then libraries in their names' order", lookup t (graphComponents g) == Just [tool, lib, internal])
                , ("what needs a library", needingLibrary g == Set.fromList [lib, internal, tool, t])
                , ("not the unbuildable one", off `notElem` map fst (graphComponents g))
                ]
    , case packageComponentGraph (ComponentRequestedSpec False False) app of
        Left c -> check "no tests or benchmarks" [("no cycle: " ++ show c, False)]
        Right g -> check "no tests or benchmarks" [("left out", Set.fromList (map fst (graphComponents g)) == Set.fromList [lib, internal, tool])]
    , case packageComponentGraph (OneComponentRequestedSpec tool) app of
        Left c -> check "one component" [("no cycle: " ++ show c, False)]
        Right g -> check "one component" [("alone, its dependency kept", graphComponents g == [(tool, [lib])])]
    , check
        "a cycle"
        [
            ( "the message"
            , either (Just . renderComponentCycle (PackageIdentifier (mkPackageName "cyclic") (mkVersion [1]))) (const Nothing) (packageComponentGraph (ComponentRequestedSpec True True) cyclic)
                == Just (T.pack "The components of cyclic-1 depend on each other in a cycle: library a, library b.")
            )
        ]
    ]
  where
    cyclic =
        configured . unlines $
            [ "cabal-version: 3.0"
            , "name: cyclic"
            , "version: 1"
            , "library"
            , "  build-depends: base"
            , "library a"
            , "  build-depends: cyclic:b"
            , "library b"
            , "  build-depends: cyclic:a"
            ]
