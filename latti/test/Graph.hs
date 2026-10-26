-- | Tests for "Latti.Analysis.Graph": the nodes an analysis makes, with
-- their paths rooted, and one case per check the constructor makes. The
-- layout is absolute on either platform; a node's paths are rooted, so
-- they compare the same on both.
module Main (main) where

import Control.Monad (unless)
import Distribution.Simple.Program.GHC (GhcOptions (..))
import Distribution.Utils.NubList (toNubListR)
import Distribution.Utils.Path (makeSymbolicPath)
import Latti.Analysis.Graph
import Latti.Path
import System.Exit (exitFailure)
import System.FilePath ((</>))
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

-- | The project (the package's sources), a unit, its library, below the
-- unit's directory, and the compiler's installation.
data Root = Project | Unit | Library | Installation
    deriving (Eq, Ord, Show)

layout :: Layout Root
layout root = case root of
    Project -> top </> "p"
    Unit -> top </> "p" </> "build" </> "u"
    Library -> top </> "p" </> "build" </> "u" </> "build" </> "lib"
    Installation -> top </> "ghc"
  where
    top = if os == "mingw32" then "C:\\" else "/"

-- | A path below a root, spelled with @/@.
at :: Root -> FilePath -> Rooted Root
at root path = either (error . show) (Rooted root) (relPath path)

run :: Analysis Root String a -> Either [AnalysisError Root] [Node Root String]
run = fmap snd . runAnalysis layout

node :: String -> [Rooted Root] -> [Rooted Root] -> Node Root String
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
            obj <- declare (at Library "A.o")
            lib <- declare (at Unit "libHSu.a")
            action noInputs{explicitInputs = [output obj]} (Outputs [lib] []) "ar"
            src <- source (at Project "src/A.hs")
            action noInputs{explicitInputs = [src]} (Outputs [obj] []) "ghc"
        )
        ( Right
            [ node "ar" [at Unit "libHSu.a"] [at Library "A.o"]
            , node "ghc" [at Library "A.o"] [at Project "src/A.hs"]
            ]
        )
    , Case
        "every kind of input and output, in its place"
        ( run $ do
            hi <- declare (at Library "A.hi")
            obj <- declare (at Library "A.o")
            dyndep <- declare (at Library "modules.dyndep")
            src <- source (at Project "src/A.hs")
            db <- source (at Installation "lib/package.conf.d/package.cache")
            action noInputs (Outputs [dyndep] []) "depend"
            action
                Inputs{explicitInputs = [src], implicitInputs = [db], orderOnlyInputs = [output dyndep], dyndepInput = Just (output dyndep)}
                (Outputs [obj] [hi])
                "ghc"
        )
        ( Right
            [ node "depend" [at Library "modules.dyndep"] []
            , Node
                { nodeOutputs = [at Library "A.o"]
                , nodeImplicitOutputs = [at Library "A.hi"]
                , nodeInputs = [at Project "src/A.hs"]
                , nodeImplicitInputs = [at Installation "lib/package.conf.d/package.cache"]
                , nodeOrderOnly = [at Library "modules.dyndep"]
                , nodeDyndep = Just (at Library "modules.dyndep")
                , nodePayload = "ghc"
                }
            ]
        )
    , Case
        "a declared output no action binds"
        (run (declare (at Library "A.o")))
        (Left [NotBound (at Library "A.o")])
    , Case
        "an output two actions bind"
        ( run $ do
            obj <- declare (at Library "A.o")
            action noInputs (Outputs [obj] []) "one"
            action noInputs (Outputs [] [obj]) "two"
        )
        (Left [BoundTwice (at Library "A.o")])
    , Case
        "an output one action binds twice"
        ( run $ do
            obj <- declare (at Library "A.o")
            action noInputs (Outputs [obj] [obj]) "one"
        )
        (Left [BoundTwice (at Library "A.o")])
    , Case
        "a source rooted elsewhere that names a place under an owner"
        ( run $ do
            stale <- source (at Project "build/u/build/lib/B.o")
            lib <- declare (at Unit "libHSu.a")
            action noInputs{explicitInputs = [stale]} (Outputs [lib] []) "ar"
        )
        (Left [SourceUnderOutputs (at Project "build/u/build/lib/B.o") Unit])
    , Case
        "a source rooted at an owner"
        ( run $ do
            stale <- source (at Unit "B.o")
            lib <- declare (at Unit "libHSu.a")
            action noInputs{explicitInputs = [stale]} (Outputs [lib] []) "ar"
        )
        (Left [SourceUnderOutputs (at Unit "B.o") Unit])
    , Case
        "a candidate under an owner, which may be written or not"
        ( run $ do
            c <- candidate (at Unit "build/A.chs.c")
            obj <- declare (at Unit "build/A.chs.o")
            action noInputs{explicitInputs = [c]} (Outputs [obj] []) "cc"
        )
        (Right [node "cc" [at Unit "build/A.chs.o"] [at Unit "build/A.chs.c"]])
    , Case
        "a source beside the outputs, not under them"
        ( run $ do
            src <- source (at Project "build/v/A.hs")
            lib <- declare (at Unit "libHSu.a")
            action noInputs{explicitInputs = [src]} (Outputs [lib] []) "ar"
        )
        (Right [node "ar" [at Unit "libHSu.a"] [at Project "build/v/A.hs"]])
    , Case
        "GHC options naming its inputs, explicit and implicit, relative to the package"
        ( run $ do
            main' <- source (at Project "src/Main.hs")
            obj <- declare (at Library "x.o")
            exe <- declare (at Unit "bin/u")
            action noInputs (Outputs [obj] []) "cc"
            ghcAction (at Project "") (ghcNaming ["src/Main.hs", "./build/u/build/lib/x.o"]) noInputs{explicitInputs = [main'], implicitInputs = [output obj]} (Outputs [exe] []) "link"
        )
        ( Right
            [ node "cc" [at Library "x.o"] []
            , (node "link" [at Unit "bin/u"] [at Project "src/Main.hs"]){nodeImplicitInputs = [at Library "x.o"]}
            ]
        )
    , Case
        "GHC options naming a file that is not an input"
        ( run $ do
            main' <- source (at Project "src/Main.hs")
            dyndep <- declare (at Unit "x.dyndep")
            exe <- declare (at Unit "bin/u")
            action noInputs (Outputs [dyndep] []) "depend"
            ghcAction (at Project "") (ghcNaming ["src/Main.hs", "src/Other.hs", "build/u/x.dyndep"]) noInputs{explicitInputs = [main'], orderOnlyInputs = [output dyndep]} (Outputs [exe] []) "link"
        )
        ( Left
            [ NotAnInput (resolve layout (at Project "src/Other.hs")) [at Unit "bin/u"]
            , NotAnInput (resolve layout (at Unit "x.dyndep")) [at Unit "bin/u"]
            ]
        )
    , Case
        "every error, in the order met, the end-of-run checks last"
        ( run $ do
            _ <- declare (at Library "A.o")
            stale <- source (at Unit "B.o")
            exe <- declare (at Unit "bin/u")
            ghcAction (at Project "") (ghcNaming ["src/Main.hs"]) noInputs{explicitInputs = [stale]} (Outputs [exe, exe] []) "link"
        )
        ( Left
            [ BoundTwice (at Unit "bin/u")
            , NotAnInput (resolve layout (at Project "src/Main.hs")) [at Unit "bin/u", at Unit "bin/u"]
            , NotBound (at Library "A.o")
            , SourceUnderOutputs (at Unit "B.o") Unit
            ]
        )
    ]
