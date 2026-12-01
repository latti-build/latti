{-# LANGUAGE LambdaCase #-}

-- | Tests for "Latti.Resolution", planning's second stage as tasks, over a
-- project written to a temporary directory and a package index served
-- from memory.
--
-- The project is one workspace package that depends on a release, @dep@,
-- which the lock pins. The properties: with a lock that fits, the stage's
-- value is the resolution the lock records, and the task read the pinned
-- release; a session started from what that one kept computes no task,
-- reads no pinned release, runs no probe of the toolchain, and gives the
-- same value; and the resolution is computed again when the lock
-- changes, when a constraint changes, when the compiler changes, or when
-- the index files change. A lock that no longer fits, and one whose pin
-- the index disagrees with, are the value then. The toolchain is probed
-- again when its installation changes or a file of it does, and only
-- then; a probe that finds the same toolchain computes no resolution.
module Main (main) where

import Control.Exception (try)
import Control.Monad (unless)
import Data.ByteString.Char8 qualified as B8
import Data.ByteString.Lazy qualified as LBS
import Data.IORef
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Traversable (for)
import Distribution.Client.ProjectConfig (resolveSolverSettings)
import Distribution.Client.ProjectConfig.Types (SolverSettings (..))
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.Repo (Repo (..), emptyRemoteRepo)
import Distribution.Client.Types.RepoName (RepoName (..))
import Distribution.Client.UserConstraint (readUserConstraint)
import Distribution.Compiler (AbiTag (..), CompilerFlavor (..), CompilerId (..))
import Distribution.Simple.Compiler (Compiler (..))
import Distribution.Simple.Program (emptyProgramDb)
import Distribution.Solver.Types.ConstraintSource (ConstraintSource (..))
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))
import Distribution.System (Arch (..), OS (..), Platform (..))
import Distribution.Types.PackageId (PackageIdentifier (..))
import Distribution.Types.PackageName (mkPackageName)
import Distribution.Types.Version (mkVersion)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Latti.Engine.Digest (hashString)
import Latti.Engine.Task
import Latti.Lock
import Distribution.Client.IndexUtils.Timestamp (Timestamp (NoTimestamp))
import Latti.LockedPlan (LockProblem (..), Resolution, resolutionFromLock)
import Latti.Namespace (Namespace (..))
import Latti.Package.Read (indexPackage)
import Latti.Resolution
import Latti.Toolchain qualified as T
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory, removeDirectoryRecursive, setModificationTime)
import System.Exit (exitFailure)
import System.FilePath ((</>))

main :: IO ()
main = do
    tmp <- getTemporaryDirectory
    let root = tmp </> "latti-resolution-test"
    _ <- try (removeDirectoryRecursive root) :: IO (Either IOError ())
    createDirectoryIfMissing True root
    writeFile (root </> "app.cabal") "cabal-version: 3.0\nname: app\nversion: 1\nlibrary\n  build-depends: dep\n"
    writeFile (root </> "ghc") "a compiler"
    results <- cases root
    removeDirectoryRecursive root
    let failed = length (filter not results)
    unless (failed == 0) $ do
        putStrLn (show failed ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

check :: String -> [(String, Bool)] -> IO Bool
check label cs = and <$> mapM (\(what, ok) -> ok <$ unless ok (putStrLn ("FAIL: " ++ label ++ ": " ++ what))) cs

-- | The releases of @dep@ in the index, by version.
releases :: Map.Map PackageIdentifier B8.ByteString
releases = Map.fromList [(dep v, B8.pack ("cabal-version: 3.0\nname: dep\nversion: " ++ show v ++ "\nlibrary\n")) | v <- [1, 2 :: Int]]

dep :: Int -> PackageIdentifier
dep v = PackageIdentifier (mkPackageName "dep") (mkVersion [v])

-- | A lock that pins this version of @dep@, with the hash of its file as
-- the index has it.
lockOf :: Int -> Lock
lockOf v =
    Lock
        { lockCompiler = CompilerId GHC (mkVersion [9, 12, 2])
        , lockPlatforms = [Platform X86_64 Linux]
        , lockIndexState = NoTimestamp
        , lockPackages =
            Map.fromList
                [ (PackageIdentifier (mkPackageName "app") (mkVersion [1]), LockedPackage (SourcePath ".") mempty (Set.singleton MainPlan))
                ,
                    ( dep v
                    , LockedPackage
                        (SourceHackage (HackagePin 0 (sha256 (releases Map.! dep v)) (sha256 B8.empty)))
                        mempty
                        (Set.singleton MainPlan)
                    )
                ]
        }

-- | What one run of planning is given: the toolchain is the compiler's
-- version, where the installation is, and the time of its one file, the
-- compiler.
data World = World
    { worldLock :: Lock
    , worldCompiler :: [Int]
    , worldInstallation :: String
    , worldCompilerTime :: Int
    , worldConstraints :: [String]
    , worldStamp :: String
    , worldIndex :: Map.Map PackageIdentifier B8.ByteString
    }

world :: World
world = World (lockOf 1) [9, 12, 2] "here" 1000000000 [] "index 1" releases

-- | What one session over the world did: its value of the resolution,
-- the tasks it computed, the pinned releases it read, the probes it
-- ran, and what it keeps.
data Ran = Ran
    { ranValue :: Either [LockProblem] Resolution
    , ranComputed :: Set.Set KeyName
    , ranReads :: Int
    , ranProbes :: Int
    , ranKept :: TaskDatabase
    }

-- | One session over the world, from what an earlier one kept.
run :: FilePath -> TaskDatabase -> World -> IO Ran
run root kept w = do
    B8.writeFile (root </> "latti.lock") (renderLock (worldLock w))
    let compilerFile = root </> "ghc"
    setModificationTime compilerFile (posixSecondsToUTCTime (fromIntegral (worldCompilerTime w)))
    reads' <- newIORef (0 :: Int)
    probes <- newIORef (0 :: Int)
    let repo = RepoSecure (emptyRemoteRepo (RepoName "hackage.haskell.org")) root
        readPin pid = do
            modifyIORef' reads' (+ 1)
            return $ case Map.lookup pid (worldIndex w) of
                Nothing -> Nothing
                Just text ->
                    Just
                        SourcePackage
                            { srcpkgPackageId = pid
                            , srcpkgModel = indexPackage pid text
                            , srcpkgSource = RepoTarballPackage repo pid
                            , srcpkgDescrOverride = Just (LBS.fromStrict text)
                            }
        constraints = [(either error id (readUserConstraint c), ConstraintSourceConfigFlagOrTarget) | c <- worldConstraints w]
        toolchain =
            T.Toolchain
                { T.toolchainCompiler = Compiler (CompilerId GHC (mkVersion (worldCompiler w))) NoAbiTag [] [] [] Nothing mempty
                , T.toolchainPlatform = Platform X86_64 Linux
                , T.toolchainPrograms = emptyProgramDb
                , T.toolchainInstalled = mempty
                , T.toolchainPkgConfig = Nothing
                }
        -- Digested as the installation's fingerprint is, from what
        -- chooses the compiler and where it is found, without probing.
        installation = source $ \_ ->
            return
                ( hashString (show (worldCompiler w, worldInstallation w))
                , T.Installation toolchain [compilerFile] <$ modifyIORef' probes (+ 1)
                )
        registers =
            Registers
                { registerConfiguration =
                    Configuration
                        { configurationSolver = (resolveSolverSettings mempty){solverSettingConstraints = constraints}
                        , configurationStanzas = mempty
                        , configurationNamed = []
                        }
                , registerPins = Pins (worldStamp w) readPin
                }
        tasks = planningTasks (valueSource (const (hashString "this")) (return ())) installation root (root </> "cabal.project") (return registers)
    session <- resumeSession tasks kept
    value <- fetch session Resolved
    Ran value <$> computed session <*> readIORef reads' <*> readIORef probes <*> sessionDatabase session

resolution, probe :: KeyName
resolution = KeyName "resolution"
probe = KeyName "probe"

cases :: FilePath -> IO [Bool]
cases root = do
    firstRun <- run root emptyTaskDatabase world
    again <- run root (ranKept firstRun) world
    let first = ranValue firstRun
        kept = ranKept firstRun
    fits <-
        check
            "a lock that fits"
            [ ("the value is the lock's resolution", first == Right (resolutionFromLock (lockOf 1)))
            , ("the first session computes it", resolution `Set.member` ranComputed firstRun)
            , -- Every package the lock names is looked up, the workspace
              -- package too, as the plan made from a lock reads them.
              ("the first session reads what the lock pins", ranReads firstRun == Map.size (lockPackages (lockOf 1)))
            , ("the first session probes the toolchain once", ranProbes firstRun == 1)
            , ("a second session computes no task", Set.null (ranComputed again))
            , ("a second session reads no pinned release", ranReads again == 0)
            , ("a second session probes nothing", ranProbes again == 0)
            , ("a second session has the same value", ranValue again == first)
            ]
    changes <- for
        [ ("the lock pins another version", world{worldLock = lockOf 2}, \case Right r -> r == resolutionFromLock (lockOf 2); _ -> False, 0)
        , ("a constraint the lock does not meet", world{worldConstraints = ["dep > 1"]}, misfit, 0)
        , ("another compiler", world{worldCompiler = [9, 10, 1]}, misfit, 1)
        , ("the index files change", world{worldStamp = "index 2"}, (== first), 0)
        , ("the index disagrees with the pin", world{worldStamp = "index 3", worldIndex = Map.adjust (<> B8.pack "\n") (dep 1) releases}, mismatch, 0)
        ]
        $ \(what, w, expected, probes) -> do
            ran <- run root kept w
            check
                what
                [ ("computes the resolution", resolution `Set.member` ranComputed ran)
                , ("has the value expected", expected (ranValue ran))
                , ("probes the toolchain " ++ show probes ++ " times", ranProbes ran == probes)
                ]
    -- A probe that finds the toolchain it found before stops there.
    reprobes <- for
        [ ("a file of the installation changes", world{worldCompilerTime = 2000000000})
        , ("the installation is found elsewhere", world{worldInstallation = "there"})
        ]
        $ \(what, w) -> do
            ran <- run root kept w
            check
                what
                [ ("probes the toolchain again", ranProbes ran == 1 && probe `Set.member` ranComputed ran)
                , ("computes no resolution", not (resolution `Set.member` ranComputed ran))
                , ("has the same value", ranValue ran == first)
                ]
    return (fits : changes ++ reprobes)
  where
    misfit = \case
        Left problems@(_ : _) -> all (\case Misfit _ -> True; _ -> False) problems
        _ -> False
    mismatch = \case
        Left problems -> any (\case PinMismatch _ -> True; _ -> False) problems
        _ -> False
