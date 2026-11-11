-- | Tests for "DesugarBuildTools", the rewrite description-differential
-- applies to @Cabal-syntax@'s description to compare it with the package
-- model's: one case per way a legacy @build-tools@ entry is translated or
-- kept, each a small @.cabal@ file. A case lists every 'BuildInfo' of the description, in the
-- order 'traverseBuildInfos' visits them (each component's tree, root
-- first, then its branches), as its @build-tool-depends@ and @build-tools@
-- after the rewrite.
module Main (main) where

import Control.Monad (unless)
import Data.ByteString.Char8 qualified as B8
import Distribution.Compat.Lens (toListOf)
import Distribution.PackageDescription.Flat (parseGenericPackageDescriptionMaybe)
import Distribution.Pretty (prettyShow)
import Distribution.Types.BuildInfo (BuildInfo (..))
import Distribution.Types.BuildInfo.Lens (traverseBuildInfos)
import Distribution.Types.GenericPackageDescription (GenericPackageDescription)
import DesugarBuildTools (desugarBuildTools)
import System.Exit (exitFailure)

main :: IO ()
main = do
    results <- mapM runCase cases
    let failures = length (filter not results)
    unless (failures == 0) $ do
        putStrLn (show failures ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

data Case = Case
    { caseName :: String
    , caseBody :: [String]
    -- ^ the stanzas, after a header naming the package @foo@
    , caseExpected :: [([String], [String])]
    -- ^ each 'BuildInfo': its @build-tool-depends@, its @build-tools@
    }

cases :: [Case]
cases =
    [ Case
        "an executable of the package"
        [ "library"
        , "  build-tools: gen >= 1"
        , "executable gen"
        , "  main-is: Main.hs"
        ]
        [(["foo:gen >=1"], []), ([], [])]
    , Case
        "a known tool"
        [ "library"
        , "  build-tools: happy, alex ^>= 3.5"
        ]
        [(["happy:happy", "alex:alex ^>=3.5"], [])]
    , Case
        "a program on the PATH stays"
        [ "library"
        , "  build-tools: perl, happy"
        ]
        [(["happy:happy"], ["perl >=0"])]
    , Case
        "after what build-tool-depends lists, repeats kept"
        [ "library"
        , "  build-tool-depends: tasty-discover:tasty-discover, happy:happy"
        , "  build-tools: happy"
        ]
        [(["tasty-discover:tasty-discover", "happy:happy", "happy:happy"], [])]
    , Case
        "in a conditional branch"
        [ "flag gen"
        , "  default: False"
        , "library"
        , "  build-tools: c2hs"
        , "  if flag(gen)"
        , "    build-tools: alex, m4"
        ]
        [(["c2hs:c2hs"], []), (["alex:alex"], ["m4 >=0"])]
    , Case
        "an own executable wins over a known tool"
        [ "library"
        , "  build-tools: happy"
        , "executable happy"
        , "  main-is: Main.hs"
        ]
        [(["foo:happy"], []), ([], [])]
    , Case
        "an own executable that is not buildable, or is conditional, still counts"
        [ "flag tools"
        , "  default: False"
        , "library"
        , "  build-tools: gen"
        , "executable gen"
        , "  main-is: Main.hs"
        , "  if !flag(tools)"
        , "    buildable: False"
        ]
        [(["foo:gen"], []), ([], []), ([], [])]
    , Case
        "every kind of component"
        [ "library inner"
        , "  build-tools: alex"
        , "foreign-library ffi"
        , "  type: native-shared"
        , "  build-tools: hsc2hs"
        , "test-suite spec"
        , "  type: exitcode-stdio-1.0"
        , "  main-is: Spec.hs"
        , "  build-tools: hspec-discover"
        , "benchmark bench"
        , "  type: exitcode-stdio-1.0"
        , "  main-is: Bench.hs"
        , "  build-tools: cpphs"
        ]
        [ (["alex:alex"], [])
        , (["hsc2hs:hsc2hs"], [])
        , (["hspec-discover:hspec-discover"], [])
        , (["cpphs:cpphs"], [])
        ]
    ]

runCase :: Case -> IO Bool
runCase c = case parseGenericPackageDescriptionMaybe (B8.pack (unlines (header ++ caseBody c))) of
    Nothing -> report ["does not parse"]
    Just gpd
        | once /= caseExpected c -> report ["expected " ++ show (caseExpected c), "got      " ++ show once]
        | twice /= once -> report ["not idempotent: a second rewrite gives " ++ show twice]
        | otherwise -> pure True
      where
        once = fieldsOf (desugarBuildTools gpd)
        twice = fieldsOf (desugarBuildTools (desugarBuildTools gpd))
  where
    header = ["cabal-version: 2.4", "name: foo", "version: 1"]
    report ls = do
        putStrLn ("FAIL " ++ caseName c)
        mapM_ (putStrLn . ("  " ++)) ls
        pure False

fieldsOf :: GenericPackageDescription -> [([String], [String])]
fieldsOf gpd =
    [ (map prettyShow (buildToolDepends bi), map prettyShow (buildTools bi))
    | bi <- toListOf traverseBuildInfos gpd
    ]
