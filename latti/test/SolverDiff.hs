-- | The package model at the solver's boundary (DESIGN.md §2): every
-- @.cabal@ file of a corpus read by @latti-package@ and converted by
-- "Latti.Package.Solver", and read by @Cabal-syntax@ and reduced by
-- @pubgrub-cabal@'s 'toStored', as the derived index reduces it; the two
-- releases compared by what the solver reads of them.
--
-- The trees are not compared: the conversion does not keep the file's.
-- What is compared is what @pubgrub-cabal@ reads off them, on four
-- platforms and compilers, under each flag model, with no optional
-- stanzas, with the test suites and with the benchmarks: the guarded
-- dependencies, the guarded build tools and the guarded reasons the
-- library cannot be built. Two flattenings agree when every item (a
-- dependency, a tool, a reason) holds under the same flag assignments on
-- both sides: no assignment makes its guards hold on one side and not
-- on the other. The flags, the manual flags and the @setup-depends@ are
-- compared as they are. A file with a foreign library is compared with
-- cabal's release without it, since the model leaves foreign libraries
-- out (DESIGN.md §15).
--
-- The categories are @model-differential@'s: a file one side refuses, a
-- file @Cabal-syntax@ patches before reading, and a file the path rule
-- refuses are their own, not disagreements.
module Main (main) where

import Codec.Archive.Tar qualified as Tar
import Control.Monad (forM_, unless, when)
import Data.ByteString qualified as B
import Data.ByteString.Char8 qualified as B8
import Data.ByteString.Lazy qualified as BL
import Data.IORef
import Data.List (isInfixOf, isPrefixOf, isSuffixOf)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.FilePath ((</>))

import Distribution.Compiler (CompilerFlavor (GHC), CompilerId (..), AbiTag (NoAbiTag), CompilerInfo, unknownCompilerInfo)
import Distribution.Fields (ParseResult, runParseResult)
import Distribution.PackageDescription.Flat qualified as Flat
import Distribution.PackageDescription.Quirks (patchQuirks)
import Distribution.Pretty (prettyShow)
import Distribution.System (Arch (..), OS (..), Platform (..))
import Distribution.Types.Condition (Condition (..))
import Distribution.Types.Flag (FlagName, unFlagName)
import Distribution.Types.GenericPackageDescription (GenericPackageDescription (..))
import Distribution.Types.PkgconfigDependency (PkgconfigDependency (..))
import Distribution.Types.PkgconfigVersion (PkgconfigVersion (..))
import Distribution.Types.PkgconfigVersionRange (PkgconfigVersionRange (..), versionRangeToPkgconfigVersionRange)
import Distribution.Version (Version, VersionRange, mkVersion)
import Distribution.Version qualified as V
import PubGrub.Cabal.Flatten
    ( FlagModel (..)
    , Guard
    , LibNode (..)
    , StoredRelease (..)
    , Stanzas (..)
    , componentDepsStored
    , componentToolsStored
    , toStored
    , unbuildableStored
    )

import Latti.Package (Package (..), SpecVersion (..))
import Latti.Package.Parse (Validation (..), readPackage)
import Latti.Package.Solver (toStoredRelease)

main :: IO ()
main = do
    args <- getArgs
    case args of
        ["--tar", f] -> run . tarEntries =<< BL.readFile f
        [] -> putStrLn "usage: solver-differential (--tar FILE | DIR-OR-FILE...)" >> exitFailure
        roots -> do
            files <- concat <$> mapM collect roots
            run =<< mapM (\f -> (,) f <$> B.readFile f) files

-- | Each file compared, the disagreements shown, and a count of each
-- verdict.
run :: [(FilePath, B.ByteString)] -> IO ()
run entries = do
    tally <- newIORef (Map.empty :: Map.Map String Int)
    shown <- newIORef (Map.empty :: Map.Map String Int)
    forM_ entries $ \(name, bytes) -> do
        let (verdict, detail) = compareFile bytes
        modifyIORef' tally (Map.insertWith (+) verdict 1)
        when (verdict `elem` (pathRule : nameRule : utf8Rule : foreignLibrary : tooMany : disagreements)) $ do
            n <- Map.findWithDefault 0 verdict <$> readIORef shown
            when (n < 12) $ do
                modifyIORef' shown (Map.insertWith (+) verdict 1)
                putStrLn (verdict ++ ": " ++ name)
                mapM_ (putStrLn . ("  " ++)) detail
    counts <- readIORef tally
    putStrLn ""
    forM_ (Map.toList counts) $ \(v, n) -> putStrLn ("  " ++ v ++ ": " ++ show n)
    unless (all (`Map.notMember` counts) disagreements) exitFailure

disagreements :: [String]
disagreements = ["DIFFERENT", "REFUSED BY THE MODEL"]

-- | A file with a path to a source outside the package, which the model
-- refuses by design (DESIGN.md §2).
pathRule :: String
pathRule = "refused by the model's path rule"

-- | A file with two components of a kind with one name, which the model
-- refuses as @cabal check@ does (DESIGN.md §2).
nameRule :: String
nameRule = "refused by the model: two components of a kind with one name"

-- | A file that is not UTF-8, which the model refuses by design
-- (DESIGN.md §14).
utf8Rule :: String
utf8Rule = "refused by the model: not UTF-8"

-- | A file with a foreign library, which the model leaves out
-- (DESIGN.md §15): compared with cabal's release without it.
foreignLibrary :: String
foreignLibrary = "same, but for a foreign library, which the model leaves out"

-- | An item whose guards the search gave up on ('satisfy').
tooMany :: String
tooMany = "guards too large to compare"

compareFile :: B.ByteString -> (String, [String])
compareFile bytes =
    case (cabalResult, readPackage bytes) of
        (Right gpd, Success pkg) ->
            let foreignLibs = not (null (condForeignLibs gpd))
                expected = toStored gpd{condForeignLibs = []}
             in case releaseDifference expected (modelRelease pkg) of
                    Same -> (if foreignLibs then foreignLibrary else "same", [])
                    TooMany d -> (tooMany, d)
                    Differ d
                        -- Read as written, and as cabal reads it once patched.
                        | (True, patched) <- patchQuirks bytes
                        , Success pkg' <- readPackage patched
                        , Same <- releaseDifference expected (modelRelease pkg') ->
                            ("patched by Cabal-syntax, read as written by the model", [])
                        | otherwise -> ("DIFFERENT", d)
        (Right _, Failure errs)
            | fst (patchQuirks bytes) -> ("patched by Cabal-syntax, refused by the model", [])
            | otherwise -> refusal errs
        (Left _, Success _) -> ("refused by Cabal-syntax, read by the model", [])
        (Left _, Failure _) -> ("refused by both", [])
  where
    (_, cabalResult) = runParseResult (Flat.parseGenericPackageDescription bytes :: ParseResult () GenericPackageDescription)

-- | The model's release, with what cabal does not keep as written in
-- cabal's form. Before @cabal-version: 3.0@ cabal reads a @pkg-config@
-- range as one of its own and keeps its intervals, where the model and
-- the conversion keep its operators; the release is given cabal's
-- intervals here, by cabal, as @model-differential@ gives them.
modelRelease :: Package -> StoredRelease
modelRelease pkg
    | packageSpecVersion pkg < SpecVersion [3, 0] = sr{srLibrary = fmap (fmap node) (srLibrary sr)}
    | otherwise = sr
  where
    sr = toStoredRelease pkg
    node ln = ln{lnPkgConfig = map intervals (lnPkgConfig ln)}
    intervals d@(PkgconfigDependency n r) = maybe d (PkgconfigDependency n . versionRangeToPkgconfigVersionRange) (numeric r)

-- | A @pkg-config@ range of numbers and dots as one of cabal's.
numeric :: PkgconfigVersionRange -> Maybe VersionRange
numeric r = case r of
    PcAnyVersion -> Just V.anyVersion
    PcThisVersion v -> V.thisVersion <$> version v
    PcLaterVersion v -> V.laterVersion <$> version v
    PcEarlierVersion v -> V.earlierVersion <$> version v
    PcOrLaterVersion v -> V.orLaterVersion <$> version v
    PcOrEarlierVersion v -> V.orEarlierVersion <$> version v
    PcUnionVersionRanges a b -> V.unionVersionRanges <$> numeric a <*> numeric b
    PcIntersectVersionRanges a b -> V.intersectVersionRanges <$> numeric a <*> numeric b
  where
    version (PkgconfigVersion v) = mkVersion <$> traverse number (B8.split '.' v)
    number s = case B8.readInt s of
        Just (i, rest) | B8.null rest, B8.all (`elem` ['0' .. '9']) s -> Just i
        _ -> Nothing

-- | A file the model refuses and cabal reads: by a rule of the model's
-- own if every error is one, otherwise a disagreement.
refusal :: NonEmpty.NonEmpty String -> (String, [String])
refusal errs = case [e | e <- NonEmpty.toList errs, rule e == Nothing] of
    [] -> (maybe "" id (rule (NonEmpty.head errs)), NonEmpty.toList errs)
    others -> ("REFUSED BY THE MODEL", map (take 300) (take 4 others))
  where
    rule e
        | "is outside the package" `isInfixOf` e = Just pathRule
        | "more than one " `isPrefixOf` e && " named " `isInfixOf` e = Just nameRule
        | ": not UTF-8" `isSuffixOf` e = Just utf8Rule
        | otherwise = Nothing

-------------------------------------------------------------------------------
-- What the solver reads
-------------------------------------------------------------------------------

-- | Whether two readings agree: a disagreement wins over an item too
-- large to check, which wins over agreement.
data Outcome = Same | TooMany [String] | Differ [String]

instance Semigroup Outcome where
    Differ a <> Differ b = Differ (a ++ b)
    Differ a <> _ = Differ a
    _ <> Differ b = Differ b
    TooMany a <> TooMany b = TooMany (a ++ b)
    TooMany a <> _ = TooMany a
    _ <> TooMany b = TooMany b
    Same <> Same = Same

instance Monoid Outcome where
    mempty = Same

-- | Cabal's release and the model's, compared by what the solver reads.
releaseDifference :: StoredRelease -> StoredRelease -> Outcome
releaseDifference expected actual =
    trim $
        same "flags" srFlags
            <> same "manual flags" srManual
            <> same "setup-depends" srSetup
            <> mconcat
                [ agree (label ++ "build-depends") (deps model expected) (deps model actual)
                    <> agree (label ++ "build-tool-depends") (tools model expected) (tools model actual)
                    <> agree (label' ++ "unbuildable") (unbuildable model expected) (unbuildable model actual)
                | (platform, compiler) <- environments
                , (modelName, model) <- flagModels
                , (stanzasName, stanzas) <- stanzaChoices
                , let label = prettyShow platform ++ " ghc-" ++ prettyShow compiler ++ ", " ++ modelName ++ ", " ++ stanzasName ++ ": "
                      label' = prettyShow platform ++ " ghc-" ++ prettyShow compiler ++ ", " ++ modelName ++ ": "
                      info = compilerInfo compiler
                      deps m sr = componentDepsStored m' stanzas platform info (flags m sr) where m' = flagModel m
                      tools m sr = componentToolsStored m' stanzas platform info (flags m sr) where m' = flagModel m
                      unbuildable m sr
                        | stanzasName == "no stanzas" = [(g, NonEmpty.toList why) | (g, why) <- unbuildableStored (flagModel m) (const False) platform info (flags m sr)]
                        | otherwise = []
                ]
  where
    same :: (Eq a, Show a) => String -> (StoredRelease -> a) -> Outcome
    same what f
        | f expected == f actual = Same
        | otherwise = Differ [what ++ ": cabal " ++ take 400 (show (f expected)), what ++ ": model " ++ take 400 (show (f actual))]
    trim o = case o of
        Differ d -> Differ (take 6 d)
        TooMany d -> TooMany (take 3 d)
        Same -> Same

-- | The flag models: each flag at its default, each automatic flag
-- searched, and every flag searched, the manual ones too, which no solve
-- does but which reaches the guards of the manual flags.
data Model = Defaults | Automatic | Every

flagModels :: [(String, Model)]
flagModels = [("default flags", Defaults), ("automatic flags searched", Automatic), ("every flag searched", Every)]

flagModel :: Model -> FlagModel
flagModel m = case m of
    Defaults -> FixedFlags
    _ -> FlagPackages

flags :: Model -> StoredRelease -> StoredRelease
flags m sr = case m of
    Every -> sr{srManual = []}
    _ -> sr

-- | With no optional stanza, with the test suites, with the benchmarks:
-- agreeing on each, the two agree with both, which is their union.
-- What makes a library unbuildable does not depend on them, and is
-- compared once.
stanzaChoices :: [(String, Stanzas)]
stanzaChoices =
    [ ("no stanzas", Stanzas False False)
    , ("test suites", Stanzas True False)
    , ("benchmarks", Stanzas False True)
    ]

-- | The platforms and compilers of @model-differential@.
environments :: [(Platform, Version)]
environments =
    [ (Platform X86_64 Linux, mkVersion [9, 12, 2])
    , (Platform X86_64 Windows, mkVersion [9, 6, 7])
    , (Platform AArch64 OSX, mkVersion [8, 10, 7])
    , (Platform I386 FreeBSD, mkVersion [7, 10, 3])
    ]

compilerInfo :: Version -> CompilerInfo
compilerInfo v = unknownCompilerInfo (CompilerId GHC v) NoAbiTag

-- | Two flattenings agree when each item holds under the same flag
-- assignments in both: the disjunction of the guards it is under in one
-- is the disjunction of those in the other, as functions of the flags.
-- How often an item is named under one assignment does not matter to the
-- solver, which intersects the ranges of a package's dependencies.
-- Whether the two disjunctions differ is a search for an assignment
-- under which one holds and the other does not ('satisfy').
--
-- The reasons a library cannot be built are compared with no
-- @pkg-config@ module present, where every @pkgconfig-depends@ is a
-- reason: any other answer of @pkg-config@ keeps some of those and drops
-- the rest, alike on both sides.
agree :: (Ord k, Show k) => String -> [(Guard, [k])] -> [(Guard, [k])] -> Outcome
agree what expected actual =
    foldMap item (Set.toList (Map.keysSet e `Set.union` Map.keysSet a))
  where
    e = byItem expected
    a = byItem actual
    byItem xs = Map.fromListWith (++) [(k, [g]) | (g, ks) <- xs, k <- ks]
    item k
        | ge == ga = Same
        | otherwise = case satisfy (COr (CAnd cabal (CNot model)) (CAnd (CNot cabal) model)) of
            Unsatisfiable -> Same
            GaveUp -> TooMany [what ++ ": " ++ take 300 (show k)]
            Satisfied asg ->
                Differ
                    [ what ++ ": " ++ take 300 (show k)
                    , "  with " ++ unwords [(if b then "+" else "-") ++ unFlagName f | (f, b) <- Map.toList asg]
                        ++ ": cabal " ++ show (eval asg cabal) ++ ", model " ++ show (eval asg model)
                    ]
      where
        ge = Map.findWithDefault [] k e
        ga = Map.findWithDefault [] k a
        cabal = foldr COr (Lit False) ge
        model = foldr COr (Lit False) ga

data Satisfied = Satisfied (Map.Map FlagName Bool) | Unsatisfiable | GaveUp

-- | An assignment under which a condition holds, found by splitting on
-- one flag at a time and folding the literals that leaves; a flag the
-- assignment leaves out may be either. Guards are conjunctions and
-- disjunctions of a few flags each, which folding settles quickly, so
-- the search gives up only after many splits.
satisfy :: Condition FlagName -> Satisfied
satisfy = snd . go (100000 :: Int) Map.empty . simplify
  where
    go budget asg c
        | budget <= 0 = (0, GaveUp)
        | otherwise = case c of
            Lit True -> (budget, Satisfied asg)
            Lit False -> (budget, Unsatisfiable)
            _ -> case go (budget - 1) (Map.insert f True asg) (restrict f True c) of
                (left, Unsatisfiable) -> go left (Map.insert f False asg) (restrict f False c)
                found -> found
      where
        f = Set.findMin (vars c)

-- | The condition with a flag given a value, its literals folded.
restrict :: FlagName -> Bool -> Condition FlagName -> Condition FlagName
restrict f b = simplify . go
  where
    go c = case c of
        Var g | g == f -> Lit b
        CNot x -> CNot (go x)
        CAnd x y -> CAnd (go x) (go y)
        COr x y -> COr (go x) (go y)
        _ -> c

-- | The condition with its literals folded: a literal, or a condition
-- with none.
simplify :: Condition FlagName -> Condition FlagName
simplify c = case c of
    CNot x -> case simplify x of
        Lit b -> Lit (not b)
        x' -> CNot x'
    CAnd x y -> case (simplify x, simplify y) of
        (Lit False, _) -> Lit False
        (_, Lit False) -> Lit False
        (Lit True, y') -> y'
        (x', Lit True) -> x'
        (x', y') -> CAnd x' y'
    COr x y -> case (simplify x, simplify y) of
        (Lit True, _) -> Lit True
        (_, Lit True) -> Lit True
        (Lit False, y') -> y'
        (x', Lit False) -> x'
        (x', y') -> COr x' y'
    _ -> c

vars :: Condition FlagName -> Set.Set FlagName
vars c = case c of
    Var f -> Set.singleton f
    Lit _ -> Set.empty
    CNot x -> vars x
    CAnd x y -> vars x <> vars y
    COr x y -> vars x <> vars y

-- | Whether a condition holds, a flag the assignment leaves out false.
eval :: Map.Map FlagName Bool -> Condition FlagName -> Bool
eval asg c = case c of
    Var f -> Map.findWithDefault False f asg
    Lit b -> b
    CNot x -> not (eval asg x)
    CAnd x y -> eval asg x && eval asg y
    COr x y -> eval asg x || eval asg y

-------------------------------------------------------------------------------
-- The corpus
-------------------------------------------------------------------------------

-- | Every @.cabal@ file of an index tarball, every revision of each.
tarEntries :: BL.ByteString -> [(FilePath, B.ByteString)]
tarEntries = Tar.foldEntries entry [] (const []) . Tar.read
  where
    entry e rest = case Tar.entryContent e of
        Tar.NormalFile content _
            | ".cabal" `isSuffixOf` Tar.entryPath e -> (Tar.entryPath e, BL.toStrict content) : rest
        _ -> rest

collect :: FilePath -> IO [FilePath]
collect p = do
    isDir <- doesDirectoryExist p
    if not isDir
        then pure [p | ".cabal" `isSuffixOf` p]
        else do
            entries <- listDirectory p
            concat <$> mapM (collect . (p </>)) (filter (`notElem` skip) entries)
  where
    skip = ["dist-newstyle", ".git", ".jj", "dist"]
