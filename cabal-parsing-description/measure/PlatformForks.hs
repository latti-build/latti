-- | Measures how often Hackage packages would force a universal lock to fork
-- (DESIGN.md §5).
--
-- A universal lock picks one version of each package and one flag assignment
-- for every platform the project declares. That fails only where a package's
-- conditionals ask for incompatible things on different platforms. This
-- program finds those places: for each library it evaluates the conditional
-- tree in every environment and compares what comes out, the dependencies
-- with their ranges and whether the library is buildable.
--
-- Two sets of environments are measured: the tier-1 platforms on one
-- compiler, and several compilers on one platform. The second answers whether
-- a lock could cover more than one GHC.
--
-- Usage: platform-forks INDEX.tar [--all-versions]
--
-- By default only the latest version of each package is analysed, and the
-- transitive figures are computed over those. @--all-versions@ classifies
-- every version and skips the transitive part.
module Main (main) where

import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import Data.List (intercalate, isSuffixOf, sortOn)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust, mapMaybe)
import Data.Ord (Down (..))
import qualified Data.Set as Set
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.IO (hFlush, stdout)

import Distribution.Compiler (CompilerFlavor (..))
import Distribution.PackageDescription hiding (withLib)
import Distribution.PackageDescription.Flat (parseGenericPackageDescriptionMaybe)
import Distribution.Parsec (simpleParsec)
import Distribution.Pretty (prettyShow)
import Distribution.System (Arch (..), OS (..))
import Distribution.Version

-------------------------------------------------------------------------------
-- Environments

data Env = Env {envOS :: OS, envArch :: Arch, envGhc :: Version}

showEnv :: Env -> String
showEnv (Env o a g) = prettyShow o ++ "/" ++ prettyShow a ++ "/ghc-" ++ prettyShow g

ghcMain :: Version
ghcMain = mkVersion [9, 12, 4]

-- | The tier-1 platforms on one compiler.
platformEnvs :: [Env]
platformEnvs = [Env o a ghcMain | o <- [Linux, Windows, OSX], a <- [X86_64, AArch64]]

-- | One platform, several compilers.
compilerEnvs :: [Env]
compilerEnvs =
  [Env Linux X86_64 (mkVersion v) | v <- [[9, 4, 8], [9, 6, 7], [9, 8, 4], [9, 10, 3], [9, 12, 4]]]

type Flags = Map.Map FlagName Bool

evalCondition :: Env -> Flags -> Condition ConfVar -> Bool
evalCondition env flags = go
  where
    go (Var (OS o)) = o == envOS env
    go (Var (Arch a)) = a == envArch env
    go (Var (PackageFlag f)) = Map.findWithDefault False f flags
    go (Var (Impl GHC vr)) = withinRange (envGhc env) vr
    go (Var (Impl _ _)) = False
    go (Lit b) = b
    go (CNot c) = not (go c)
    go (COr a b) = go a || go b
    go (CAnd a b) = go a && go b

-------------------------------------------------------------------------------
-- What a library asks for in one environment

data Requirement = Requirement
  { reqBuildable :: !Bool
  , reqDeps :: !(Map.Map PackageName VersionRange)
  }

activeNodes :: Env -> Flags -> CondTree ConfVar a -> [a]
activeNodes env flags = go
  where
    go (CondNode a branches) = a : concatMap branch branches
    branch (CondBranch c t e)
      | evalCondition env flags c = go t
      | otherwise = maybe [] go e

-- | The main library plus the sub-libraries buildable in this environment.
-- Buildability is the main library's. A dependency whose range is empty
-- counts as unbuildable: @base < 0@ under a condition is the usual way of
-- saying "not on this platform". Dependencies on the package's own
-- sub-libraries are dropped.
requirement :: PackageName -> GenericPackageDescription -> Env -> Flags -> Maybe Requirement
requirement self gpd env flags = do
  lib <- condLibrary gpd
  let infos t = map libBuildInfo (activeNodes env flags t)
      mainInfos = infos lib
      subInfos = [bis | (_, t) <- condSubLibraries gpd, let bis = infos t, all buildable bis]
      allInfos = mainInfos ++ concat subInfos
      deps =
        Map.fromListWith intersectVersionRanges $
          [(depPkgName d, depVerRange d) | bi <- allInfos, d <- targetBuildDepends bi, depPkgName d /= self]
            ++ [(pn, vr) | bi <- allInfos, ExeDependency pn _ vr <- buildToolDepends bi, pn /= self]
  pure
    Requirement
      { reqBuildable = all buildable mainInfos && not (any isNoVersion (Map.elems deps))
      , reqDeps = deps
      }

-- | Flag assignments to try: all of them up to eight flags, otherwise the
-- defaults plus every single-flag flip. The 'Bool' says which happened.
flagAssignments :: GenericPackageDescription -> (Flags, [Flags], Bool)
flagAssignments gpd = (defaults, assignments, sampled)
  where
    flags = genPackageFlags gpd
    defaults = Map.fromList [(flagName f, flagDefault f) | f <- flags]
    sampled = length flags > 8
    assignments
      | sampled = defaults : [Map.adjust not (flagName f) defaults | f <- flags]
      | otherwise =
          map Map.fromList $
            mapM (\f -> [(flagName f, flagDefault f), (flagName f, not (flagDefault f))]) flags

-------------------------------------------------------------------------------
-- Comparing environments

-- | How the requirements of one flag assignment differ across environments,
-- from harmless to fatal.
data Difference
  = Same -- ^ identical everywhere
  | Additive -- ^ some dependency only in some environments, ranges equal
  | Overlap -- ^ ranges differ but intersect: one version serves all
  | Disjoint -- ^ ranges have an empty intersection: no single version
  | Partial -- ^ buildable in some environments, not in others
  | Never -- ^ buildable nowhere
  deriving (Eq, Ord, Show)

sameRange :: VersionRange -> VersionRange -> Bool
sameRange a b = asVersionIntervals a == asVersionIntervals b

difference :: [Requirement] -> Difference
difference reqs
  | not (any reqBuildable reqs) = Never
  | not (all reqBuildable reqs) = Partial
  | otherwise = maximum (Same : map perDependency names)
  where
    names = Set.toList (Set.unions (map (Map.keysSet . reqDeps) reqs))
    perDependency n = case mapMaybe (Map.lookup n . reqDeps) reqs of
      [] -> Same
      present@(r : rs)
        | not (all (sameRange r) rs) ->
            if isNoVersion (foldl' intersectVersionRanges r rs) then Disjoint else Overlap
        | length present < length reqs -> Additive
        | otherwise -> Same

-- | What a universal lock can do with a package.
data Verdict
  = Independent
  | UniversalAdditive
  | UniversalOverlap
  | UniversalOtherFlags
  | ForkVersions
  | ForkFlags
  | NotEverywhere
  | Nowhere
  deriving (Eq, Ord, Show, Enum, Bounded)

describe :: Verdict -> String
describe v = case v of
  Independent -> "same requirements in every environment"
  UniversalAdditive -> "differs only by extra dependencies (Win32, unix)"
  UniversalOverlap -> "ranges differ, one version still fits all"
  UniversalOtherFlags -> "default flags fail, one other assignment fits all"
  ForkVersions -> "FORK: disjoint ranges for the same dependency"
  ForkFlags -> "FORK: an automatic flag must differ per environment"
  NotEverywhere -> "unbuildable in some environment (coverage)"
  Nowhere -> "library buildable nowhere"

-- | The verdict, and the environments with no buildable flag assignment.
-- Packages without a library have no verdict.
verdict :: [Env] -> PackageName -> GenericPackageDescription -> Maybe (Verdict, [Env])
verdict envs self gpd = do
  _ <- condLibrary gpd
  let (defaults, assignments, _) = flagAssignments gpd
      requirementsFor flags = mapMaybe (\e -> requirement self gpd e flags) envs
      atDefaults = difference (requirementsFor defaults)
      differences = map (difference . requirementsFor) assignments
      buildableOn e = any (\flags -> maybe False reqBuildable (requirement self gpd e flags)) assignments
      failing = filter (not . buildableOn) envs
      v
        | atDefaults == Same = Independent
        | atDefaults == Additive = UniversalAdditive
        | atDefaults == Overlap = UniversalOverlap
        | any (<= Overlap) differences = UniversalOtherFlags
        | null failing, Disjoint `elem` differences = ForkVersions
        | null failing = ForkFlags
        | length failing == length envs = Nowhere
        | otherwise = NotEverywhere
  pure (v, failing)

-------------------------------------------------------------------------------
-- Transitive figures, over latest versions, following dependencies by name

-- | Greatest fixed point: a package is buildable if some flag assignment is
-- locally buildable and all of its dependencies are. Each package maps to its
-- dependency lists, one per locally buildable flag assignment. Names not in
-- the map (not on Hackage, or without a library) count as buildable.
transitivelyBuildable :: Map.Map PackageName [[PackageName]] -> Set.Set PackageName
transitivelyBuildable options = go (Map.keysSet options)
  where
    go ok
      | Set.size ok' == Set.size ok = ok
      | otherwise = go ok'
      where
        ok' = Set.filter (any (all fine) . (options Map.!)) ok
        fine d = d `Set.member` ok || not (Map.member d options)

-- | For each target, how many packages depend on it, directly or not.
reverseClosureSizes :: Map.Map PackageName [PackageName] -> Set.Set PackageName -> [(PackageName, Int)]
reverseClosureSizes graph targets = [(t, Set.size (reach Set.empty [t])) | t <- Set.toList targets]
  where
    reverseGraph = Map.fromListWith (++) [(d, [p]) | (p, ds) <- Map.toList graph, d <- ds]
    reach seen [] = seen
    reach seen (x : xs) =
      let new = [y | y <- Map.findWithDefault [] x reverseGraph, not (Set.member y seen)]
       in reach (foldr Set.insert seen new) (new ++ xs)

-- | The targets and every package that depends on one of them.
reaching :: Map.Map PackageName [PackageName] -> Set.Set PackageName -> Set.Set PackageName
reaching graph targets = targets `Set.union` Map.keysSet (Map.filter id (go (Map.map (const False) graph)))
  where
    go m
      | m' == m = m
      | otherwise = go m'
      where
        m' = Map.map (any (\d -> Set.member d targets || Map.findWithDefault False d m)) graph

-- | Platform-specific requirements on one dependency: the package that makes
-- it, the environments where it applies, and the range. A requirement is
-- platform-specific when the dependency is absent in some environment or its
-- range differs between environments.
type Conditional = (PackageName, Set.Set Int, VersionRange)

-- | Group environment indices by range, comparing ranges by meaning.
groupByRange :: [(Int, VersionRange)] -> [(VersionRange, Set.Set Int)]
groupByRange = foldr insert []
  where
    insert (i, r) groups = case break (sameRange r . fst) groups of
      (before, (r', is) : after) -> before ++ (r', Set.insert i is) : after
      (_, []) -> (r, Set.singleton i) : groups

conditionalRequirements :: Map.Map PackageName GenericPackageDescription -> Map.Map PackageName [Conditional]
conditionalRequirements gpds =
  Map.fromListWith (++) $
    [ (d, [(n, envs, r)])
    | (n, gpd) <- Map.toList gpds
    , let (defaults, _, _) = flagAssignments gpd
    , let reqs = [(i, req) | (i, e) <- zip [0 ..] platformEnvs, Just req <- [requirement n gpd e defaults], reqBuildable req]
    , length reqs == length platformEnvs
    , d <- Set.toList (Set.unions [Map.keysSet (reqDeps req) | (_, req) <- reqs])
    , let present = [(i, r) | (i, req) <- reqs, Just r <- [Map.lookup d (reqDeps req)]]
    , let groups = groupByRange present
    , length present < length platformEnvs || length groups > 1
    , (r, envs) <- groups
    ]

-- | Pairs of platform-specific requirements on the same dependency, from
-- different packages, that apply in disjoint environments and have disjoint
-- ranges: the only case where a per-platform resolution succeeds and a
-- universal one cannot.
crossPackageClashes :: Map.Map PackageName [Conditional] -> [(PackageName, Conditional, Conditional)]
crossPackageClashes byDependency =
  [ (d, a, b)
  | (d, xs) <- Map.toList byDependency
  , (i, a@(na, ea, ra)) <- zip [0 :: Int ..] xs
  , (j, b@(nb, eb, rb)) <- zip [0 :: Int ..] xs
  , i < j
  , na /= nb
  , Set.null (Set.intersection ea eb)
  , isNoVersion (intersectVersionRanges ra rb)
  ]

-------------------------------------------------------------------------------
-- Reading the index

-- | A minimal streaming tar reader, the same as gpd-differential's.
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

-- | @NAME/VERSION/NAME.cabal@. A later entry for the same path is a later
-- revision. The body is copied so that it does not retain the tar chunk.
cabalEntry :: (FilePath, B.ByteString) -> Maybe ((PackageName, Version), B.ByteString)
cabalEntry (path, body)
  | ".cabal" `isSuffixOf` path
  , [n, v, _] <- splitOn '/' path
  , Just version <- simpleParsec v =
      Just ((mkPackageName n, version), B.copy body)
  | otherwise = Nothing

splitOn :: Char -> String -> [String]
splitOn c s = case break (== c) s of
  (a, []) -> [a]
  (a, _ : rest) -> a : splitOn c rest

-------------------------------------------------------------------------------
-- Report

main :: IO ()
main = do
  args <- getArgs
  (path, allVersions) <- case args of
    [p] -> pure (p, False)
    [p, "--all-versions"] -> pure (p, True)
    _ -> putStrLn "usage: platform-forks INDEX.tar [--all-versions]" >> exitFailure
  entries <- mapMaybe cabalEntry . tarEntries <$> BL.readFile path
  let revisions = Map.fromList entries
      latest =
        Map.fromListWith
          (\a b -> if fst a >= fst b then a else b)
          [(n, (v, b)) | ((n, v), b) <- Map.toList revisions]
      chosen
        | allVersions = [(n, v, b) | ((n, v), b) <- Map.toList revisions]
        | otherwise = [(n, v, b) | (n, (v, b)) <- Map.toList latest]
      parsed = [(n, v, gpd) | (n, v, b) <- chosen, Just gpd <- [parseGenericPackageDescriptionMaybe b]]
      libraries = [(n, v, gpd) | (n, v, gpd) <- parsed, isJust (condLibrary gpd)]
      sampled = length [() | (_, _, gpd) <- libraries, let (_, _, s) = flagAssignments gpd, s]
  putStrLn ("cabal files (latest revision of each version): " ++ show (Map.size revisions))
  putStrLn ("packages: " ++ show (Map.size latest))
  putStrLn ("analysed: " ++ show (length chosen) ++ if allVersions then " (all versions)" else " (latest version of each package)")
  putStrLn ("parsed: " ++ show (length parsed) ++ ", with a library: " ++ show (length libraries) ++ ", more than 8 flags (sampled): " ++ show sampled)
  hFlush stdout

  let classify title envs = do
        putStrLn ""
        putStrLn ("== " ++ title ++ ": " ++ intercalate ", " (map showEnv envs))
        let verdicts = [(n, v, vd, failing) | (n, v, gpd) <- libraries, Just (vd, failing) <- [verdict envs n gpd]]
            counts = Map.fromListWith (+) [(vd, 1 :: Int) | (_, _, vd, _) <- verdicts]
        mapM_
          ( \vd -> do
              let c = Map.findWithDefault 0 vd counts
              putStrLn (pad 22 (show vd) ++ pad 8 (show c) ++ pad 9 (percent c (length verdicts)) ++ describe vd)
          )
          [minBound .. maxBound]
        pure verdicts
      list title vd verdicts = do
        let xs = [unPackageName n ++ "-" ++ prettyShow v | (n, v, d, _) <- verdicts, d == vd]
        putStrLn ""
        putStrLn (title ++ " (" ++ show (length xs) ++ "):")
        putStrLn ("  " ++ intercalate ", " xs)

  platformVerdicts <- classify "Platforms" platformEnvs
  compilerVerdicts <- classify "Compilers" compilerEnvs
  list "Platform ForkVersions" ForkVersions platformVerdicts
  list "Platform ForkFlags" ForkFlags platformVerdicts
  list "Platform UniversalOtherFlags" UniversalOtherFlags platformVerdicts
  list "Compiler ForkVersions" ForkVersions compilerVerdicts
  list "Compiler ForkFlags" ForkFlags compilerVerdicts
  putStrLn ""
  putStrLn "Platform NotEverywhere, failing environment counts:"
  mapM_
    (\(e, c) -> putStrLn ("  " ++ pad 30 e ++ show c))
    (Map.toList (Map.fromListWith (+) [(showEnv e, 1 :: Int) | (_, _, NotEverywhere, failing) <- platformVerdicts, e <- failing]))

  if allVersions then pure () else do
    let gpds = Map.fromList [(n, gpd) | (n, _, gpd) <- libraries]
        buildableOptions e =
          Map.mapWithKey
            ( \n gpd ->
                let (_, assignments, _) = flagAssignments gpd
                 in Set.toList . Set.fromList $
                      [Map.keys (reqDeps r) | flags <- assignments, Just r <- [requirement n gpd e flags], reqBuildable r]
            )
            gpds
        buildableOn = [(e, transitivelyBuildable (buildableOptions e)) | e <- platformEnvs]
        everywhere = foldr1 Set.intersection (map snd buildableOn)
        somewhere = foldr1 Set.union (map snd buildableOn)
        graphOn e =
          Map.mapWithKey
            (\n gpd -> let (defaults, _, _) = flagAssignments gpd in maybe [] (Map.keys . reqDeps) (requirement n gpd e defaults))
            gpds
        -- Default flags, union over the platforms.
        graph = Map.unionsWith (\a b -> Set.toList (Set.fromList (a ++ b))) (map graphOn platformEnvs)
        forkPoints verdicts = Set.fromList [n | (n, _, d, _) <- verdicts, d == ForkVersions || d == ForkFlags]
        platformForks = forkPoints platformVerdicts
        compilerForks = forkPoints compilerVerdicts
        total = Map.size gpds
        top k sizes = mapM_ (\(n, s) -> putStrLn ("  " ++ pad 34 (unPackageName n) ++ show s)) (take k (sortOn (Down . snd) sizes))
        explain envs n = do
          let gpd = gpds Map.! n
              (defaults, _, _) = flagAssignments gpd
              reqs = [(e, r) | e <- envs, Just r <- [requirement n gpd e defaults]]
              names = Set.toList (Set.unions [Map.keysSet (reqDeps r) | (_, r) <- reqs])
              disjoint =
                [ (d, [(showEnv e, prettyShow rr) | (e, r) <- reqs, Just rr <- [Map.lookup d (reqDeps r)]])
                | d <- names
                , let rs = mapMaybe (Map.lookup d . reqDeps . snd) reqs
                , not (null rs)
                , isNoVersion (foldr1 intersectVersionRanges rs)
                ]
          putStrLn ("  " ++ unPackageName n ++ ": " ++ intercalate "; " [unPackageName d ++ " " ++ show xs | (d, xs) <- disjoint])

    putStrLn ""
    putStrLn "== Transitive (latest versions, dependencies followed by name)"
    putStrLn ("libraries: " ++ show total)
    mapM_ (\(e, s) -> putStrLn ("transitively buildable on " ++ pad 28 (showEnv e) ++ show (Set.size s))) buildableOn
    putStrLn ("transitively buildable on all six: " ++ show (Set.size everywhere) ++ "  " ++ percent (Set.size everywhere) total)
    putStrLn ("buildable on some but not all six: " ++ show (Set.size somewhere - Set.size everywhere))

    let linux = Env Linux X86_64 ghcMain
        windows = Env Windows X86_64 ghcMain
        locallyUnbuildable e = Set.fromList [n | (n, []) <- Map.toList (buildableOptions e)]
        windowsOnly = locallyUnbuildable windows `Set.difference` locallyUnbuildable linux
    putStrLn ""
    putStrLn "Unbuildable on windows/x86_64 but not linux/x86_64, by dependents on windows:"
    top 12 (reverseClosureSizes (graphOn windows) windowsOnly)

    putStrLn ""
    putStrLn ("reach a platform fork point: " ++ show (Set.size (reaching graph platformForks)) ++ "  " ++ percent (Set.size (reaching graph platformForks)) total)
    top 30 (reverseClosureSizes graph platformForks)
    mapM_ (explain platformEnvs) (Set.toList platformForks)
    putStrLn ("reach a compiler fork point: " ++ show (Set.size (reaching graph compilerForks)) ++ "  " ++ percent (Set.size (reaching graph compilerForks)) total)
    top 15 (reverseClosureSizes graph compilerForks)
    mapM_ (explain compilerEnvs) (Set.toList compilerForks)

    let conditional = conditionalRequirements gpds
        clashes = crossPackageClashes conditional
    putStrLn ""
    putStrLn ("platform-specific requirements: " ++ show (sum (map length (Map.elems conditional))) ++ " on " ++ show (Map.size conditional) ++ " dependencies")
    putStrLn ("most often: " ++ intercalate ", " [unPackageName d ++ " " ++ show (length xs) | (d, xs) <- take 15 (sortOn (Down . length . snd) (Map.toList conditional))])
    putStrLn ("cross-package clashes (disjoint ranges, disjoint environments): " ++ show (length clashes))
    mapM_
      (\(d, (na, _, ra), (nb, _, rb)) -> putStrLn ("  " ++ unPackageName d ++ ": " ++ unPackageName na ++ " " ++ prettyShow ra ++ "  vs  " ++ unPackageName nb ++ " " ++ prettyShow rb))
      clashes
  where
    pad k s = s ++ replicate (k - length s) ' '
    percent :: Int -> Int -> String
    percent a b = show (fromIntegral (round (1000 * fromIntegral a / fromIntegral b :: Double) :: Int) / 10 :: Double) ++ "%"
