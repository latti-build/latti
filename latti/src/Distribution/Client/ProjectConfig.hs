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
--   @allow-newer:@) and rejects everything else. There are no conditionals,
--   no imports, no @cabal.project.local@ or @.freeze@ files, and no
--   user-wide config file: everything the global config used to supply is a
--   fixed default ('defaultProjectConfig').
-- * Project packages are local directories, local @.cabal@ files, or
--   packages by name from Hackage. Globs, tarballs and source repositories
--   are not supported.
-- * @.cabal@ files are parsed by this repository's own parser,
--   "Distribution.PackageDescription.Flat", which produces the same
--   'GenericPackageDescription' as @Cabal-syntax@'s on all of Hackage.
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

    -- * Project config files
    readProjectConfig,
    defaultProjectConfig,
    readSourcePackageCabalFile,
    readSourcePackageCabalFile',
    CabalFileParseError (..),

    -- * Packages within projects
    ProjectPackageLocation (..),
    BadPackageLocations (..),
    findProjectPackages,
    fetchAndReadSourcePackages,

    -- * Resolving configuration
    lookupLocalPackageConfig,
    projectConfigWithBuilderRepoContext,
    projectConfigWithSolverRepoContext,
    SolverSettings (..),
    resolveSolverSettings,
    BuildTimeSettings (..),
    resolveBuildTimeSettings,
    resolveNumJobsSetting,

    -- * Checking configuration
    checkBadPerPackageCompilerPaths,
    BadPerPackageCompilerPaths (..),

    -- * Globals
    maxNumFetchJobs,
) where

import Distribution.Parsec ( simpleParsec, showPWarningWithSource )
import Distribution.Pretty (prettyShow)
import Distribution.Verbosity (Verbosity)

import Distribution.Client.Dependency.Types (
    PreSolver (AlwaysModular),
 )
import Distribution.Client.DistDirLayout (
    CabalDirLayout (..),
    DistDirLayout (..),
    ProjectRoot (..),
    defaultProjectFile,
 )
import Distribution.Client.Errors.Parser
import Distribution.Client.GlobalFlags (
    RepoContext (..),
    withRepoContext',
 )
import Distribution.Client.ProjectConfig.Types
import Distribution.Client.RebuildMonad
import Distribution.Client.Types.AllowNewer
    ( AllowNewer(AllowNewer), AllowOlder(AllowOlder), RelaxDeps )
import Distribution.Client.Types.PackageLocation
    ( PackageLocation(LocalUnpackedPackage), UnresolvedPkgLoc )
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
import Distribution.Fields.ParseResult
import Distribution.Package
import Distribution.PackageDescription.Flat (
    parseGenericPackageDescription,
 )
import Distribution.Parsec.Source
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
    Flag,
    TestFlags (..),
    defaultTestFlags,
    flagToMaybe,
    fromFlag,
    fromFlagOrDefault,
    toFlag,
    pattern Flag,
 )
import Distribution.Simple.Utils (
    die',
    warn,
 )
import Distribution.Solver.Types.ConstraintSource
import Distribution.Solver.Types.PackageConstraint
import Distribution.Solver.Types.ProjectConfigPath
import Distribution.Solver.Types.Settings
import Distribution.Solver.Types.SourcePackage
import Distribution.System (
    Platform,
 )
import Distribution.Types.GenericPackageDescription (
    GenericPackageDescription,
 )
import Distribution.Types.PackageVersionConstraint (
    PackageVersionConstraint (..),
 )
import Distribution.Utils.NubList (
    fromNubList,
    toNubList,
 )
import Distribution.Verbosity (
    makeVerbose,
    modifyVerbosityFlags,
 )
import Distribution.Version

import Control.Monad.IO.Class (liftIO)
import qualified Data.ByteString as BS
import Data.Either (lefts, partitionEithers, rights)
import qualified Data.Map as Map
import qualified Data.Set as Set
import Network.URI (
    URI (..),
    URIAuth (..),
 )
import System.Directory (
    doesDirectoryExist,
    doesFileExist,
    getCurrentDirectory,
    getHomeDirectory,
 )
import System.FilePath

import Control.Exception (Exception (..), throwIO)
import Control.Monad (unless)
import Data.List (intercalate)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict (Map)
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Set (Set)
import Latti.Directories (
    defaultLogsDir,
    defaultPackageCacheDir,
    defaultStoreDir,
 )
import Latti.ProjectFile (
    PackageEntry (..),
    ProjectFile (..),
    parseProjectFile,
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

-- | Use a 'RepoContext' based on the 'BuildTimeSettings'.
projectConfigWithBuilderRepoContext ::
    Verbosity ->
    BuildTimeSettings ->
    (RepoContext -> IO a) ->
    IO a
projectConfigWithBuilderRepoContext verbosity BuildTimeSettings{..} =
    withRepoContext'
        verbosity
        buildSettingRemoteRepos
        buildSettingLocalNoIndexRepos
        buildSettingCacheDir
        buildSettingHttpTransport
        (Just buildSettingIgnoreExpiry)
        buildSettingProgPathExtra

-- | Use a 'RepoContext', but only for the solver. The solver does not use the
-- full facilities of the 'RepoContext' so we can get away with making one
-- that doesn't have an http transport. And that avoids having to have access
-- to the 'BuildTimeSettings'
projectConfigWithSolverRepoContext ::
    Verbosity ->
    ProjectConfigShared ->
    ProjectConfigBuildOnly ->
    (RepoContext -> IO a) ->
    IO a
projectConfigWithSolverRepoContext
    verbosity
    ProjectConfigShared{..}
    ProjectConfigBuildOnly{..} =
        withRepoContext'
            verbosity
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
        solverSettingPreferences = projectConfigPreferences
        solverSettingFlagAssignment = packageConfigFlagAssignment projectConfigLocalPackages
        solverSettingFlagAssignments =
            fmap
                packageConfigFlagAssignment
                (getMapMappend projectConfigSpecificPackage)
        solverSettingCabalVersion = flagToMaybe projectConfigCabalVersion
        solverSettingSolver = fromFlag projectConfigSolver
        solverSettingAllowOlder = fromMaybe mempty projectConfigAllowOlder
        solverSettingAllowNewer = fromMaybe mempty projectConfigAllowNewer
        solverSettingMaxBackjumps = case fromFlag projectConfigMaxBackjumps of
            n
                | n < 0 -> Nothing
                | otherwise -> Just n
        solverSettingReorderGoals = fromFlag projectConfigReorderGoals
        solverSettingCountConflicts = fromFlag projectConfigCountConflicts
        solverSettingFineGrainedConflicts = fromFlag projectConfigFineGrainedConflicts
        solverSettingMinimizeConflictSet = fromFlag projectConfigMinimizeConflictSet
        solverSettingStrongFlags = fromFlag projectConfigStrongFlags
        solverSettingAllowBootLibInstalls = fromFlag projectConfigAllowBootLibInstalls
        solverSettingOnlyConstrained = fromFlag projectConfigOnlyConstrained
        solverSettingIndexState = flagToMaybe projectConfigIndexState
        solverSettingActiveRepos = flagToMaybe projectConfigActiveRepos
        solverSettingIndependentGoals = fromFlag projectConfigIndependentGoals
        solverSettingPreferOldest = fromFlag projectConfigPreferOldest

        ProjectConfigShared{..} = defaults <> projectConfigShared

        defaults =
            mempty
                { projectConfigSolver = Flag AlwaysModular
                , projectConfigAllowOlder = Just (AllowOlder mempty)
                , projectConfigAllowNewer = Just (AllowNewer mempty)
                , projectConfigMaxBackjumps = Flag defaultMaxBackjumps
                , projectConfigReorderGoals = Flag (ReorderGoals False)
                , projectConfigCountConflicts = Flag (CountConflicts True)
                , projectConfigFineGrainedConflicts = Flag (FineGrainedConflicts True)
                , projectConfigMinimizeConflictSet = Flag (MinimizeConflictSet False)
                , projectConfigStrongFlags = Flag (StrongFlags False)
                , projectConfigAllowBootLibInstalls = Flag (AllowBootLibInstalls False)
                , projectConfigOnlyConstrained = Flag OnlyConstrainedNone
                , projectConfigIndependentGoals = Flag (IndependentGoals False)
                , projectConfigPreferOldest = Flag (PreferOldest False)
                }

-- | cabal-install's default limit on solver backjumps.
defaultMaxBackjumps :: Int
defaultMaxBackjumps = 4000

-- | Resolve the project configuration, with all its optional fields, into
-- 'BuildTimeSettings' with no optional fields (by applying defaults).
resolveBuildTimeSettings ::
    Verbosity ->
    CabalDirLayout ->
    ProjectConfig ->
    BuildTimeSettings
resolveBuildTimeSettings
    verbosity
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
        buildSettingOnlyDeps = fromFlag projectConfigOnlyDeps
        buildSettingOnlyDownload = fromFlag projectConfigOnlyDownload
        buildSettingSummaryFile = fromNubList projectConfigSummaryFile
        -- buildSettingLogFile       -- defined below, more complicated
        -- buildSettingLogVerbosity  -- defined below, more complicated
        buildSettingNumJobs = resolveNumJobsSetting projectConfigUseSemaphore projectConfigNumJobs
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
                , projectConfigOnlyDeps = toFlag False
                , projectConfigOnlyDownload = toFlag False
                , projectConfigKeepGoing = toFlag False
                , projectConfigOfflineMode = toFlag False
                , projectConfigKeepTempFiles = toFlag False
                , projectConfigIgnoreExpiry = toFlag False
                , projectConfigUseSemaphore = toFlag False
                }

        -- The logging logic: what log file to use and what verbosity.
        --
        -- If the --build-log option is set, use the provided location.
        -- Otherwise don't use logging, unless building in parallel (in which
        -- case the default location is used).
        buildSettingLogFile ::
            Maybe
                ( Compiler ->
                  Platform ->
                  PackageId ->
                  UnitId ->
                  FilePath
                )
        buildSettingLogFile
            | useDefaultTemplate = Just (substLogFileName defaultTemplate)
            | otherwise = fmap substLogFileName givenTemplate

        defaultTemplate =
            toPathTemplate $
                cabalLogsDirectory
                    </> "$compiler"
                    </> "$libname"
                        <.> "log"
        givenTemplate = flagToMaybe projectConfigLogFile

        useDefaultTemplate
            | isJust givenTemplate = False
            | isParallelBuild buildSettingNumJobs = True
            | otherwise = False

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

        -- If the user has specified --build-log, use more verbose logging.
        buildSettingLogVerbosity :: Verbosity
        buildSettingLogVerbosity
            | isJust givenTemplate = modifyVerbosityFlags makeVerbose verbosity
            | otherwise = verbosity

-- | Determine the number of jobs (ParStrat) from the project config
resolveNumJobsSetting ::
    -- | Whether to use a semaphore (-jsem)
    Flag Bool ->
    -- | The number of jobs to run concurrently
    Flag (Maybe Int) ->
    ParStratX Int
resolveNumJobsSetting projectConfigUseSemaphore projectConfigNumJobs =
    if fromFlagOrDefault False projectConfigUseSemaphore
        then UseSem (determineNumJobs projectConfigNumJobs)
        else case determineNumJobs projectConfigNumJobs of
            1 -> Serial
            n -> NumJobs (Just n)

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
-- * Package downloads go to cabal-install's package cache, so the two tools
--   share one index and one set of tarballs (see "Latti.Directories").
-- * The store and the build logs are latti's own.
-- * Test suites run with Cabal's default test flags (logs named after the
--   package and suite, @show-details: direct@), as in cabal-install.
-- * Test suites and benchmarks of local packages are always enabled
--   (@DESIGN.md@ §6). This makes them solver constraints: a test suite whose
--   dependencies cannot be satisfied makes planning fail, naming it, rather
--   than being silently left out. The escape hatch is @buildable: False@.
defaultProjectConfig :: IO ProjectConfig
defaultProjectConfig = do
    cacheDir <- defaultPackageCacheDir
    storeDir <- defaultStoreDir
    logsDir <- defaultLogsDir
    return
        mempty
            { projectConfigShared =
                mempty
                    { projectConfigHcFlavor = Flag GHC
                    , projectConfigRemoteRepos = toNubList [hackageRepo]
                    , projectConfigStoreDir = Flag storeDir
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
        , remoteRepoSecure = Just True
        , remoteRepoRootKeys = hackageRootKeys
        , remoteRepoKeyThreshold = 3
        , remoteRepoShouldTryHttps = True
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

-- | Read the project file, if there is one. Without one, the project is the
-- package in the project root directory (@packages: .@).
--
-- Problems in the project file are fatal and reported all together.
readProjectConfig ::
    Verbosity ->
    DistDirLayout ->
    Rebuild ProjectConfig
readProjectConfig verbosity distDirLayout = do
    let projectFile = distProjectFile distDirLayout ""
    exists <- liftIO $ doesFileExist projectFile
    if exists
        then do
            monitorFiles [monitorFileHashed projectFile]
            content <- liftIO $ BS.readFile projectFile
            case parseProjectFile content of
                Left errs ->
                    liftIO $ die' verbosity $ unlines (map (renderProjectFileError projectFile) errs)
                Right pf ->
                    case projectFileToConfig projectFile pf of
                        Left errs -> liftIO $ die' verbosity $ unlines (map ((projectFile ++ ": ") ++) errs)
                        Right config -> return config
        else do
            monitorFiles [monitorNonExistentFile projectFile]
            return
                mempty
                    { projectPackages = ["."]
                    , projectConfigProvenance = Set.singleton Implicit
                    }

-- | Turn the project file into configuration, parsing the values that need
-- Cabal's value parsers.
projectFileToConfig :: FilePath -> ProjectFile -> Either [String] ProjectConfig
projectFileToConfig projectFile ProjectFile{..} =
    case (concat [lefts named, lefts constraints, lefts allowNewer]) of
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

    -- The elements are parsed together, as cabal-install parses the field,
    -- so that @allow-newer: all@ and @none@ mean what they mean there.
    allowNewer :: [Either String RelaxDeps]
    allowNewer = case pfAllowNewer of
        [] -> []
        xs ->
            let joined = intercalate ", " xs
             in [ maybe
                    ( Left $
                        "allow-newer: cannot parse '"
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

-- | The location of a package as part of a project. Local file paths are
-- either absolute (if the user specified it as such) or they are relative
-- to the project root.
data ProjectPackageLocation
    = ProjectPackageLocalCabalFile FilePath
    | ProjectPackageLocalDirectory FilePath FilePath -- dir and .cabal file
    | ProjectPackageNamed PackageVersionConstraint
    deriving Show

-- | Exception thrown by 'findProjectPackages': one message per bad entry.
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

-- | Determines the location of all packages mentioned in the project
-- configuration. A local entry is a directory holding exactly one @.cabal@
-- file, or a @.cabal@ file.
--
-- Throws 'BadPackageLocations'.
findProjectPackages ::
    DistDirLayout ->
    ProjectConfig ->
    Rebuild [ProjectPackageLocation]
findProjectPackages
    DistDirLayout{distProjectRootDirectory}
    ProjectConfig{..} = do
        (problems, localPkgs) <- partitionEithers <$> traverse findLocal projectPackages
        unless (null problems)
            $ liftIO
            $ throwIO
            $ BadPackageLocations projectConfigProvenance problems
        return (localPkgs ++ map ProjectPackageNamed projectPackagesNamed)
      where
        findLocal :: String -> Rebuild (Either String ProjectPackageLocation)
        findLocal pkgloc = do
            -- The entry may be absolute or relative to the project root. Either
            -- way, </> does the right thing here. We keep relative paths
            -- relative.
            let abspath = distProjectRootDirectory </> pkgloc
            isDir <- liftIO $ doesDirectoryExist abspath
            isFile <- liftIO $ doesFileExist abspath
            if
                | isDir -> do
                    -- matchFileGlob also monitors the directory, so adding or
                    -- removing a .cabal file there is noticed.
                    matches <- matchFileGlob (globStarDotCabal pkgloc)
                    return $ case matches of
                        [cabalFile] -> Right (ProjectPackageLocalDirectory pkgloc cabalFile)
                        [] -> Left ("The package directory '" ++ pkgloc ++ "' does not contain a .cabal file.")
                        _ -> Left ("The package directory '" ++ pkgloc ++ "' contains more than one .cabal file.")
                | isFile && takeExtension pkgloc == ".cabal" ->
                    return (Right (ProjectPackageLocalCabalFile pkgloc))
                | isFile ->
                    return (Left ("The package location '" ++ pkgloc ++ "' is a file but not a .cabal file."))
                | otherwise -> do
                    monitorFiles [monitorNonExistentFile abspath]
                    return (Left ("The package location '" ++ pkgloc ++ "' does not exist."))

-- | A glob to find all the cabal files in a directory.
--
-- For a directory @some/dir/@, this is a glob of the form @some/dir/\*.cabal@.
-- The directory part can be either absolute or relative.
globStarDotCabal :: FilePath -> RootedGlob
globStarDotCabal dir =
    RootedGlob
        (if isAbsolute dir then FilePathRoot root else FilePathRelative)
        ( foldr
            (\d -> GlobDir [Literal d])
            (GlobFile [WildCard, Literal ".cabal"])
            dirComponents
        )
  where
    (root, dirComponents) = fmap splitDirectories (splitDrive dir)

-------------------------------------------------
-- Reading packages in the project
--

-- | Read the @.cabal@ files for a set of packages.
--
-- Note here is where we convert from project-root relative paths to absolute
-- paths.
fetchAndReadSourcePackages ::
    Verbosity ->
    [ProjectPackageLocation] ->
    Rebuild [PackageSpecifier (SourcePackage UnresolvedPkgLoc)]
fetchAndReadSourcePackages verbosity pkgLocations = do
    pkgsLocalDirectory <-
        sequenceA
            [ readSourcePackageLocalDirectory verbosity dir cabalFile
            | location <- pkgLocations
            , (dir, cabalFile) <- projectPackageLocal location
            ]

    let pkgsNamed =
            [ NamedPackage pkgname [PackagePropertyVersion verrange]
            | ProjectPackageNamed (PackageVersionConstraint pkgname verrange) <- pkgLocations
            ]

    return (pkgsLocalDirectory ++ pkgsNamed)
  where
    projectPackageLocal (ProjectPackageLocalDirectory dir file) = [(dir, file)]
    projectPackageLocal (ProjectPackageLocalCabalFile file) = [(takeDirectory file, file)]
    projectPackageLocal ProjectPackageNamed{} = []

-- | A helper for 'fetchAndReadSourcePackages' to handle the case of
-- 'ProjectPackageLocalDirectory' and 'ProjectPackageLocalCabalFile'.
-- We simply read the @.cabal@ file.
readSourcePackageLocalDirectory ::
    Verbosity ->
    -- | The package directory
    FilePath ->
    -- | The package @.cabal@ file
    FilePath ->
    Rebuild (PackageSpecifier (SourcePackage UnresolvedPkgLoc))
readSourcePackageLocalDirectory verbosity dir cabalFile = do
    monitorFiles [monitorFileHashed cabalFile]
    root <- askRoot
    let location = LocalUnpackedPackage (root </> dir)
    liftIO $
        fmap (mkSpecificSourcePackage location)
            . readSourcePackageCabalFile verbosity cabalFile
            =<< BS.readFile (root </> cabalFile)

-- | Make an appropriate @'PackageSpecifier' ('SourcePackage' (..))@ for a
-- given package from a given location.
mkSpecificSourcePackage ::
    PackageLocation FilePath ->
    GenericPackageDescription ->
    PackageSpecifier (SourcePackage UnresolvedPkgLoc)
mkSpecificSourcePackage location pkg =
    SpecificSourcePackage
        SourcePackage
            { srcpkgPackageId = packageId pkg
            , srcpkgDescription = pkg
            , srcpkgSource = fmap Just location
            , srcpkgDescrOverride = Nothing
            }

-- | Wrapper for the @.cabal@ file parser. It reports warnings on higher
-- verbosity levels and throws 'CabalFileParseError' on failure.
readSourcePackageCabalFile ::
    Verbosity ->
    FilePath ->
    BS.ByteString ->
    IO GenericPackageDescription
readSourcePackageCabalFile verbosity pkgfilename content =
    readSourcePackageCabalFile' (warn verbosity) pkgfilename content

-- | Like `readSourcePackageCabalFile`, but the `warn` function is an argument.
--
-- This is used when reading @.cabal@ files in indexes, where warnings should
-- generally be ignored.
readSourcePackageCabalFile' ::
    (String -> IO ()) ->
    FilePath ->
    BS.ByteString ->
    IO GenericPackageDescription
readSourcePackageCabalFile' logWarnings pkgfilename content =
    case runParseResult (withSource (PCabalFile (pkgfilename, content)) $ parseGenericPackageDescription content) of
        (warnings, Right pkg) -> do
            unless (null warnings) $
                logWarnings (formatWarnings . map (fmap renderCabalFileSource) $ warnings)
            return pkg
        (warnings, Left (mspecVersion, errors)) ->
            throwIO $ CabalFileParseError pkgfilename content errors mspecVersion warnings
  where
    formatWarnings warnings =
        "The package description file "
            ++ pkgfilename
            ++ " has warnings: "
            ++ unlines (map showPWarningWithSource warnings)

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

-- | The maximum amount of fetch jobs that can run concurrently.
-- For instance, this is used to limit the amount of concurrent downloads from
-- hackage.
maxNumFetchJobs :: Int
maxNumFetchJobs = 2
