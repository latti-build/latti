{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}

-- | Planning's first stage (DESIGN.md §8): the workspace, which is the
-- project file and the package model of every workspace package, read
-- with no compiler and no solver. The start of the unconfigured target
-- graph.
--
-- The stage is planning tasks ("Latti.Engine.Task"; DESIGN.md §11).
-- Nothing here reads the world but the inputs: the project file, a
-- file's contents, the @.cabal@ files of a directory, and the register
-- that says which @latti@ is running. Every other key is a pure function
-- of the keys it declares it needs. A value names a key in two places:
-- the project file names the packages, and a package's directory names
-- its @.cabal@ file.
--
-- Every task is kept between sessions: its value has a serialised form,
-- so a session started from what an earlier one kept computes a task
-- only when something it fetched changed. A task is the same task in
-- every session, then, and nothing decides what it computes but its key
-- and the keys it fetches. That is why the project file is an input with
-- a fixed name and not a file named by its path, and why every task
-- needs the running @latti@.
--
-- A path here is as the project file spells it: relative to the project
-- root, or absolute, or climbing out of it (@../sibling@), so it is not a
-- rooted path ("Latti.Path"). The inputs resolve it against the root.
module Latti.Workspace (
    -- * The workspace
    Workspace (..),
    Member (..),
    WorkspaceError (..),

    -- * Its keys
    Key (..),
    workspaceTasks,

    -- * Kept values
    binary,
    codec,
) where

import Data.Binary (Binary (..), Get, Put)
import Data.Binary.Get (runGetOrFail)
import Data.Binary.Put (runPut)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Lazy as LBS
import Data.Either (partitionEithers)
import Data.List (sort)
import Data.List.NonEmpty (NonEmpty)
import Data.Traversable (for)
import GHC.Generics (Generic)
import System.FilePath (takeDirectory, takeExtension, (</>))
import qualified System.FilePath.Posix as Posix
import System.OsPath (OsPath)

import Latti.Engine.Digest (hashDigests, hashString)
import Latti.Engine.Task
import Latti.Fields.Field (Name (..))
import Latti.Fields.Position (Position)
import Latti.Package (Package)
import Latti.Package.Read (workspacePackage)
import Latti.Path (fromFilePath, toFilePath)
import Latti.ProjectFile (PackageEntry (..), ProjectFile (..), ProjectFileError, parseProjectFile)

-- | What the project is made of, before anything is resolved.
data Workspace = Workspace
    { workspaceProject :: Maybe ProjectFile
    -- ^ The project file. Without one, the project is the package in the
    -- project root (@packages: .@).
    , workspaceMembers :: [Member]
    -- ^ The packages @packages:@ gives by path, in its order.
    }
    deriving (Generic)

instance Binary Workspace

-- | A workspace package at a path.
data Member = Member
    { memberDirectory :: FilePath
    , memberCabalFile :: FilePath
    , memberPackage :: Either (NonEmpty String) (Package, [Name Position])
    -- ^ Its model, with the fields of its file that are no field of
    -- cabal's, or every error the model found in the file.
    }

instance Binary Member where
    put (Member dir cabalFile model) = put dir >> put cabalFile >> putModel model
    get = Member <$> get <*> get <*> getModel

data WorkspaceError
    = -- | The project file does not read: every error, in source order.
      BadProjectFile [ProjectFileError]
    | -- | Entries of @packages:@ that name no package: one message each,
      -- in the field's order.
      BadLocations [String]
    deriving (Generic)

instance Binary WorkspaceError

data Key a where
    -- | Register: the running @latti@ (DESIGN.md §11). It has no value to
    -- compute with. Every task needs it, so that what one @latti@
    -- computed, another computes again.
    Latti :: Key ()
    -- | Input: the project file's contents, if there is one. The name is
    -- fixed and the invocation says which file it is, so that a trace
    -- made over one project file does not stand over another.
    ProjectFileContents :: Key (Maybe ByteString)
    -- | Input: a file's contents, if it exists.
    FileContents :: FilePath -> Key (Maybe ByteString)
    -- | Input: the names of the @.cabal@ files in a directory, sorted, if
    -- the directory exists. Not its whole listing: an entry that comes or
    -- goes beside them is no change to a package's location. The build
    -- directory that @latti@ makes in the project root is such an entry,
    -- and a first run would leave the second a changed listing.
    CabalFiles :: FilePath -> Key (Maybe [FilePath])
    -- | The project file, if there is one.
    Project :: Key (Either [ProjectFileError] (Maybe ProjectFile))
    -- | Where the package of a @packages:@ entry is: its directory and
    -- its @.cabal@ file. An entry is a directory holding exactly one
    -- @.cabal@ file, or a @.cabal@ file.
    Location :: FilePath -> Key (Either String (FilePath, FilePath))
    -- | A workspace package's @.cabal@ file, read.
    PackageFile :: FilePath -> Key (Either (NonEmpty String) (Package, [Name Position]))
    -- | The whole stage: the project file and every package it gives by
    -- path.
    Packages :: Key (Either WorkspaceError Workspace)

-- | The stage's keys, for the running @latti@, a project root and its
-- project file.
--
-- The first says what tells one @latti@ from another: a session started
-- from what another @latti@ kept computes every task.
workspaceTasks :: Source () -> FilePath -> FilePath -> Tasks Key
workspaceTasks latti root projectFile = Tasks{keyName = KeyName . name, keyNamed = named, keyDefinition = definition}
  where
    name :: Key a -> String
    name = \case
        Latti -> "latti"
        ProjectFileContents -> "project-file"
        FileContents path -> "file " ++ path
        CabalFiles path -> "cabal-files " ++ path
        Project -> "project"
        Location entry -> "location " ++ entry
        PackageFile file -> "package-file " ++ file
        Packages -> "workspace"

    -- The key of a name: what 'name' writes, read back.
    named :: KeyName -> Maybe (SomeKey Key)
    named (KeyName text) = case break (== ' ') text of
        ("latti", "") -> Just (SomeKey Latti)
        ("project-file", "") -> Just (SomeKey ProjectFileContents)
        ("file", ' ' : path) -> Just (SomeKey (FileContents path))
        ("cabal-files", ' ' : path) -> Just (SomeKey (CabalFiles path))
        ("project", "") -> Just (SomeKey Project)
        ("location", ' ' : entry) -> Just (SomeKey (Location entry))
        ("package-file", ' ' : file) -> Just (SomeKey (PackageFile file))
        ("workspace", "") -> Just (SomeKey Packages)
        _ -> Nothing

    definition :: Key a -> Definition Key a
    definition = \case
        Latti -> Input latti
        ProjectFileContents -> Input (deferred (fileSource <$> fromFilePath (root </> projectFile)))
        FileContents path -> Input (deferred (fileSource <$> fromFilePath (root </> path)))
        CabalFiles path -> Input (deferred (cabalFiles <$> fromFilePath (root </> path)))
        Project -> Kept binary project
        Location entry -> Kept binary (location entry)
        PackageFile file -> Kept (codec putModel getModel) (packageFile file)
        Packages -> Kept binary workspace

    -- The listing is read to be digested, as every listing is, and the
    -- names are in their order as text, which is not the engine's.
    cabalFiles :: OsPath -> Source (Maybe [FilePath])
    cabalFiles dir = source $ \_ -> do
        entries <- listDirectoryIfExists dir >>= traverse (traverse toFilePath)
        let files = sort . filter ((== ".cabal") . takeExtension) <$> entries
            digest = maybe (hashString "no directory") (hashDigests . (hashString "cabal files" :) . map hashString) files
        return (digest, return files)

    -- A task's first round, which needs the running latti too: every
    -- task's does, so that no trace another latti made stands.
    first :: Needs Key x -> Needs Key x
    first needs = need Latti *> needs

    project :: Task Key (Either [ProjectFileError] (Maybe ProjectFile))
    project = compute (first (need ProjectFileContents)) (traverse parseProjectFile)

    -- An entry that is a directory is never read as a file. One that is
    -- not is read whole to learn whether it exists, which costs nothing
    -- for a @.cabal@ file, whose contents 'PackageFile' needs anyway.
    --
    -- A directory's @.cabal@ file is joined to it with @/@ on every
    -- platform, as an entry that names the file is written: the path
    -- names a 'PackageFile' key, and one file has one key.
    location :: FilePath -> Task Key (Either String (FilePath, FilePath))
    location entry =
        needing (first (need (CabalFiles entry))) $ \case
            Just files -> done $ case map (entry Posix.</>) files of
                [cabalFile] -> Right (entry, cabalFile)
                [] -> Left ("The package directory '" ++ entry ++ "' does not contain a .cabal file.")
                _ -> Left ("The package directory '" ++ entry ++ "' contains more than one .cabal file.")
            Nothing -> compute (need (FileContents entry)) $ \case
                Just _
                    | takeExtension entry == ".cabal" -> Right (takeDirectory entry, entry)
                    | otherwise -> Left ("The package location '" ++ entry ++ "' is a file but not a .cabal file.")
                Nothing -> Left ("The package location '" ++ entry ++ "' does not exist.")

    packageFile :: FilePath -> Task Key (Either (NonEmpty String) (Package, [Name Position]))
    packageFile file = compute (first (need (FileContents file))) $ \case
        Just bytes -> workspacePackage bytes
        Nothing -> Left (pure "The file does not exist.")

    -- Three rounds: the project file names the entries, and each entry's
    -- location names a @.cabal@ file.
    workspace :: Task Key (Either WorkspaceError Workspace)
    workspace =
        needing (first (need Project)) $ \case
            Left errors -> done (Left (BadProjectFile errors))
            Right file ->
                let entries = [path | LocalPackage path <- maybe [LocalPackage "."] pfPackages file]
                 in needing (for entries (need . Location)) $ \located -> case partitionEithers located of
                        (problems@(_ : _), _) -> done (Left (BadLocations problems))
                        ([], locations) ->
                            compute (for locations (need . PackageFile . snd)) $ \models ->
                                Right
                                    Workspace
                                        { workspaceProject = file
                                        , workspaceMembers = [Member dir cabalFile model | ((dir, cabalFile), model) <- zip locations models]
                                        }

-------------------------------------------------------------------------------
-- The values as they are kept
-------------------------------------------------------------------------------

-- | A value kept in the form its 'Binary' instance gives it.
binary :: Binary a => Codec a
binary = codec put get

-- | A value kept as these write it and read it. One whose bytes do not
-- read, or do not end where the value does, is no value: the task is
-- computed.
codec :: (a -> Put) -> Get a -> Codec a
codec putValue getValue =
    Codec
        { encode = LBS.toStrict . runPut . putValue
        , decode = \bytes -> case runGetOrFail getValue (LBS.fromStrict bytes) of
            Right (rest, _, a) | LBS.null rest -> Just a
            _ -> Nothing
        }

-- | A @.cabal@ file as read. A field's name is kept as its position and
-- its bytes: @latti-parsing@ gives 'Name' no serialised form.
putModel :: Either (NonEmpty String) (Package, [Name Position]) -> Put
putModel = put . fmap (fmap (map (\(Name position bytes) -> (position, bytes))))

getModel :: Get (Either (NonEmpty String) (Package, [Name Position]))
getModel = fmap (fmap (map (uncurry Name))) <$> get
