-- | Tests for "Latti.UnitId": the id of each of a set of inputs, which
-- sets one input at a time to a value other than its default, every kind
-- of component, and text that is not ASCII.
--
-- The expected ids are the ones cabal-install's
-- @Distribution.Client.PackageHash@ gave for the same inputs, so a
-- change to the encoding that moves an id fails here. Four build options
-- are not inputs, and their ids are the base's: a static library,
-- profiled shared libraries, library coverage and relocatable.
module Main (main) where

import Control.Monad (unless)
import qualified Data.ByteString.Lazy.Char8 as LBS
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Distribution.Client.HashValue (hashValue)
import Distribution.Compiler
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Compiler (DebugInfoLevel (..), OptimisationLevel (..), ProfDetailLevel (..))
import Distribution.Simple.InstallDirs (toPathTemplate)
import Distribution.System
import Distribution.Types.ComponentId (mkComponentId)
import Distribution.Types.ComponentName
import Distribution.Types.Flag (mkFlagAssignment, mkFlagName)
import Distribution.Types.LibraryName
import qualified Distribution.Types.LocalBuildConfig as LBC
import Distribution.Types.PackageId
import Distribution.Types.PackageName (mkPackageName)
import Distribution.Types.PkgconfigName (mkPkgconfigName)
import Distribution.Types.UnqualComponentName (UnqualComponentName, mkUnqualComponentName)
import Distribution.Types.Version (mkVersion)
import Latti.UnitId
import System.Exit (exitFailure)

main :: IO ()
main = do
    let failures = [(n, want, got) | (n, i) <- cases, let got = prettyShow (hashedComponentId i), Just want <- [lookup n expected], got /= want]
        missing = [n | (n, _) <- cases, n `notElem` map fst expected]
    mapM_ (\(n, want, got) -> putStrLn ("FAIL: " ++ n ++ ": " ++ got ++ ", expected " ++ want)) failures
    mapM_ (\n -> putStrLn ("FAIL: " ++ n ++ ": no expected id")) missing
    unless (null failures && null missing) exitFailure
    putStrLn (show (length cases) ++ " cases passed")

-- | Every build option at cabal's default: a vanilla library and
-- stripped executables, nothing else.
defaults :: LBC.BuildOptions
defaults = LBC.BuildOptions True False False False False False False False False ProfDetailDefault ProfDetailDefault NormalOptimisation NormalDebugInfo False False False True False False False False

base :: UnitIdInputs
base = UnitIdInputs (PackageIdentifier (mkPackageName "foo") (mkVersion [1, 2])) Nothing Nothing mempty mempty (CompilerId GHC (mkVersion [9, 12, 2])) NoAbiTag (Platform X86_64 Linux) mempty [] defaults mempty [] [] [] [] Nothing Nothing

u :: String -> UnqualComponentName
u = mkUnqualComponentName

cases :: [(String, UnitIdInputs)]
cases =
    [("base", base)]
        ++ [("component " ++ prettyShow c, base{inputsComponent = Just c}) | c <- [CLibName LMainLibName, CLibName (LSubLibName (u "inner")), CFLibName (u "f"), CExeName (u "e"), CTestName (u "t"), CBenchName (u "b")]]
        ++ [ ("source", base{inputsSourceHash = Just (hashValue (LBS.pack "tarball"))})
           , ("pkg-config", base{inputsPkgconfigDepends = Set.fromList [mkPkgconfigName "zlib", mkPkgconfigName "gtk+-3.0"]})
           , ("deps", base{inputsDependencies = Set.fromList [mkComponentId "bar-1-0123456789abcdef", mkComponentId "baz-2-e-tool-fedcba9876543210"]})
           , ("abi", base{inputsAbi = AbiTag "abc"})
           , ("platform", base{inputsPlatform = Platform AArch64 OSX})
           , ("windows", base{inputsPlatform = Platform X86_64 Windows})
           , ("flags", base{inputsFlags = mkFlagAssignment [(mkFlagName "a", True), (mkFlagName "b", False)]})
           , ("configure", base{inputsConfigureArgs = ["--with-foo", "x y"]})
           , ("program args", base{inputsProgramArgs = Map.fromList [("ghc", ["-Wall", "-optP-DÉ"]), ("gcc", ["-O"])]})
           , ("lib dirs", base{inputsExtraLibDirs = ["/ü/lib", "/b"]})
           , ("static lib dirs", base{inputsExtraLibDirsStatic = ["/s"]})
           , ("framework dirs", base{inputsExtraFrameworkDirs = ["/f"]})
           , ("include dirs", base{inputsExtraIncludeDirs = ["/i"]})
           , ("prefix", base{inputsProgPrefix = Just (toPathTemplate "pre-")})
           , ("suffix", base{inputsProgSuffix = Just (toPathTemplate "-$version")})
           , ("compiler", base{inputsCompiler = CompilerId GHC (mkVersion [9, 10, 1])})
           ]
        ++ [ ("options " ++ n, base{inputsBuildOptions = o})
           | (n, o) <-
                [ ("vanilla", defaults{LBC.withVanillaLib = False})
                , ("prof-lib", defaults{LBC.withProfLib = True})
                , ("prof-lib-shared", defaults{LBC.withProfLibShared = True})
                , ("shared", defaults{LBC.withSharedLib = True})
                , ("static", defaults{LBC.withStaticLib = True})
                , ("bytecode", defaults{LBC.withBytecodeLib = True})
                , ("dyn-exe", defaults{LBC.withDynExe = True})
                , ("static-exe", defaults{LBC.withFullyStaticExe = True})
                , ("prof-exe", defaults{LBC.withProfExe = True})
                , ("prof-lib-detail", defaults{LBC.withProfLibDetail = ProfDetailAllFunctions})
                , ("prof-exe-detail", defaults{LBC.withProfExeDetail = ProfDetailToplevelFunctions})
                , ("O0", defaults{LBC.withOptimization = NoOptimisation})
                , ("O2", defaults{LBC.withOptimization = MaximumOptimisation})
                , ("g0", defaults{LBC.withDebugInfo = NoDebugInfo})
                , ("g3", defaults{LBC.withDebugInfo = MaximalDebugInfo})
                , ("ghci", defaults{LBC.withGHCiLib = True})
                , ("split-sections", defaults{LBC.splitSections = True})
                , ("split-objs", defaults{LBC.splitObjs = True})
                , ("strip-exes", defaults{LBC.stripExes = False})
                , ("strip-libs", defaults{LBC.stripLibs = True})
                , ("exe-coverage", defaults{LBC.exeCoverage = True})
                , ("lib-coverage", defaults{LBC.libCoverage = True})
                , ("relocatable", defaults{LBC.relocatable = True})
                ]
           ]

-- | The ids cabal-install's code gave.
expected :: [(String, String)]
expected =
    [ ("base", "foo-1.2-290f446ec5ba6bf8")
    , ("component lib", "foo-1.2-d8e6c8cf7de2c3f4")
    , ("component lib:inner", "foo-1.2-l-inner-1f6b01ece18bd977")
    , ("component flib:f", "foo-1.2-f-f-0eb217438cf01c2f")
    , ("component exe:e", "foo-1.2-e-e-3f55b6b027e8bd82")
    , ("component test:t", "foo-1.2-t-t-00222c8733efb9c0")
    , ("component bench:b", "foo-1.2-b-b-4c05126e36fa094d")
    , ("source", "foo-1.2-50a509230317fee7")
    , ("pkg-config", "foo-1.2-f42fa8816671d039")
    , ("deps", "foo-1.2-0b27f1845a490300")
    , ("abi", "foo-1.2-a78a1571095abbad")
    , ("platform", "foo-1.2-12567d25e5cb3862")
    , ("windows", "foo-1.2-46d0afef98aec6f8")
    , ("flags", "foo-1.2-e4c5eb41e6db0652")
    , ("configure", "foo-1.2-dc7ee0d9a385ee35")
    , ("program args", "foo-1.2-60b2a14a771d629b")
    , ("lib dirs", "foo-1.2-4cdd6403c94babc0")
    , ("static lib dirs", "foo-1.2-66254bbf6bc6543a")
    , ("framework dirs", "foo-1.2-a612b70cf100dd20")
    , ("include dirs", "foo-1.2-f77394550d158ce1")
    , ("prefix", "foo-1.2-862c622155be5aa3")
    , ("suffix", "foo-1.2-77f8016493b23b8e")
    , ("compiler", "foo-1.2-a614126f36a2654a")
    , ("options vanilla", "foo-1.2-19e73d33cf28ef68")
    , ("options prof-lib", "foo-1.2-8bb31815e316c9cb")
    , ("options prof-lib-shared", "foo-1.2-290f446ec5ba6bf8")
    , ("options shared", "foo-1.2-a07353183e078246")
    , ("options static", "foo-1.2-290f446ec5ba6bf8")
    , ("options bytecode", "foo-1.2-d846f1b4ddb3a92a")
    , ("options dyn-exe", "foo-1.2-0a3bd767ecdeecce")
    , ("options static-exe", "foo-1.2-797aeb33a9155993")
    , ("options prof-exe", "foo-1.2-2de334d627b1361b")
    , ("options prof-lib-detail", "foo-1.2-796dc6ad8b3478eb")
    , ("options prof-exe-detail", "foo-1.2-274bbec7490f3f0e")
    , ("options O0", "foo-1.2-998ee86a30e041c4")
    , ("options O2", "foo-1.2-60f4e2be490b7bab")
    , ("options g0", "foo-1.2-25fb076642d8d744")
    , ("options g3", "foo-1.2-4840d6cff26b7124")
    , ("options ghci", "foo-1.2-211b08776dbdb2c8")
    , ("options split-sections", "foo-1.2-26387d7dc445ac28")
    , ("options split-objs", "foo-1.2-fc9536424180ac6d")
    , ("options strip-exes", "foo-1.2-ea34492e843268c7")
    , ("options strip-libs", "foo-1.2-5acf8a20512d9c96")
    , ("options exe-coverage", "foo-1.2-fc51f606697629ba")
    , ("options lib-coverage", "foo-1.2-290f446ec5ba6bf8")
    , ("options relocatable", "foo-1.2-290f446ec5ba6bf8")
    ]
