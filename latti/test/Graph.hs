-- | Tests for "Latti.Analysis.Graph": the nodes an analysis makes, with
-- their paths resolved under the layout, and one case per check the
-- constructor makes. The paths are built per platform, as the
-- constructor normalises them.
module Main (main) where

import Control.Monad (unless)
import Distribution.Simple.Program.GHC (GhcOptions (..))
import Distribution.Utils.NubList (toNubListR)
import Distribution.Utils.Path (makeSymbolicPath)
import Latti.Analysis.Graph
import System.Exit (exitFailure)
import System.FilePath (normalise, (</>))
import System.Info (os)

main :: IO ()
main = do
    results <- mapM runCase cases
    let failures = length (filter not results)
    unless (failures == 0) $ do
        putStrLn (show failures ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

data Case = forall a. (Eq a, Show a) => Case String a a

runCase :: Case -> IO Bool
runCase (Case name actual expected)
    | actual == expected = return True
    | otherwise = do
        putStrLn ("FAIL " ++ name)
        putStrLn ("  expected: " ++ show expected)
        putStrLn ("  actual:   " ++ show actual)
        return False

-- | Two owners: a unit and its library.
data Owner = Unit | Library

-- | The project, and the compiler's installation: absolute on either
-- platform.
root, installation :: FilePath
root = if os == "mingw32" then "C:\\p" else "/p"
installation = if os == "mingw32" then "C:\\ghc" else "/ghc"

-- | A path under the project, or under the installation, as the
-- constructor normalises it.
p, ghc :: FilePath -> FilePath
p rel = normalise (root </> rel)
ghc rel = normalise (installation </> rel)

layout :: Layout Owner
layout Unit = root </> "build/u"
layout Library = root </> "build/u/build/lib"

run :: Analysis Owner String a -> Either [AnalysisError] [Node String]
run = fmap snd . runAnalysis layout

node :: String -> [FilePath] -> [FilePath] -> Node String
node payload outputs inputs =
    Node
        { nodeOutputs = outputs
        , nodeImplicitOutputs = []
        , nodeInputs = inputs
        , nodeImplicitInputs = []
        , nodeOrderOnly = []
        , nodeDyndep = Nothing
        , nodePayload = payload
        }

-- | GHC options naming these input files, relative to the package.
ghcNaming :: [FilePath] -> GhcOptions
ghcNaming files = mempty{ghcOptInputFiles = toNubListR (map makeSymbolicPath files)}

cases :: [Case]
cases =
    [ Case
        "an output read before the action that binds it is made"
        ( run $ do
            obj <- declare Library "A.o"
            lib <- declare Unit "libHSu.a"
            action noInputs{explicitInputs = [output obj]} (Outputs [lib] []) "ar"
            src <- source (p "src/A.hs")
            action noInputs{explicitInputs = [src]} (Outputs [obj] []) "ghc"
        )
        ( Right
            [ node "ar" [(p "build/u/libHSu.a")] [(p "build/u/build/lib/A.o")]
            , node "ghc" [(p "build/u/build/lib/A.o")] [(p "src/A.hs")]
            ]
        )
    , Case
        "every kind of input and output, in its place"
        ( run $ do
            hi <- declare Library "A.hi"
            obj <- declare Library "A.o"
            dyndep <- declare Library "modules.dyndep"
            src <- source (p "src/A.hs")
            db <- source (ghc "lib/package.conf.d/package.cache")
            action noInputs (Outputs [dyndep] []) "depend"
            action
                Inputs{explicitInputs = [src], implicitInputs = [db], orderOnlyInputs = [output dyndep], dyndepInput = Just (output dyndep)}
                (Outputs [obj] [hi])
                "ghc"
        )
        ( Right
            [ node "depend" [(p "build/u/build/lib/modules.dyndep")] []
            , Node
                { nodeOutputs = [(p "build/u/build/lib/A.o")]
                , nodeImplicitOutputs = [(p "build/u/build/lib/A.hi")]
                , nodeInputs = [(p "src/A.hs")]
                , nodeImplicitInputs = [(ghc "lib/package.conf.d/package.cache")]
                , nodeOrderOnly = [(p "build/u/build/lib/modules.dyndep")]
                , nodeDyndep = Just (p "build/u/build/lib/modules.dyndep")
                , nodePayload = "ghc"
                }
            ]
        )
    , Case
        "a declared output no action binds"
        (run (declare Library "A.o"))
        (Left [NotBound (p "build/u/build/lib/A.o")])
    , Case
        "an output two actions bind"
        ( run $ do
            obj <- declare Library "A.o"
            action noInputs (Outputs [obj] []) "one"
            action noInputs (Outputs [] [obj]) "two"
        )
        (Left [BoundTwice (p "build/u/build/lib/A.o")])
    , Case
        "an output one action binds twice"
        ( run $ do
            obj <- declare Library "A.o"
            action noInputs (Outputs [obj] [obj]) "one"
        )
        (Left [BoundTwice (p "build/u/build/lib/A.o")])
    , Case
        "an output that climbs out of its owner"
        ( run $ do
            obj <- declare Library "../A.o"
            action noInputs (Outputs [obj] []) "ghc"
        )
        (Left [OutsideOwner "../A.o" (p "build/u/build/lib")])
    , Case
        "an output declared absolute"
        ( run $ do
            obj <- declare Library (ghc "A.o")
            action noInputs (Outputs [obj] []) "ghc"
        )
        (Left [OutsideOwner (ghc "A.o") (p "build/u/build/lib")])
    , Case
        "a source under a directory that holds outputs, declared after it"
        ( run $ do
            stale <- source (p "build/u/build/lib/B.o")
            lib <- declare Unit "libHSu.a"
            action noInputs{explicitInputs = [stale]} (Outputs [lib] []) "ar"
        )
        (Left [SourceUnderOutputs (p "build/u/build/lib/B.o") (p "build/u")])
    , Case
        "a source beside the outputs, not under them"
        ( run $ do
            src <- source (p "build/v/A.hs")
            lib <- declare Unit "libHSu.a"
            action noInputs{explicitInputs = [src]} (Outputs [lib] []) "ar"
        )
        (Right [node "ar" [(p "build/u/libHSu.a")] [(p "build/v/A.hs")]])
    , Case
        "GHC options naming its inputs, explicit and implicit, relative to the package"
        ( run $ do
            main' <- source (p "src/Main.hs")
            obj <- source (p "cbits/x.o")
            exe <- declare Unit "bin/u"
            ghcAction root (ghcNaming ["src/Main.hs", "./cbits/x.o"]) noInputs{explicitInputs = [main'], implicitInputs = [obj]} (Outputs [exe] []) "link"
        )
        (Right [(node "link" [(p "build/u/bin/u")] [(p "src/Main.hs")]){nodeImplicitInputs = [(p "cbits/x.o")]}])
    , Case
        "GHC options naming a file that is not an input"
        ( run $ do
            main' <- source (p "src/Main.hs")
            dyndep <- declare Unit "x.dyndep"
            exe <- declare Unit "bin/u"
            action noInputs (Outputs [dyndep] []) "depend"
            ghcAction root (ghcNaming ["src/Main.hs", "src/Other.hs", "build/u/x.dyndep"]) noInputs{explicitInputs = [main'], orderOnlyInputs = [output dyndep]} (Outputs [exe] []) "link"
        )
        ( Left
            [ NotAnInput (p "src/Other.hs") [(p "build/u/bin/u")]
            , NotAnInput (p "build/u/x.dyndep") [(p "build/u/bin/u")]
            ]
        )
    , Case
        "every error, in the order met, the end-of-run checks last"
        ( run $ do
            _ <- declare Library "A.o"
            stale <- source (p "build/u/B.o")
            exe <- declare Unit "bin/u"
            ghcAction root (ghcNaming ["src/Main.hs"]) noInputs{explicitInputs = [stale]} (Outputs [exe, exe] []) "link"
        )
        ( Left
            [ BoundTwice (p "build/u/bin/u")
            , NotAnInput (p "src/Main.hs") [(p "build/u/bin/u"), (p "build/u/bin/u")]
            , NotBound (p "build/u/build/lib/A.o")
            , SourceUnderOutputs (p "build/u/B.o") (p "build/u")
            ]
        )
    ]
