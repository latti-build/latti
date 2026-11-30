{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE MultiWayIf #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RecordWildCards #-}

-- | Handling project configuration.
--
-- This is cabal-install's module of the same name, cut down to what latti
-- needs. What changed:
--
-- * The project file is read by "Latti.ProjectFile", which accepts a small
--   subset of @cabal.project@ (@packages:@, @with-compiler:@, @constraints:@,
--   @allow-newer:@, @allow-older:@) and rejects everything else. There are
--   no conditionals, no imports, no @cabal.project.local@ or @.freeze@
--   files, and no user-wide config file: everything cabal-install's global
--   config supplies is a fixed default ('defaultProjectConfig').
-- * Workspace packages are local directories, local @.cabal@ files, or
--   packages by name from Hackage. Globs, tarballs and source repositories
--   are not supported.
-- * A workspace package's @.cabal@ file is read into the package model
--   ("Latti.Package.Read"), which reports its errors and its one warning.
module Distribution.Client.ProjectConfig (
    -- * Types for project config
    ProjectConfig (..),
    ProjectConfigBuildOnly (..),
    ProjectConfigShared (..),
    ProjectConfigProvenance (..),
    PackageConfig (..),
    MapLast (..),
    MapMappend (..),

    -- * Project root
    findProjectRoot,

    -- * Project config files and the packages within projects
    readWorkspace,
    defaultProjectConfig,
    BadPackageLocations (..),

    -- * Resolving configuration
    lookupLocalPackageConfig,
    projectConfigWithSolverRepoContext,
    SolverSettings (..),
    resolveSolverSettings,
    BuildTimeSettings (..),
    resolveBuildTimeSettings,

    -- * Checking configuration
    checkBadPerPackageCompilerPaths,
    BadPerPackageCompilerPaths (..),

) where

import Distribution.Parsec ( simpleParsec )
import Distribution.Pretty (prettyShow)
import Latti.Logger (Logger, logDebug)
import Latti.Engine.Task (computed, fetch, resumeSession, sessionDatabase)
import Latti.Package.Read (PackageFileError (..), modelPackageId, warnUnknownFields)
import Latti.Planning (loadPlanning, runningLatti, savePlanning)
import Latti.Workspace (Member (..), Workspace (..), WorkspaceError (..), workspaceTasks)
import qualified Latti.Workspace as Workspace

import Distribution.Client.DistDirLayout (
    CabalDirLayout (..),
    DistDirLayout (..),
    ProjectRoot (..),
    defaultProjectFile,
 )
import Distribution.Client.GlobalFlags (
    RepoContext (..),
    withRepoContext',
 )
import Distribution.Client.ProjectConfig.Types
import Distribution.Client.Types.AllowNewer
    ( AllowNewer(AllowNewer), AllowOlder(AllowOlder), RelaxDeps )
import Distribution.Client.Types.PackageLocation
    ( PackageLocation(LocalUnpackedPackage) )
import Distribution.Client.Types.PackageSpecifier
    ( PackageSpecifier(..) )
import Distribution.Client.Types.Repo ( RemoteRepo(..) )
import Distribution.Client.Types.RepoName ( RepoName(RepoName) )
import Distribution.Client.UserConstraint (
    UserConstraint (UserConstraint),
    UserConstraintScope (UserAnySetupQualifier),
    readUserConstraint,
 )
import Distribution.Client.Utils (
    determineNumJobs,
 )
import Distribution.Package
import Distribution.Simple.Compiler (
    Compiler,
    CompilerFlavor (GHC),
    compilerInfo,
 )
import Distribution.Simple.InstallDirs (
    PathTemplate,
    fromPathTemplate,
    initialPathTemplateEnv,
    substPathTemplate,
    toPathTemplate,
 )
import Distribution.Simple.Program (
    ConfiguredProgram (..),
 )
import Distribution.Simple.Setup (
    TestFlags (..),
    defaultTestFlags,
    flagToMaybe,
    fromFlag,
    fromFlagOrDefault,
    toFlag,
    pattern Flag,
 )
import Distribution.Simple.Utils (
    die'
   )
import Distribution.Solver.Types.ConstraintSource
import Distribution.Solver.Types.PackageConstraint
import Distribution.Solver.Types.ProjectConfigPath
import Distribution.Solver.Types.SourcePackage
import Distribution.System (
    Platform,
 )
import Distribution.Types.PackageVersionConstraint (
    PackageVersionConstraint (..),
 )
import Distribution.Utils.NubList (
    fromNubList,
    toNubList,
 )
import Distribution.Version

import Data.Either (lefts, rights)
import qualified Data.Map as Map
import qualified Data.Set as Set
import Network.URI (
    URI (..),
    URIAuth (..),
 )
import System.Directory (
    createDirectoryIfMissing,
    doesFileExist,
    getCurrentDirectory,
    getHomeDirectory,
 )
import System.FilePath

import Control.Exception (Exception (..), throwIO)
import Control.Monad (when)
import Data.Traversable (for)
import Data.List (intercalate)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict (Map)
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Set (Set)
import Latti.Directories (
    defaultLogsDir,
    defaultPackageCacheDir,
 )
import Latti.ProjectFile (
    PackageEntry (..),
    ProjectFile (..),
    renderProjectFileError,
 )

----------------------------------------
-- Resolving configuration to settings
--

-- | Look up a 'PackageConfig' field in the 'ProjectConfig' for a specific
-- 'PackageName'. This returns the configuration that applies to all local
-- packages plus any package-specific configuration for this package.
lookupLocalPackageConfig ::
    Monoid a =>
    (PackageConfig -> a) ->
    ProjectConfig ->
    PackageName ->
    a
lookupLocalPackageConfig
    field
    ProjectConfig
        { projectConfigLocalPackages
        , projectConfigSpecificPackage
        }
    pkgname =
        field projectConfigLocalPackages
            <> maybe
                mempty
                field
                (Map.lookup pkgname (getMapMappend projectConfigSpecificPackage))


-- | A 'RepoContext' from the project configuration alone, without the
-- 'BuildTimeSettings': for the solver, @latti update@ and the tarball
-- fetches of "Latti.Build". The HTTP transport is set up on first use.
projectConfigWithSolverRepoContext ::
    Logger ->
    ProjectConfigShared ->
    ProjectConfigBuildOnly ->
    (RepoContext -> IO a) ->
    IO a
projectConfigWithSolverRepoContext
    logger
    ProjectConfigShared{..}
    ProjectConfigBuildOnly{..} =
        withRepoContext'
            logger
            (fromNubList projectConfigRemoteRepos)
            (fromNubList projectConfigLocalNoIndexRepos)
            ( fromFlagOrDefault
                ( error
                    "projectConfigWithSolverRepoContext: projectConfigCacheDir"
                )
                projectConfigCacheDir
            )
            (flagToMaybe projectConfigHttpTransport)
            (flagToMaybe projectConfigIgnoreExpiry)
            (fromNubList projectConfigProgPathExtra)

-- | Resolve the project configuration, with all its optional fields, into
-- 'SolverSettings' with no optional fields (by applying defaults).
resolveSolverSettings :: ProjectConfig -> SolverSettings
resolveSolverSettings
    ProjectConfig
        { projectConfigShared
        , projectConfigLocalPackages
        , projectConfigSpecificPackage
        } =
        SolverSettings{..}
      where
        cabalPkgname = mkPackageName "Cabal"

        profilingDynamicConstraint =
            ( UserConstraint
                (UserAnySetupQualifier cabalPkgname)
                (PackagePropertyVersion $ orLaterVersion (mkVersion [3, 13, 0]))
            , ConstraintSourceProfiledDynamic
            )

        profDynEnabledGlobally = fromFlagOrDefault False (packageConfigProfShared projectConfigLocalPackages)

        profDynEnabledAnyLocally =
            or
                [ fromFlagOrDefault False (packageConfigProfShared ppc)
                | (_, ppc) <- Map.toList (getMapMappend projectConfigSpecificPackage)
                ]

        -- Add a setup.Cabal >= 3.13 constraint if prof+dyn is enabled globally
        -- or any package in the project enables it.
        solverCabalLibConstraints =
            [profilingDynamicConstraint | profDynEnabledGlobally || profDynEnabledAnyLocally]

        solverSettingRemoteRepos = fromNubList projectConfigRemoteRepos
        solverSettingLocalNoIndexRepos = fromNubList projectConfigLocalNoIndexRepos
        solverSettingConstraints = solverCabalLibConstraints ++ projectConfigConstraints
        solverSettingFlagAssignment = packageConfigFlagAssignment projectConfigLocalPackages
        solverSettingFlagAssignments =
            fmap
                packageConfigFlagAssignment
                (getMapMappend projectConfigSpecificPackage)
        solverSettingAllowOlder = fromMaybe mempty projectConfigAllowOlder
        solverSettingAllowNewer = fromMaybe mempty projectConfigAllowNewer
        solverSettingIndexState = flagToMaybe projectConfigIndexState

        ProjectConfigShared{..} = defaults <> projectConfigShared

        defaults =
            mempty
                { projectConfigAllowOlder = Just (AllowOlder mempty)
                , projectConfigAllowNewer = Just (AllowNewer mempty)
                }

-- | Resolve the project configuration, with all its optional fields, into
-- 'BuildTimeSettings' with no optional fields (by applying defaults).
resolveBuildTimeSettings ::
    Logger ->
    CabalDirLayout ->
    ProjectConfig ->
    BuildTimeSettings
resolveBuildTimeSettings
    logger
    CabalDirLayout
        { cabalLogsDirectory
        }
    ProjectConfig
        { projectConfigShared =
            ProjectConfigShared
                { projectConfigRemoteRepos
                , projectConfigLocalNoIndexRepos
                , projectConfigProgPathExtra
                }
        , projectConfigBuildOnly
        } =
        BuildTimeSettings{..}
      where
        buildSettingDryRun = fromFlag projectConfigDryRun
        buildSettingSummaryFile = fromNubList projectConfigSummaryFile
        -- buildSettingLogDirectory  -- defined below, more complicated
        -- buildSettingLogger  -- defined below, more complicated
        buildSettingNumJobs = determineNumJobs projectConfigNumJobs
        buildSettingKeepGoing = fromFlag projectConfigKeepGoing
        buildSettingOfflineMode = fromFlag projectConfigOfflineMode
        buildSettingKeepTempFiles = fromFlag projectConfigKeepTempFiles
        buildSettingRemoteRepos = fromNubList projectConfigRemoteRepos
        buildSettingLocalNoIndexRepos = fromNubList projectConfigLocalNoIndexRepos
        buildSettingCacheDir = fromFlag projectConfigCacheDir
        buildSettingHttpTransport = flagToMaybe projectConfigHttpTransport
        buildSettingIgnoreExpiry = fromFlag projectConfigIgnoreExpiry
        buildSettingProgPathExtra = fromNubList projectConfigProgPathExtra

        ProjectConfigBuildOnly{..} =
            defaults
                <> projectConfigBuildOnly

        defaults =
            mempty
                { projectConfigDryRun = toFlag False
                , projectConfigKeepGoing = toFlag False
                , projectConfigOfflineMode = toFlag False
                , projectConfigKeepTempFiles = toFlag False
                , projectConfigIgnoreExpiry = toFlag False
                }

        -- The logging logic: where the logs go and what logger. A unit's
        -- logs are a directory, one file per edge (Latti.Build), so that
        -- edges of one unit running at once never share a file.
        --
        -- A given log-file template wins, but nothing in latti sets one.
        -- Otherwise the default location, in a serial build too: a
        -- dependency's output is the log's, and the terminal shows its
        -- progress and, when it fails, the end of its log (DESIGN.md §13,
        -- "Terminal output").
        buildSettingLogDirectory ::
            Maybe
                ( Compiler ->
                  Platform ->
                  PackageId ->
                  UnitId ->
                  FilePath
                )
        buildSettingLogDirectory
            | useDefaultTemplate = Just (substLogFileName defaultTemplate)
            | otherwise = fmap substLogFileName givenTemplate

        defaultTemplate =
            toPathTemplate $
                cabalLogsDirectory
                    </> "$compiler"
                    </> "$libname"
        givenTemplate = flagToMaybe projectConfigLogFile

        useDefaultTemplate = not (isJust givenTemplate)

        substLogFileName ::
            PathTemplate ->
            Compiler ->
            Platform ->
            PackageId ->
            UnitId ->
            FilePath
        substLogFileName template compiler platform pkgid uid =
            fromPathTemplate (substPathTemplate env template)
          where
            env =
                initialPathTemplateEnv
                    pkgid
                    uid
                    (compilerInfo compiler)
                    platform

        buildSettingLogger = logger
        buildSettingToolVerbosity = fromFlag projectConfigVerbosity

---------------------------------------------
-- Defaults
--

-- | The configuration latti uses where cabal-install would consult its
-- user-wide config file. The caller layers command-line settings on top.
--
-- * The compiler is GHC (@ghc@ on the PATH unless @with-compiler:@ or @-w@
--   says otherwise).
-- * The only package repository is hackage.haskell.org, verified with
--   hackage-security against the root keys cabal-install ships.
-- * The package cache (index and tarballs) and the build logs are latti's
--   own, under its cache root (see "Latti.Directories").
-- * Test suites run with Cabal's default test flags (logs named after the
--   package and suite, @show-details: direct@), as in cabal-install.
-- * Test suites and benchmarks of workspace packages read from a directory
--   or a @.cabal@ file (not @hackage:@ entries) are always enabled
--   (@DESIGN.md@ §6). This makes them solver constraints: a test suite whose
--   dependencies cannot be satisfied makes planning fail, naming it, rather
--   than being silently left out. The escape hatch is @buildable: False@.
defaultProjectConfig :: IO ProjectConfig
defaultProjectConfig = do
    cacheDir <- defaultPackageCacheDir
    logsDir <- defaultLogsDir
    return
        mempty
            { projectConfigShared =
                mempty
                    { projectConfigHcFlavor = Flag GHC
                    , projectConfigRemoteRepos = toNubList [hackageRepo]
                    }
            , projectConfigBuildOnly =
                mempty
                    { projectConfigCacheDir = Flag cacheDir
                    , projectConfigLogsDir = Flag logsDir
                    }
            , projectConfigAllPackages =
                mempty
                    { packageConfigTestHumanLog = testHumanLog defaultTestFlags
                    , packageConfigTestMachineLog = testMachineLog defaultTestFlags
                    , packageConfigTestShowDetails = testShowDetails defaultTestFlags
                    , packageConfigTestKeepTix = testKeepTix defaultTestFlags
                    , packageConfigTestFailWhenNoTestSuites = testFailWhenNoTestSuites defaultTestFlags
                    }
            , projectConfigLocalPackages =
                mempty
                    { packageConfigTests = Flag True
                    , packageConfigBenchmarks = Flag True
                    }
            }

-- | hackage.haskell.org, as cabal-install configures it by default.
hackageRepo :: RemoteRepo
hackageRepo =
    RemoteRepo
        { remoteRepoName = RepoName "hackage.haskell.org"
        , remoteRepoURI = URI "http:" (Just (URIAuth "" "hackage.haskell.org" "")) "/" "" ""
        , remoteRepoRootKeys = hackageRootKeys
        , remoteRepoKeyThreshold = 3
        }

-- | The hackage.haskell.org root keys cabal-install ships, copied from its
-- "Distribution.Client.Config". They bootstrap trust in the repository and
-- need updating when the root keys change. Key owners are listed in
-- cabal-install's copy; see https://github.com/haskell-infra/hackage-root-keys
hackageRootKeys :: [String]
hackageRootKeys =
    [ "fe331502606802feac15e514d9b9ea83fee8b6ffef71335479a2e68d84adc6b0"
    , "1ea9ba32c526d1cc91ab5e5bd364ec5e9e8cb67179a471872f6e26f0ae773d42"
    , "0a5c7ea47cd1b15f01f5f51a33adda7e655bc0f0b0615baa8e271f4c3351e21d"
    , "51f0161b906011b52c6613376b1ae937670da69322113a246a09f807c62f6921"
    , "d26e46f3b631aae1433b89379a6c68bd417eb5d1c408f0643dcc07757fece522"
    , "c7de58fc6a224b92b5b513f26fbb8b370f2d97c7cfe0075a951314a55734be93"
    ]

---------------------------------------------
-- Reading the project file
--

-- | Find the root of this project: the first directory containing
-- @cabal.project@, starting from the current directory and going up. The
-- search stops at the user's home directory or the filesystem root, and then
-- the project is implicit and rooted at the current directory.
findProjectRoot :: IO ProjectRoot
findProjectRoot = do
    startdir <- getCurrentDirectory
    homedir <- getHomeDirectory
    let go dir
            | isDrive dir || dir == homedir = return (ProjectRootImplicit startdir)
            | otherwise = do
                exists <- doesFileExist (dir </> defaultProjectFile)
                if exists
                    then return (ProjectRootExplicit dir defaultProjectFile)
                    else go (takeDirectory dir)
    go startdir

-- | Read the workspace: the project file, as configuration, and the
-- project's packages. Without a project file, the project is the package
-- in the project root directory (@packages: .@).
--
-- The reading is planning's first stage, run as tasks in the engine
-- ("Latti.Workspace"; DESIGN.md §8), in a session that starts from what
-- the last run kept ("Latti.Planning"): over a project file and
-- @.cabal@ files that stand, no task is computed, and the workspace is
-- read back as it was kept. The tasks return errors and
-- warnings as values, and this reports them in a fixed order: problems
-- in the project file are fatal and reported all together; then the
-- entries of @packages:@ that name no package ('BadPackageLocations');
-- then, package by package, the warnings of its @.cabal@ file or the
-- errors that stop there ('PackageFileError').
--
-- The build directory and its cache directory are created once the
-- packages are found, which 'rebuildInstallPlan' assumes. What the
-- session keeps is written then, so a run that finds no project leaves
-- no build directory behind.
readWorkspace ::
    Logger ->
    DistDirLayout ->
    IO (ProjectConfig, [PackageSpecifier (SourcePackage PackageLocation)])
readWorkspace logger layout@DistDirLayout{distProjectRootDirectory = root, distProjectFile, distDirectory, distProjectCacheDirectory} = do
    let projectFile = distProjectFile ""
        badProjectFile errs = die' $ unlines (map (renderProjectFileError projectFile) errs)
    kept <- loadPlanning logger layout
    session <- resumeSession (workspaceTasks runningLatti root projectFile) kept
    file <- either badProjectFile return =<< fetch session Workspace.Project
    config <- case file of
        Nothing ->
            return
                mempty
                    { projectPackages = ["."]
                    , projectConfigProvenance = Set.singleton Implicit
                    }
        Just pf -> case projectFileToConfig projectFile pf of
            Left errs -> die' $ unlines (map ((projectFile ++ ": ") ++) errs)
            Right config -> return config
    members <-
        fetch session Workspace.Packages >>= \case
            Left (BadProjectFile errs) -> badProjectFile errs
            Left (BadLocations problems) -> throwIO (BadPackageLocations (projectConfigProvenance config) problems)
            Right workspace -> return (workspaceMembers workspace)
    createDirectoryIfMissing True distDirectory
    createDirectoryIfMissing True distProjectCacheDirectory
    -- The tasks computed, in the order of their names as text, which is
    -- the set's.
    tasks <- computed session
    logDebug logger $
        if Set.null tasks
            then "The workspace stands: no planning task computed."
            else "Planning tasks computed: " ++ intercalate ", " (map show (Set.toList tasks))
    -- A session that computed nothing and digested no file anew keeps
    -- what it started from, and writes nothing.
    keeping <- sessionDatabase session
    when (keeping /= kept) (savePlanning layout keeping)
    local <- for members $ \Member{memberDirectory, memberCabalFile, memberPackage} ->
        case memberPackage of
            Left errors -> throwIO (PackageFileError memberCabalFile errors)
            Right (model, unknown) -> do
                warnUnknownFields logger memberCabalFile unknown
                return $
                    SpecificSourcePackage
                        SourcePackage
                            { srcpkgPackageId = modelPackageId model
                            , srcpkgModel = model
                            , srcpkgSource = LocalUnpackedPackage (root </> memberDirectory)
                            , srcpkgDescrOverride = Nothing
                            }
    let named =
            [ NamedPackage pkgname [PackagePropertyVersion verrange]
            | PackageVersionConstraint pkgname verrange <- projectPackagesNamed config
            ]
    return (config, local ++ named)

-- | Turn the project file into configuration, parsing the values that need
-- Cabal's value parsers.
projectFileToConfig :: FilePath -> ProjectFile -> Either [String] ProjectConfig
projectFileToConfig projectFile ProjectFile{..} =
    case (concat [lefts named, lefts constraints, lefts allowNewer, lefts allowOlder]) of
        [] ->
            Right
                mempty
                    { projectPackages = [path | LocalPackage path <- pfPackages]
                    , projectPackagesNamed = rights named
                    , projectConfigProvenance = Set.singleton (Explicit configPath)
                    , projectConfigShared =
                        mempty
                            { projectConfigHcPath = maybe mempty Flag pfWithCompiler
                            , projectConfigConstraints =
                                [(c, ConstraintSourceProjectConfig configPath) | c <- rights constraints]
                            , projectConfigAllowNewer = AllowNewer <$> listToMaybe (rights allowNewer)
                            , projectConfigAllowOlder = AllowOlder <$> listToMaybe (rights allowOlder)
                            }
                    }
        errs -> Left errs
  where
    configPath = ProjectConfigPath (projectFile :| [])

    named =
        [ case (simpleParsec name, traverse simpleParsec mversion) of
            (Just pn, Just mv) -> Right (PackageVersionConstraint pn (maybe anyVersion thisVersion mv))
            (Nothing, _) -> Left ("packages: bad package name in 'hackage:" ++ name ++ "'")
            (_, Nothing) -> Left ("packages: bad version in 'hackage:" ++ name ++ "'")
        | HackagePackage name mversion <- pfPackages
        ]

    constraints =
        [ mapLeft (\err -> "constraints: cannot parse '" ++ c ++ "': " ++ err) (readUserConstraint c)
        | c <- pfConstraints
        ]

    allowNewer = relaxDeps "allow-newer" pfAllowNewer
    allowOlder = relaxDeps "allow-older" pfAllowOlder

    -- The elements of a field are parsed together, as cabal-install parses
    -- it, so that @all@ and @none@ mean what they mean there. A field that
    -- is not given, or has no elements, relaxes nothing.
    relaxDeps :: String -> [String] -> [Either String RelaxDeps]
    relaxDeps _ [] = []
    relaxDeps field xs =
        let joined = intercalate ", " xs
         in [ maybe
                ( Left $
                    field
                        ++ ": cannot parse '"
                        ++ joined
                        ++ "': expected a comma-separated list of DEP, PKG:DEP, *:DEP "
                        ++ "or PKG:^DEP, or 'all' or 'none'"
                )
                Right
                (simpleParsec joined)
            ]

    mapLeft :: (e -> e') -> Either e a -> Either e' a
    mapLeft f = either (Left . f) Right

---------------------------------------------
-- Finding packages in the project
--

-- | Exception thrown by 'readWorkspace': one message per bad entry.
data BadPackageLocations
    = BadPackageLocations (Set ProjectConfigProvenance) [String]
    deriving Show

instance Exception BadPackageLocations where
    displayException (BadPackageLocations provenance problems)
        | provenance == Set.singleton Implicit =
            unlines problems
                ++ "There is no cabal.project file in this directory or above it, so the "
                ++ "project is the package in the current directory."
        | otherwise = unlines problems

---------------------------------------------
-- Checking configuration sanity
--

data BadPerPackageCompilerPaths
    = BadPerPackageCompilerPaths [(PackageName, String)]
    deriving Show

instance Exception BadPerPackageCompilerPaths where
    displayException = renderBadPerPackageCompilerPaths

renderBadPerPackageCompilerPaths :: BadPerPackageCompilerPaths -> String
renderBadPerPackageCompilerPaths
    (BadPerPackageCompilerPaths ((pkgname, progname) : _)) =
        "The path to the compiler program (or programs used by the compiler) "
            ++ "cannot be specified on a per-package basis (i.e. setting the '"
            ++ progname
            ++ "-location' for package '"
            ++ prettyShow pkgname
            ++ "'). All packages have to use the same compiler."
renderBadPerPackageCompilerPaths _ = error "renderBadPerPackageCompilerPaths"

-- | The project configuration is not allowed to specify program locations for
-- programs used by the compiler as these have to be the same for each set of
-- packages.
--
-- We cannot check this until we know which programs the compiler uses, which
-- in principle is not until we've configured the compiler.
--
-- Throws 'BadPerPackageCompilerPaths'
checkBadPerPackageCompilerPaths ::
    [ConfiguredProgram] ->
    Map PackageName PackageConfig ->
    IO ()
checkBadPerPackageCompilerPaths compilerPrograms packagesConfig =
    case [ (pkgname, progname)
         | let compProgNames = Set.fromList (map programId compilerPrograms)
         , (pkgname, pkgconf) <- Map.toList packagesConfig
         , progname <- Map.keys (getMapLast (packageConfigProgramPaths pkgconf))
         , progname `Set.member` compProgNames
         ] of
        [] -> return ()
        ps -> throwIO (BadPerPackageCompilerPaths ps)

