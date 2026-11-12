{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE PackageImports #-}

-- | Lattice's reader for @cabal.project@.
--
-- Lattice takes @cabal.project@ as a starting point only (@DESIGN.md@ §4). It
-- reads a small set of top-level fields with Lattice's own semantics and
-- rejects everything else, loudly, so that a file written for cabal-install
-- never builds into something silently different:
--
-- * @packages:@ — the project's packages; see 'PackageEntry'.
-- * @with-compiler:@ — the compiler, a single path or program name.
-- * @constraints:@, @allow-newer:@ and @allow-older:@ — comma-separated
--   lists, returned as raw strings.
--
-- Any other field, and any section, is an error naming it and its line.
--
-- The module works on the field layer of @latti-parsing@ only. (latti also
-- depends on @Cabal-syntax@, which has a field layer of its own; the
-- package-qualified imports say which one is meant.) Values that
-- need @Cabal-syntax@'s value parsers (constraints, version ranges) are
-- returned as strings for a later step to interpret; this module does not
-- depend on @Cabal@, @Cabal-syntax@ or the solver.
module Latti.ProjectFile (
    -- * The project file
    ProjectFile (..),
    PackageEntry (..),

    -- * Reading
    parseProjectFile,

    -- * Errors
    ProjectFileError (..),
    renderProjectFileError,
) where

import Data.Binary (Binary)
import Data.ByteString (ByteString)
import qualified Data.Text as T
import Data.Char (isAlpha, isAlphaNum, isDigit, toLower)
import Data.Either (partitionEithers)
import Data.List (sortBy)
import Data.Ord (comparing)
import GHC.Generics (Generic)
import qualified "latti-parsing" Latti.Fields.Decode as Fields
import "latti-parsing" Latti.Fields.Field (sectionArgsToString)
import "latti-parsing" Latti.Fields.Parser (
    Field (..),
    FieldLine (..),
    Name (..),
    ParseError (..),
    readFields,
 )
import "latti-parsing" Latti.Fields.Position (Position (..))

-------------------------------------------------------------------------------
-- Types
-------------------------------------------------------------------------------

-- | What Lattice reads from a project file.
data ProjectFile = ProjectFile
    { pfPackages :: [PackageEntry]
    -- ^ every @packages:@ entry, in file order, across all @packages:@ fields
    , pfWithCompiler :: Maybe FilePath
    -- ^ the @with-compiler:@ value, if given
    , pfConstraints :: [String]
    -- ^ every @constraints:@ element, trimmed, in file order
    , pfAllowNewer :: [String]
    -- ^ every @allow-newer:@ element, trimmed, in file order
    , pfAllowOlder :: [String]
    -- ^ every @allow-older:@ element, trimmed, in file order
    }
    deriving (Eq, Show, Generic)

-- | The form planning keeps a project file it has read in
-- ("Latti.Workspace").
instance Binary ProjectFile

-- | One entry of @packages:@.
data PackageEntry
    = -- | A package by path: a directory holding a @.cabal@ file, or a
      -- @.cabal@ file itself. Relative to the project file's directory
      -- unless absolute. Returned exactly as written; nothing is resolved or
      -- checked on disk.
      LocalPackage FilePath
    | -- | @hackage:NAME@ or @hackage:NAME\@VERSION@: a package by name from the
      -- index, with an optional exact version.
      HackagePackage String (Maybe String)
    deriving (Eq, Show, Generic)

instance Binary PackageEntry

-- | An error, at a line of the project file.
data ProjectFileError = ProjectFileError
    { pfeLine :: Int
    -- ^ 1-based line number
    , pfeMessage :: String
    }
    deriving (Eq, Show, Generic)

instance Binary ProjectFileError

-- | Render an error as @FILE:LINE: message@.
renderProjectFileError :: FilePath -> ProjectFileError -> String
renderProjectFileError file (ProjectFileError line msg) =
    file ++ ":" ++ show line ++ ": " ++ msg

-------------------------------------------------------------------------------
-- Reading
-------------------------------------------------------------------------------

-- | Read a project file from its bytes.
--
-- Either the whole file is accepted, or every error found is returned, in
-- source order. Bytes that are not UTF-8 (DESIGN.md §14) and a field-layer
-- parse error each stop the reading, so each is always the only error.
parseProjectFile :: ByteString -> Either [ProjectFileError] ProjectFile
parseProjectFile input = case readFields <$> Fields.decode input of
    Left (Fields.InvalidUtf8 _ (Position row col)) ->
        Left [ProjectFileError row ("not UTF-8 at column " ++ show col)]
    Right (Left err) -> Left [fromParseError err]
    Right (Right fields) ->
        let (fieldErrs, items) = partitionEithers (concatMap readField fields)
            (pf, assembleErrs) = assemble items
         in case inSourceOrder (fieldErrs ++ assembleErrs) of
                [] -> Right pf
                errs -> Left errs

fromParseError :: ParseError -> ProjectFileError
fromParseError (ParseError (Position row col) expecting found) =
    ProjectFileError row $
        "parse error at column "
            ++ show col
            ++ ": unexpected "
            ++ found
            ++ ", expecting "
            ++ expecting

-- | Errors are produced field by field and then once more by 'assemble', so
-- they are put back in line order at the end. The sort is stable, so errors
-- on one line keep the order in which their entries appear.
inSourceOrder :: [ProjectFileError] -> [ProjectFileError]
inSourceOrder = sortBy (comparing pfeLine)

-- | What one field contributes, before the fields are put together.
data Item
    = ItemPackage PackageEntry
    | ItemWithCompiler Int FilePath
    | ItemConstraint String
    | ItemAllowNewer String
    | ItemAllowOlder String

-- | Put the contributions together in file order. The only rule that spans
-- fields is that @with-compiler:@ is given at most once; the later
-- occurrences are the errors.
assemble :: [Item] -> (ProjectFile, [ProjectFileError])
assemble items =
    ( ProjectFile
        { pfPackages = [p | ItemPackage p <- items]
        , pfWithCompiler = case compilers of
            (_, c) : _ -> Just c
            [] -> Nothing
        , pfConstraints = [c | ItemConstraint c <- items]
        , pfAllowNewer = [a | ItemAllowNewer a <- items]
        , pfAllowOlder = [a | ItemAllowOlder a <- items]
        }
    , case compilers of
        (firstLine, _) : rest ->
            [ ProjectFileError line $
                "with-compiler: given more than once (first on line "
                    ++ show firstLine
                    ++ ")"
            | (line, _) <- rest
            ]
        [] -> []
    )
  where
    compilers = [(line, c) | ItemWithCompiler line c <- items]

-- | Read one top-level field or section.
--
-- Names arrive lower-cased already ('Latti.Fields.Field.mkName' is
-- applied by the parser); they are lower-cased again here so that matching
-- does not rest on an invariant of another package.
readField :: Field Position -> [Either ProjectFileError Item]
readField (Section (Name (Position row _) name) args _) =
    [ Left . ProjectFileError row $
        "section '"
            ++ unwords (T.unpack name : [sectionArgsToString args | not (null args)])
            ++ "' is not supported"
    ]
readField (Field (Name (Position row _) name) ls) = case map toLower (T.unpack name) of
    "packages" -> map (fmap ItemPackage) (packagesField ls)
    "with-compiler" -> [withCompilerField row ls]
    "constraints" -> map (Right . ItemConstraint) (commaList ls)
    "allow-newer" -> map (Right . ItemAllowNewer) (commaList ls)
    "allow-older" -> map (Right . ItemAllowOlder) (commaList ls)
    other -> [Left (ProjectFileError row ("field '" ++ other ++ "' is not supported"))]

-------------------------------------------------------------------------------
-- packages:
-------------------------------------------------------------------------------

-- | Entries are separated by whitespace, commas, or both, and may continue
-- over any number of lines. Each entry is reported at its own line.
packagesField :: [FieldLine Position] -> [Either ProjectFileError PackageEntry]
packagesField ls =
    [ packageEntry row entry
    | FieldLine (Position row _) bs <- ls
    , entry <- words (map commaToSpace (T.unpack bs))
    ]
  where
    commaToSpace c = if c == ',' then ' ' else c

packageEntry :: Int -> String -> Either ProjectFileError PackageEntry
packageEntry row entry
    -- cabal-install reads a quoted entry as a Haskell string literal, so that a
    -- path may contain spaces. Lattice does not: taking the quotes as part
    -- of a path would point somewhere else without saying so.
    | take 1 entry == "\"" = failWith "quoted entries are not supported yet"
    | Just scheme <- urlScheme entry =
        if map toLower scheme == "hackage"
            then hackageEntry (drop (length scheme + 1) entry)
            else failWith ("'" ++ scheme ++ ":' entries are not supported yet")
    | any (`elem` globChars) entry = failWith "globs are not supported"
    | otherwise = Right (LocalPackage entry)
  where
    failWith msg =
        Left (ProjectFileError row ("packages: entry '" ++ entry ++ "': " ++ msg))
    globChars = "*?[]{}" :: String

    hackageEntry rest =
        let (name, atVersion) = break (== '@') rest
         in case atVersion of
                _
                    | not (isPackageName name) ->
                        failWith "expected hackage:NAME or hackage:NAME@VERSION, with NAME a package name"
                [] -> Right (HackagePackage name Nothing)
                _ : version
                    | isVersion version -> Right (HackagePackage name (Just version))
                    | otherwise ->
                        failWith "expected a version of dot-separated numbers after '@'"

-- | The URL scheme an entry starts with, if any: RFC 3986's
-- @ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )@ followed by a colon.
--
-- A one-letter scheme is a Windows drive (@C:\\src\\foo@, @C:/src/foo@) and
-- is a path, not a URL. Any longer scheme is taken as a URL, whether or not
-- @\/\/@ follows: a colon cannot appear in a portable path, since Windows
-- forbids it outside the drive, and an unknown scheme is far likelier than a
-- directory named @foo:bar@.
urlScheme :: String -> Maybe String
urlScheme entry = case span isSchemeChar entry of
    (scheme@(c : _ : _), ':' : _) | isAsciiAlpha c -> Just scheme
    _ -> Nothing
  where
    isSchemeChar x = isAsciiAlpha x || isDigit x || x `elem` ("+-." :: String)
    isAsciiAlpha x = (x >= 'a' && x <= 'z') || (x >= 'A' && x <= 'Z')

-- | A package name as cabal defines it: hyphen-separated components of
-- alphanumerics, each with at least one letter (so that @foo-1.0@ cannot be
-- read as a name).
isPackageName :: String -> Bool
isPackageName = all component . splitOn '-'
  where
    component c = not (null c) && all isAlphaNum c && any isAlpha c

-- | A version: one or more dot-separated runs of digits.
isVersion :: String -> Bool
isVersion = all component . splitOn '.'
  where
    component c = not (null c) && all isDigit c

-------------------------------------------------------------------------------
-- with-compiler:
-------------------------------------------------------------------------------

withCompilerField :: Int -> [FieldLine Position] -> Either ProjectFileError Item
withCompilerField row ls = case concatMap (\(FieldLine _ bs) -> words (T.unpack bs)) ls of
    [compiler] -> Right (ItemWithCompiler row compiler)
    [] -> Left (ProjectFileError row "with-compiler: expected a compiler path or program name")
    values ->
        Left . ProjectFileError row $
            "with-compiler: expected a single compiler path or program name, found "
                ++ show (length values)
                ++ " words"

-------------------------------------------------------------------------------
-- constraints:, allow-newer: and allow-older:
-------------------------------------------------------------------------------

-- | A comma-separated list over any number of lines. An element may itself
-- span lines (@foo@ on one line, @>= 1.0@ on the next), so the lines are
-- joined before splitting. Each element is trimmed and its internal
-- whitespace collapsed to single spaces.
--
-- Empty elements are dropped. That accepts the leading-comma style
-- (@, foo, bar@) and a trailing comma, which cabal-install's own list parsers
-- accept in some fields and not others; Lattice does not reproduce which.
commaList :: [FieldLine Position] -> [String]
commaList ls =
    filter (not . null) . map (unwords . words) . splitOn ',' $
        unwords [T.unpack bs | FieldLine _ bs <- ls]

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

-- | Split at every occurrence of a separator; @n@ separators give @n + 1@
-- pieces.
splitOn :: Char -> String -> [String]
splitOn sep s = case break (== sep) s of
    (piece, []) -> [piece]
    (piece, _ : rest) -> piece : splitOn sep rest
