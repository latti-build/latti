{-# LANGUAGE OverloadedStrings #-}

-- | The check of "Latti.PackageDescription": every @.cabal@ file of a
-- corpus configured by the package model and rendered as Cabal's
-- 'PackageDescription', against what @finalizePD@ makes of
-- @Cabal-syntax@'s reading of the same file with the legacy @build-tools@
-- rewritten as the model reads them ("DesugarBuildTools"), for several
-- platforms, compilers and flag assignments. Every field the model holds
-- is compared, in order: components, modules and dependencies.
--
-- A file @Cabal-syntax@ refuses and the model reads is no disagreement,
-- nor one the model refuses by a rule of its own (DESIGN.md §2). A file
-- both read and configure differently is one.
module Main (main) where

import Control.DeepSeq (force)
import Control.Exception (ErrorCall (..), evaluate, try)
import Control.Monad (forM_, unless, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import qualified Data.ByteString.Short as SBS
import Data.IORef
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, sort)
import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe)
import qualified Data.Set as Set
import System.Directory (doesDirectoryExist, doesFileExist, listDirectory)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.FilePath (takeDirectory, (</>))
import Text.Read (readMaybe)

import Distribution.Compiler (AbiTag (NoAbiTag), CompilerFlavor (GHC), CompilerId (..), PerCompilerFlavor (..), unknownCompilerInfo)
import Distribution.Package (PackageIdentifier (..), unPackageName)
import qualified Distribution.PackageDescription as C
import Distribution.PackageDescription.Configuration (finalizePD)
import Distribution.PackageDescription.Flat (parseGenericPackageDescription, runParseResult)
import Distribution.PackageDescription.Quirks (patchQuirks)
import Distribution.Pretty (prettyShow)
import Distribution.Solver.Types.OptionalStanza (OptionalStanza (..), enableStanzas, optStanzaSetFromList)
import qualified Distribution.System as C
import qualified Distribution.Types.Component as C
import Distribution.Types.DependencySatisfaction (DependencySatisfaction (Satisfied))
import Distribution.Types.Flag (FlagAssignment, mkFlagAssignment, unFlagAssignment)
import Distribution.Utils.Generic (toUTF8BS)
import Distribution.Utils.Path (SymbolicPathX, getSymbolicPath, unsafeMakeSymbolicPath)
import qualified Distribution.Version as C

import DesugarBuildTools (desugarBuildTools)
import Latti.Lock (HackagePin (..), Lock (..), LockedPackage (..), LockedSource (..), parseLock, sha256)
import Latti.Package
import Latti.Package.Configure (ConfigureError (..), Validation (..))
import Latti.Package.Parse (readPackage)
import Latti.Package.Path (packagePath, searchDir, sourceFile)
import Latti.PackageDescription

main :: IO ()
main = do
    args <- getArgs
    case options args of
        Nothing -> do
            putStrLn "usage: description-differential [--lock LOCK --tar INDEX | --tar INDEX] [DIR-OR-FILE...]"
            exitFailure
        Just (lockFile, tarFile, roots) -> do
            fromIndex <- case (lockFile, tarFile) of
                (Just l, Just t) -> pinned l t
                (Nothing, Just t) -> map (\(n, b) -> (n, b, [])) . filter ((".cabal" `isSuffixOf`) . fst) . tarEntries <$> BL.readFile t
                (_, Nothing) -> pure []
            local <- case lockFile of
                Just l -> workspace l
                Nothing -> pure []
            forM_ roots $ \r -> do
                exists <- (||) <$> doesDirectoryExist r <*> doesFileExist r
                unless exists $ putStrLn (r ++ ": no such file or directory") >> exitFailure
            files <- concat <$> mapM collect roots
            fromFiles <- mapM (\f -> (\b -> (f, b, [])) <$> B.readFile f) files
            run (local ++ fromIndex ++ fromFiles)

options :: [String] -> Maybe (Maybe FilePath, Maybe FilePath, [FilePath])
options = go (Nothing, Nothing, [])
  where
    go (l, t, rs) args = case args of
        "--lock" : f : rest -> go (Just f, t, rs) rest
        "--tar" : f : rest -> go (l, Just f, rs) rest
        o : _ | "--" `isPrefixOf` o -> Nothing
        r : rest -> go (l, t, rs ++ [r]) rest
        []
            | Just _ <- l, Nothing <- t -> Nothing
            | Nothing <- l, Nothing <- t, null rs -> Nothing
            | otherwise -> Just (l, t, rs)

-- | A file to check: its name, its bytes, and flag assignments to
-- configure it with beyond the usual ones (a lock's).
type Entry = (String, B.ByteString, [FlagAssignment])

-- | The Hackage packages a lock pins, each at its revision in the index,
-- configured also with the flags the lock assigns. A revision whose hash
-- is not the lock's is an error.
pinned :: FilePath -> FilePath -> IO [Entry]
pinned lockFile tarFile = do
    lock <- readLock lockFile
    index <- BL.readFile tarFile
    let wanted =
            Map.fromList
                [ (unPackageName name ++ "/" ++ prettyShow v ++ "/" ++ unPackageName name ++ ".cabal", (pin, lpFlags p))
                | (PackageIdentifier name v, p) <- Map.toList (lockPackages lock)
                , SourceHackage pin <- [lpSource p]
                ]
        -- Every revision of each, in the order of the index.
        revisions = Map.fromListWith (flip (++)) [(n, [b]) | (n, b) <- tarEntries index, n `Map.member` wanted]
    flip mapM (Map.toList wanted) $ \(n, (pin, flags)) -> case drop (hpRevision pin) (Map.findWithDefault [] n revisions) of
        b : _
            | sha256 b == hpCabalHash pin -> pure (n ++ " revision " ++ show (hpRevision pin), b, [flags])
        _ -> do
            putStrLn (n ++ ": revision " ++ show (hpRevision pin) ++ " with the lock's hash is not in the index")
            exitFailure

-- | The workspace packages of a lock, from the directory it is in,
-- configured also with the flags the lock assigns.
workspace :: FilePath -> IO [Entry]
workspace lockFile = do
    lock <- readLock lockFile
    let root = takeDirectory lockFile
    concat
        <$> mapM
            ( \(PackageIdentifier name _, p) -> case lpSource p of
                SourcePath dir -> do
                    let f = root </> dir </> (unPackageName name ++ ".cabal")
                    b <- B.readFile f
                    pure [(f, b, [lpFlags p])]
                _ -> pure []
            )
            (Map.toList (lockPackages lock))

readLock :: FilePath -> IO Lock
readLock f = do
    bytes <- B.readFile f
    case parseLock bytes of
        Right lock -> pure lock
        Left _ -> putStrLn (f ++ ": not a lock latti reads") >> exitFailure

-------------------------------------------------------------------------------
-- Verdicts
-------------------------------------------------------------------------------

-- | Each file compared, the disagreements and the files a rule of the
-- model's refuses shown, a count of each verdict, and a count of the
-- files that use each field the model does not hold.
run :: [Entry] -> IO ()
run entries = do
    tally <- newIORef (Map.empty :: Map.Map String Int)
    unheldCounts <- newIORef (Map.empty :: Map.Map String Int)
    shown <- newIORef (Map.empty :: Map.Map String Int)
    forM_ entries $ \(name, bytes, extra) -> do
        (v, detail, fields) <- compareFile extra bytes
        modifyIORef' tally (Map.insertWith (+) v 1)
        forM_ fields $ \f -> modifyIORef' unheldCounts (Map.insertWith (+) f 1)
        when (v /= same) $ do
            n <- Map.findWithDefault 0 v <$> readIORef shown
            when (n < 12) $ do
                modifyIORef' shown (Map.insertWith (+) v 1)
                putStrLn (v ++ ": " ++ name)
                mapM_ (putStrLn . ("  " ++)) detail
    counts <- readIORef tally
    putStrLn ""
    forM_ (Map.toList counts) $ \(v, n) -> putStrLn ("  " ++ v ++ ": " ++ show n)
    fields <- readIORef unheldCounts
    unless (Map.null fields) $ do
        putStrLn ""
        putStrLn "  files with a field the model does not hold, which the description leaves out:"
        forM_ (Map.toList fields) $ \(f, n) -> putStrLn ("    " ++ f ++ ": " ++ show n)
    unless (all (`Map.notMember` counts) disagreements) exitFailure

same :: String
same = "same"

disagreements :: [String]
disagreements = ["DIFFERENT", "REFUSED BY THE MODEL", "NOT CONFIGURED BY THE MODEL"]

-- | How a file compares, the detail to show, and the fields it has that
-- the model does not hold.
compareFile :: [FlagAssignment] -> B.ByteString -> IO (String, [String], [String])
compareFile extra bytes =
    case (cabalResult, readPackage modelBytes) of
        (Right gpd, Success pkg) -> do
            (v, d, fs) <- compareConfigured extra (desugarBuildTools gpd) pkg
            pure (if patched && v `notElem` disagreements then "patched by Cabal-syntax, then " ++ v else v, d, fs)
        (Right _, Failure errs)
            | patched -> pure ("patched by Cabal-syntax, refused by the model", [], [])
            | otherwise -> pure (refusal (NonEmpty.toList errs))
        (Left _, Success _) -> pure ("refused by Cabal-syntax, read by the model", [], [])
        (Left _, Failure _) -> pure ("refused by both", [], [])
  where
    cabalResult = snd (runParseResult (parseGenericPackageDescription bytes))
    -- A published file Cabal-syntax reads only after patching it, by its
    -- checksum: the model is given the patched file, so that the two are
    -- compared on what cabal reads.
    (patched, modelBytes) = patchQuirks bytes
    refusal errs = case [e | e <- errs, null (rule e)] of
        [] -> (concat (take 1 (concatMap rule errs)), errs, [])
        others -> ("REFUSED BY THE MODEL", map (take 300) (take 4 others), [])
    rule :: String -> [String]
    rule e
        | "is outside the package" `isInfixOf` e = ["refused by the model's path rule"]
        | "more than one " `isPrefixOf` e && " named " `isInfixOf` e = ["refused by the model: two components of a kind with one name"]
        -- A file that is not UTF-8, which the model refuses by design
        -- (DESIGN.md §14).
        | ": not UTF-8" `isSuffixOf` e = ["refused by the model: not UTF-8"]
        | otherwise = []

-- | The platforms and compilers configured for, whether every flag is the
-- opposite of its default, and whether test suites and benchmarks are
-- enabled. 'finalizePD' takes the last but does not act on it when every
-- dependency is satisfiable; it is varied to show that.
environments :: [(C.Platform, C.Version, Bool, Bool)]
environments =
    [ (C.Platform C.X86_64 C.Linux, C.mkVersion [9, 12, 2], False, True)
    , (C.Platform C.X86_64 C.Windows, C.mkVersion [9, 6, 7], True, False)
    , (C.Platform C.AArch64 C.OSX, C.mkVersion [8, 10, 7], False, False)
    , (C.Platform C.I386 C.FreeBSD, C.mkVersion [7, 10, 3], True, True)
    ]

-- | The description made by the shim and by 'finalizePD' in each
-- environment: those above, and on the first platform each automatic
-- flag flipped alone and each extra assignment. The verdict is the first
-- disagreement, or else the first difference a known rule accounts for.
compareConfigured :: [FlagAssignment] -> C.GenericPackageDescription -> Package -> IO (String, [String], [String])
compareConfigured extra gpd pkg = do
    results <- mapM one assignments
    let disagreeing = [r | r@(v, _) <- results, v `elem` disagreements]
        known = [r | r@(v, _) <- results, v /= same]
        first = case disagreeing ++ known of
            r : _ -> r
            [] -> (same, [])
    unheldFields <- unheldOf
    pure (fst first, snd first, unheldFields)
  where
    declared = C.genPackageFlags gpd
    negated = mkFlagAssignment [(C.flagName f, not (C.flagDefault f)) | f <- declared]
    linux = C.Platform C.X86_64 C.Linux
    ghc = C.mkVersion [9, 12, 2]
    assignments =
        [(p, c, if neg then negated else mempty, stanzas) | (p, c, neg, stanzas) <- environments]
            ++ [(linux, ghc, mkFlagAssignment [(C.flagName f, not (C.flagDefault f))], True) | f <- declared, not (C.flagManual f)]
            ++ [(linux, ghc, a, True) | a <- extra]
    finalized (platform, compiler, flags, stanzas) =
        finalizePD flags (enableStanzas (optStanzaSetFromList [s | stanzas, s <- [TestStanzas, BenchStanzas]])) (const Satisfied) platform (unknownCompilerInfo (CompilerId GHC compiler) NoAbiTag) [] gpd
    -- The description, or what finalizePD says is missing, or the error
    -- it calls.
    finalizedIO :: (C.Platform, C.Version, FlagAssignment, Bool) -> IO (Either String (Either String C.PackageDescription))
    finalizedIO env = do
        r <- try (evaluate (either (Left . show) (\(pd, _) -> let pd' = force pd in pd' `seq` Right pd') (finalized env)))
        pure (either (\(ErrorCall e) -> Left e) Right r)
    unheldOf = case assignments of
        env : _ -> do
            r <- finalizedIO env
            pure $ case r of
                Right (Right pd) -> unheld pd
                _ -> []
        [] -> pure []
    one env@(platform, compiler, flags, _) = do
        let label = prettyShow platform ++ " ghc-" ++ prettyShow compiler ++ " " ++ showFlags flags
        cabal <- finalizedIO env
        let model = toPackageDescription <$> configurePackage (environmentFor platform (CompilerId GHC compiler) flags pkg) pkg
        pure $ case (cabal, model) of
            (Left e, Success _) -> ("refused by finalizePD, configured by the model", [label, take 300 e])
            (Left e, Failure _) -> ("refused by finalizePD and by the model", [label, take 300 e])
            (Right (Left missing), _) -> ("DIFFERENT", [label, "finalizePD: missing " ++ missing])
            (Right (Right _), Failure errs)
                | all (isMain . snd) (NonEmpty.toList errs) -> ("configured: main-is outside the package", [label, show (NonEmpty.head errs)])
                | otherwise -> ("NOT CONFIGURED BY THE MODEL", label : map show (take 4 (NonEmpty.toList errs)))
            (Right (Right expected), Success actual) -> verdict label (held expected) actual
    isMain e = case e of
        MainOutsidePackage _ -> True
        _ -> False
    showFlags flags = unwords [(if b then "+" else "-") ++ C.unFlagName f | (f, b) <- unFlagAssignment flags]

-- | The verdict on two descriptions: the same; or the same once a known
-- difference is taken out, each tried in turn; or different, with the
-- fields that differ.
verdict :: String -> C.PackageDescription -> C.PackageDescription -> (String, [String])
verdict label expected actual = go rules
  where
    go [] = ("DIFFERENT", label : take 8 (differences (describe expected) (describe actual)))
    go ((name, normal) : rest)
        | describe (normal expected) == describe (normal actual) = (name, if name == same then [] else label : take 4 (differences (describe expected) (describe actual)))
        | otherwise = go rest
    -- Each rule with the ones before it.
    rules = scanl1 (\(_, f) (n, g) -> (n, g . f)) known
    known =
        [ (same, id)
        , ("same, but for a value repeated within one block", unrepeat)
        , ("same, but for how a path is spelled", respell)
        , ("same, but for the order of extensions from extensions and default-extensions", sortExtensions)
        , ("same, but for how the ranges of a dependency named in several blocks associate", reassociate)
        ]

differences :: [(String, String)] -> [(String, String)] -> [String]
differences a b
    | map fst a /= map fst b = ["fields: " ++ take 600 (show (map fst a)), "     /= " ++ take 600 (show (map fst b))]
    | otherwise =
        concat
            [ ["  " ++ name ++ ": cabal " ++ take 500 x, "  " ++ replicate (length name) ' ' ++ "  shim  " ++ take 500 y]
            | ((name, x), (_, y)) <- zip a b
            , x /= y
            ]

-------------------------------------------------------------------------------
-- The fields compared
-------------------------------------------------------------------------------

-- | The fields the model holds, each by its name and its value shown, the
-- package's first and then each component's in order.
describe :: C.PackageDescription -> [(String, String)]
describe pd =
    [ ("package", prettyShow (C.package pd))
    , ("cabal-version", show (C.specVersion pd))
    , ("build-type", show (C.buildType pd))
    , ("setup-depends", show (C.setupBuildInfo pd))
    , ("data-files", show (C.dataFiles pd))
    , ("data-dir", show (C.dataDir pd))
    , ("license", show (C.licenseRaw pd))
    , ("copyright", show (C.copyright pd))
    , ("maintainer", show (C.maintainer pd))
    , ("author", show (C.author pd))
    , ("stability", show (C.stability pd))
    , ("homepage", show (C.homepage pd))
    , ("package-url", show (C.pkgUrl pd))
    , ("synopsis", show (C.synopsis pd))
    , ("description", show (C.description pd))
    , ("category", show (C.category pd))
    , -- As its readers read it: the lock and the Ninja export as an
      -- integer, the plan JSON as a floating-point number.
      ("x-revision", show (revision :: Int, revision :: Double))
    , ("components", show (map C.componentName (C.pkgComponents pd)))
    ]
        ++ concatMap component (C.pkgComponents pd)
  where
    revision :: Read a => Num a => a
    revision = fromMaybe 0 (readMaybe =<< lookup "x-revision" (C.customFieldsPD pd))
    component c =
        [(prettyShow (C.componentName c) ++ " " ++ n, v) | (n, v) <- own c ++ buildInfo (C.componentBuildInfo c)]
    own c = case c of
        C.CLib lib ->
            [ ("name", show (C.libName lib))
            , ("exposed-modules", show (C.exposedModules lib))
            , ("reexported-modules", show (C.reexportedModules lib))
            , ("signatures", show (C.signatures lib))
            , ("visibility", show (C.libVisibility lib))
            , ("exposed", show (C.libExposed lib))
            ]
        C.CExe exe -> [("name", show (C.exeName exe)), ("main-is", show (C.modulePath exe))]
        C.CTest t -> [("name", show (C.testName t)), ("type", show (testInterface (C.testInterface t)))]
        C.CBench b -> [("name", show (C.benchmarkName b)), ("type", show (C.benchmarkInterface b))]
        C.CFLib f -> [("name", show (C.foreignLibName f))]
    -- The model does not hold a detailed-0.9 suite's test-module, and
    -- latti refuses to build such a suite either way.
    testInterface i = case i of
        C.TestSuiteLibV09 v _ -> C.TestSuiteUnsupported (C.TestTypeLib v)
        _ -> i
    buildInfo bi =
        [ ("buildable", show (C.buildable bi))
        , ("build-tool-depends", show (C.buildToolDepends bi))
        , -- What the legacy field names that is no executable: what
          -- DesugarBuildTools leaves there.
          ("build-tools", show (C.buildTools bi))
        , ("cpp-options", show (C.cppOptions bi))
        , ("asm-options", show (C.asmOptions bi))
        , ("cmm-options", show (C.cmmOptions bi))
        , ("cc-options", show (C.ccOptions bi))
        , ("cxx-options", show (C.cxxOptions bi))
        , ("ld-options", show (C.ldOptions bi))
        , ("hsc2hs-options", show (C.hsc2hsOptions bi))
        , ("pkgconfig-depends", show (C.pkgconfigDepends bi))
        , ("frameworks", show (C.frameworks bi))
        , ("extra-framework-dirs", show (C.extraFrameworkDirs bi))
        , ("asm-sources", show (C.asmSources bi))
        , ("cmm-sources", show (C.cmmSources bi))
        , ("c-sources", show (C.cSources bi))
        , ("cxx-sources", show (C.cxxSources bi))
        , ("hs-source-dirs", show (C.hsSourceDirs bi))
        , ("other-modules", show (C.otherModules bi))
        , ("virtual-modules", show (C.virtualModules bi))
        , ("autogen-modules", show (C.autogenModules bi))
        , ("default-language", show (C.defaultLanguage bi))
        , -- The readers take the legacy extensions and the default ones
          -- together, as GHC is given them.
          ("extensions", show (C.usedExtensions bi))
        , ("extra-libraries", show (C.extraLibs bi))
        , ("extra-libraries-static", show (C.extraLibsStatic bi))
        , ("extra-ghci-libraries", show (C.extraGHCiLibs bi))
        , ("extra-bundled-libraries", show (C.extraBundledLibs bi))
        , ("extra-library-flavours", show (C.extraLibFlavours bi))
        , ("extra-dynamic-library-flavours", show (C.extraDynLibFlavours bi))
        , ("extra-lib-dirs", show (C.extraLibDirs bi))
        , ("extra-lib-dirs-static", show (C.extraLibDirsStatic bi))
        , ("include-dirs", show (C.includeDirs bi))
        , ("includes", show (C.includes bi))
        , ("autogen-includes", show (C.autogenIncludes bi))
        , ("install-includes", show (C.installIncludes bi))
        , ("ghc-options", show (ghc (C.options bi)))
        , ("ghc-prof-options", show (ghc (C.profOptions bi)))
        , ("ghc-shared-options", show (ghc (C.sharedOptions bi)))
        , ("ghc-prof-shared-options", show (ghc (C.profSharedOptions bi)))
        , ("build-depends", show (C.targetBuildDepends bi))
        , ("mixins", show (C.mixins bi))
        ]
    ghc (PerCompilerFlavor g _) = g

-- | The description without what the model does not hold: no foreign
-- libraries.
held :: C.PackageDescription -> C.PackageDescription
held pd = pd{C.foreignLibs = []}

-- | The fields of a description the model does not hold, where the
-- description has them, by name.
unheld :: C.PackageDescription -> [String]
unheld pd =
    concat
        [ ["foreign-library" | not (null (C.foreignLibs pd))]
        , ["x- fields of the package, but x-revision" | any ((/= "x-revision") . fst) (C.customFieldsPD pd)]
        , ["scope: private" | any ((/= C.ExecutablePublic) . C.exeScope) (C.executables pd)]
        , ["code-generators" | any (not . null . C.testCodeGenerators) (C.testSuites pd)]
        , ["test-module, of a detailed-0.9 test suite" | any (isDetailed . C.testInterface) (C.testSuites pd)]
        , [name | (name, f) <- buildFields, any (f . C.componentBuildInfo) (C.pkgComponents pd)]
        ]
  where
    isDetailed i = case i of
        C.TestSuiteLibV09{} -> True
        _ -> False
    buildFields =
        [ ("other-languages", not . null . C.otherLanguages)
        , ("other-extensions", not . null . C.otherExtensions)
        , ("js-sources", not . null . C.jsSources)
        , ("jspp-options", not . null . C.jsppOptions)
        , ("options of other compilers", \bi -> any (\(PerCompilerFlavor _ o) -> not (null o)) [C.options bi, C.profOptions bi, C.sharedOptions bi, C.profSharedOptions bi])
        , ("x- fields of a component", not . null . C.customFieldsBI)
        ]

-------------------------------------------------------------------------------
-- Known differences
-------------------------------------------------------------------------------

-- | No list with a value twice, where cabal's join drops the later one:
-- cabal keeps a value a block repeats until the block is joined with
-- another, and a component one block makes is not joined; the model's
-- configured component is always joined, so has none.
unrepeat :: C.PackageDescription -> C.PackageDescription
unrepeat = onComponents id id $ \b ->
    b
        { C.frameworks = ordNub (C.frameworks b)
        , C.extraFrameworkDirs = ordNub (C.extraFrameworkDirs b)
        , C.asmSources = ordNub (C.asmSources b)
        , C.cmmSources = ordNub (C.cmmSources b)
        , C.cSources = ordNub (C.cSources b)
        , C.cxxSources = ordNub (C.cxxSources b)
        , C.hsSourceDirs = ordNub (C.hsSourceDirs b)
        , C.otherModules = ordNub (C.otherModules b)
        , C.virtualModules = ordNub (C.virtualModules b)
        , C.autogenModules = ordNub (C.autogenModules b)
        , C.defaultExtensions = ordNub (C.defaultExtensions b)
        , C.oldExtensions = ordNub (C.oldExtensions b)
        , C.extraLibDirs = ordNub (C.extraLibDirs b)
        , C.extraLibDirsStatic = ordNub (C.extraLibDirsStatic b)
        , C.includeDirs = ordNub (C.includeDirs b)
        , C.includes = ordNub (C.includes b)
        , C.autogenIncludes = ordNub (C.autogenIncludes b)
        , C.installIncludes = ordNub (C.installIncludes b)
        }
  where
    ordNub :: Ord a => [a] -> [a]
    ordNub = go Set.empty
      where
        go _ [] = []
        go seen (x : xs)
            | x `Set.member` seen = go seen xs
            | otherwise = x : go (Set.insert x seen) xs

-- | Every path in the model's form: cabal keeps a path as written, and
-- drops a repeated one as written, where the model drops one repeated in
-- its form (@src@ and @src/@ are one directory).
respell :: C.PackageDescription -> C.PackageDescription
respell = onComponents path mainIs bi
  where
    path :: SymbolicPathX a f t -> SymbolicPathX a f t
    path p = either (const p) (unsafeMakeSymbolicPath . renderPackagePath) (packagePath (bytes p))
    dir :: SymbolicPathX a f t -> SymbolicPathX a f t
    dir p = case searchDir (bytes p) of
        Right (PackageDir q) -> unsafeMakeSymbolicPath (renderPackagePath q)
        _ -> p
    mainIs :: SymbolicPathX a f t -> SymbolicPathX a f t
    mainIs p
        | null (getSymbolicPath p) = p
        | otherwise = either (const p) (unsafeMakeSymbolicPath . renderSourceFile) (sourceFile (bytes p))
    bytes = SBS.toShort . toUTF8BS . getSymbolicPath
    bi b =
        b
            { C.hsSourceDirs = nubPaths (map path (C.hsSourceDirs b))
            , C.cSources = nubPaths (map path (C.cSources b))
            , C.cxxSources = nubPaths (map path (C.cxxSources b))
            , C.asmSources = nubPaths (map path (C.asmSources b))
            , C.cmmSources = nubPaths (map path (C.cmmSources b))
            , C.includeDirs = nubPaths (map dir (C.includeDirs b))
            , C.extraLibDirs = nubPaths (map dir (C.extraLibDirs b))
            , C.extraLibDirsStatic = nubPaths (map dir (C.extraLibDirsStatic b))
            , C.extraFrameworkDirs = nubPaths (map dir (C.extraFrameworkDirs b))
            }
    nubPaths :: [SymbolicPathX a f t] -> [SymbolicPathX a f t]
    nubPaths = go Set.empty
      where
        go _ [] = []
        go seen (p : ps)
            | getSymbolicPath p `Set.member` seen = go seen ps
            | otherwise = p : go (Set.insert (getSymbolicPath p) seen) ps

-- | Extensions as a set: the model joins a block's legacy @extensions@ to
-- its @default-extensions@, cabal keeps the two apart until it passes
-- both, so a file with the two in different blocks has them in another
-- order (latti-package's README).
sortExtensions :: C.PackageDescription -> C.PackageDescription
sortExtensions = onComponents id id (\b -> b{C.defaultExtensions = sort (Set.toList (Set.fromList (C.usedExtensions b))), C.oldExtensions = []})

-- | Intersections of ranges as one flat conjunction: @finalizePD@
-- intersects the ranges of a dependency named in several blocks as the
-- file nests its conditionals, which the model does not keep; the shim
-- intersects them in the same order, associated to the left.
reassociate :: C.PackageDescription -> C.PackageDescription
reassociate = onComponents id id (\b -> b{C.targetBuildDepends = [C.Dependency n (flat r) ls | C.Dependency n r ls <- C.targetBuildDepends b]})
  where
    flat r = foldr1 C.intersectVersionRanges (conjuncts r)
    conjuncts r = case C.projectVersionRange r of
        C.IntersectVersionRangesF a b -> conjuncts a ++ conjuncts b
        _ -> [r]

-- | Every component's paths, @main-is@ and build fields changed.
onComponents
    :: (forall a f t. SymbolicPathX a f t -> SymbolicPathX a f t)
    -> (forall a f t. SymbolicPathX a f t -> SymbolicPathX a f t)
    -> (C.BuildInfo -> C.BuildInfo)
    -> C.PackageDescription
    -> C.PackageDescription
onComponents path mainIs bi pd =
    pd
        { C.dataFiles = map path (C.dataFiles pd)
        , C.dataDir = path (C.dataDir pd)
        , C.library = lib <$> C.library pd
        , C.subLibraries = map lib (C.subLibraries pd)
        , C.executables = [e{C.modulePath = mainIs (C.modulePath e), C.buildInfo = bi (C.buildInfo e)} | e <- C.executables pd]
        , C.testSuites = [t{C.testInterface = test (C.testInterface t), C.testBuildInfo = bi (C.testBuildInfo t)} | t <- C.testSuites pd]
        , C.benchmarks = [b{C.benchmarkInterface = bench (C.benchmarkInterface b), C.benchmarkBuildInfo = bi (C.benchmarkBuildInfo b)} | b <- C.benchmarks pd]
        }
  where
    lib l = l{C.libBuildInfo = bi (C.libBuildInfo l)}
    test i = case i of
        C.TestSuiteExeV10 v f -> C.TestSuiteExeV10 v (mainIs f)
        _ -> i
    bench i = case i of
        C.BenchmarkExeV10 v f -> C.BenchmarkExeV10 v (mainIs f)
        _ -> i

-------------------------------------------------------------------------------
-- The corpus
-------------------------------------------------------------------------------

-- | A minimal streaming tar reader: enough of the format for the Hackage
-- index.
tarEntries :: BL.ByteString -> [(FilePath, B.ByteString)]
tarEntries = go
  where
    go bl
        | BL.length header < 512 = []
        | B.all (== 0) hdr = []
        | otherwise = (name, BL.toStrict body) : go rest
      where
        (header, afterHeader) = BL.splitAt 512 bl
        hdr = BL.toStrict header
        field off len = B8.unpack (B8.takeWhile (/= '\0') (B.take len (B.drop off hdr)))
        name = case field 345 155 of
            "" -> field 0 100
            prefix -> prefix ++ "/" ++ field 0 100
        size =
            foldl (\acc c -> acc * 8 + fromEnum c - fromEnum '0') 0 $
                takeWhile (`elem` ['0' .. '7']) (field 124 12)
        padded = fromIntegral ((size + 511) `div` 512 * 512)
        (body, _) = BL.splitAt (fromIntegral size) afterHeader
        rest = BL.drop padded afterHeader

collect :: FilePath -> IO [FilePath]
collect p = do
    isDir <- doesDirectoryExist p
    if not isDir
        then pure [p | ".cabal" `isSuffixOf` p]
        else do
            entries <- listDirectory p
            concat <$> mapM (collect . (p </>)) (filter (`notElem` skip) entries)
  where
    skip = ["dist-newstyle", ".git", ".jj", "dist", ".latti"]
