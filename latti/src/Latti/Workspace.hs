{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}

-- | Planning's first stage (DESIGN.md §8): the workspace, which is the
-- project file and the package model of every workspace package, read
-- with no compiler and no solver. The start of the unconfigured target
-- graph.
--
-- The stage is planning tasks ("Latti.Engine.Task"; DESIGN.md §11).
-- Nothing here reads a file but the two inputs, a file's contents and a
-- directory's entries; every other key is a pure function of the keys it
-- declares it needs. A value names a key in two places: the project
-- file names the packages, and a package's directory names its @.cabal@
-- file.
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
) where

import Data.ByteString (ByteString)
import Data.Either (partitionEithers)
import Data.List (sort)
import Data.List.NonEmpty (NonEmpty)
import Data.Traversable (for)
import System.FilePath (takeDirectory, takeExtension, (</>))

import Latti.Engine.Task
import Latti.Fields.Field (Name)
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

-- | A workspace package at a path.
data Member = Member
    { memberDirectory :: FilePath
    , memberCabalFile :: FilePath
    , memberPackage :: Either (NonEmpty String) (Package, [Name Position])
    -- ^ Its model, with the fields of its file that are no field of
    -- cabal's, or every error the model found in the file.
    }

data WorkspaceError
    = -- | The project file does not read: every error, in source order.
      BadProjectFile [ProjectFileError]
    | -- | Entries of @packages:@ that name no package: one message each,
      -- in the field's order.
      BadLocations [String]

data Key a where
    -- | Input: a file's contents, if it exists.
    FileContents :: FilePath -> Key (Maybe ByteString)
    -- | Input: a directory's entries, sorted, if it exists.
    DirectoryEntries :: FilePath -> Key (Maybe [FilePath])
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

-- | The stage's keys, for a project root and its project file.
workspaceTasks :: FilePath -> FilePath -> Tasks Key
workspaceTasks root projectFile = Tasks{keyName = KeyName . name, keyNamed = named, keyDefinition = definition}
  where
    name :: Key a -> String
    name = \case
        FileContents path -> "file " ++ path
        DirectoryEntries path -> "directory " ++ path
        Project -> "project"
        Location entry -> "location " ++ entry
        PackageFile file -> "package-file " ++ file
        Packages -> "workspace"

    -- The key of a name: what 'name' writes, read back.
    named :: KeyName -> Maybe (SomeKey Key)
    named (KeyName text) = case break (== ' ') text of
        ("file", ' ' : path) -> Just (SomeKey (FileContents path))
        ("directory", ' ' : path) -> Just (SomeKey (DirectoryEntries path))
        ("project", "") -> Just (SomeKey Project)
        ("location", ' ' : entry) -> Just (SomeKey (Location entry))
        ("package-file", ' ' : file) -> Just (SomeKey (PackageFile file))
        ("workspace", "") -> Just (SomeKey Packages)
        _ -> Nothing

    -- The tasks are computed in every session: their values have no
    -- serialised form yet, so nothing of them is kept.
    definition :: Key a -> Definition Key a
    definition = \case
        FileContents path -> Input (deferred (fileSource <$> fromFilePath (root </> path)))
        -- In the order of the names as text, which is not the engine's.
        DirectoryEntries path ->
            Input $
                reading
                    (fmap (fmap sort) . traverse (traverse toFilePath))
                    (deferred (listingSource <$> fromFilePath (root </> path)))
        Project -> Computed project
        Location entry -> Computed (location entry)
        PackageFile file -> Computed (packageFile file)
        Packages -> Computed workspace

    project :: Task Key (Either [ProjectFileError] (Maybe ProjectFile))
    project = compute (need (FileContents projectFile)) (traverse parseProjectFile)

    -- An entry that is a directory is never read as a file. One that is
    -- not is read whole to learn whether it exists, which costs nothing
    -- for a @.cabal@ file, whose contents 'PackageFile' needs anyway.
    location :: FilePath -> Task Key (Either String (FilePath, FilePath))
    location entry =
        needing (need (DirectoryEntries entry)) $ \case
            Just entries -> done $ case sort [entry </> e | e <- entries, takeExtension e == ".cabal"] of
                [cabalFile] -> Right (entry, cabalFile)
                [] -> Left ("The package directory '" ++ entry ++ "' does not contain a .cabal file.")
                _ -> Left ("The package directory '" ++ entry ++ "' contains more than one .cabal file.")
            Nothing -> compute (need (FileContents entry)) $ \case
                Just _
                    | takeExtension entry == ".cabal" -> Right (takeDirectory entry, entry)
                    | otherwise -> Left ("The package location '" ++ entry ++ "' is a file but not a .cabal file.")
                Nothing -> Left ("The package location '" ++ entry ++ "' does not exist.")

    packageFile :: FilePath -> Task Key (Either (NonEmpty String) (Package, [Name Position]))
    packageFile file = compute (need (FileContents file)) $ \case
        Just bytes -> workspacePackage bytes
        Nothing -> Left (pure "The file does not exist.")

    -- Three rounds: the project file names the entries, and each entry's
    -- location names a @.cabal@ file.
    workspace :: Task Key (Either WorkspaceError Workspace)
    workspace =
        needing (need Project) $ \case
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
