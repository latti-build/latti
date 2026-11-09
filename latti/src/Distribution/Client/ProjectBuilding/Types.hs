-- | What building the plan's units came to: the outcome of each, for the
-- failure report ("Latti.Orchestration"). cabal-install's dry-run status
-- types are not here: the engine's traces say what would build
-- ("Latti.Build").
module Distribution.Client.ProjectBuilding.Types (
    -- * Build outcomes
    BuildOutcomes,
    BuildOutcome,
    BuildResult (..),
    BuildFailure (..),
    BuildFailureReason (..),
) where

import Distribution.Client.Types.BuildResults ( DocsResult, TestsResult )

import Control.Exception (Exception, SomeException)
import Data.Map.Strict (Map)
import Distribution.Package (PackageId, UnitId)

------------------------------------------------------------------------------
-- Build outcomes: result of the build
--

-- | A summary of the outcome for building a whole set of packages.
type BuildOutcomes = Map UnitId BuildOutcome

-- | A summary of the outcome for building a single package: either success
-- or failure.
type BuildOutcome = Either BuildFailure BuildResult

-- | Information arising from successfully building a single package.
data BuildResult = BuildResult
    { buildResultDocs :: DocsResult
    , buildResultTests :: TestsResult
    , buildResultLogFile :: Maybe FilePath
    }
    deriving Show

-- | Information arising from the failure to build a single package.
data BuildFailure = BuildFailure
    { buildFailureLogFile :: Maybe FilePath
    , buildFailureReason :: BuildFailureReason
    }
    deriving Show

instance Exception BuildFailure

-- | Detail on the reason that a package failed to build.
data BuildFailureReason
    = DependentFailed PackageId
    | -- | Not built: another unit's failure stopped the build, without
      -- @--keep-going@.
      BuildStopped
    | GracefulFailure String
    | DownloadFailed SomeException
    | UnpackFailed SomeException
    | ConfigureFailed SomeException
    | BuildFailed SomeException
    | TestsFailed SomeException
    | InstallFailed SomeException
    deriving Show
