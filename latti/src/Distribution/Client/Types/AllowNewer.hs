{-# LANGUAGE DeriveGeneric #-}

module Distribution.Client.Types.AllowNewer (
    AllowNewer (..),
    AllowOlder (..),
    RelaxDeps (..),
    mkRelaxDepSome,
    RelaxDepMod (..),
    RelaxDepScope (..),
    RelaxDepSubject (..),
    RelaxedDep (..),
    isRelaxDeps,
) where

import Distribution.Parsec (CabalParsing, Parsec (..), parsecLeadingCommaNonEmpty)
import Distribution.Types.PackageId (PackageId, PackageIdentifier (..))
import Distribution.Types.PackageName (PackageName, mkPackageName)
import Distribution.Types.Version (nullVersion)

import Control.Applicative (Alternative (..))
import Data.Foldable (Foldable (..))
import qualified Distribution.Compat.CharParsing as P
import GHC.Generics (Generic)

-- $setup
-- >>> import Distribution.Parsec

-- TODO: When https://github.com/haskell/cabal/issues/4203 gets tackled,
-- it may make sense to move these definitions to the Solver.Types
-- module

-- | 'RelaxDeps' in the context of upper bounds (i.e. for @--allow-newer@ flag)
newtype AllowNewer = AllowNewer {unAllowNewer :: RelaxDeps}
    deriving (Eq, Generic, Show)

-- | 'RelaxDeps' in the context of lower bounds (i.e. for @--allow-older@ flag)
newtype AllowOlder = AllowOlder {unAllowOlder :: RelaxDeps}
    deriving (Eq, Generic, Show)

-- | Generic data type for policy when relaxing bounds in dependencies.
-- Don't use this directly: use 'AllowOlder' or 'AllowNewer' depending
-- on whether or not you are relaxing an lower or upper bound
-- (respectively).
data RelaxDeps
    = -- | Ignore upper (resp. lower) bounds in some (or no) dependencies on the given packages.
      --
      -- @RelaxDepsSome []@ is the default, i.e. honor the bounds in all
      -- dependencies, never choose versions newer (resp. older) than allowed.
      RelaxDepsSome [RelaxedDep]
    | -- | Ignore upper (resp. lower) bounds in dependencies on all packages.
      --
      -- __Note__: This is should be semantically equivalent to
      --
      -- > RelaxDepsSome [RelaxedDep RelaxDepScopeAll RelaxDepModNone RelaxDepSubjectAll]
      --
      -- (TODO: consider normalising 'RelaxDeps' and/or 'RelaxedDep')
      RelaxDepsAll
    deriving (Eq, Generic, Show)

-- | Dependencies can be relaxed either for all packages in the install plan, or
-- only for some packages.
data RelaxedDep = RelaxedDep !RelaxDepScope !RelaxDepMod !RelaxDepSubject
    deriving (Eq, Generic, Show)

-- | Specify the scope of a relaxation, i.e. limit which depending
-- packages are allowed to have their version constraints relaxed.
data RelaxDepScope
    = -- | Apply relaxation in any package
      RelaxDepScopeAll
    | -- | Apply relaxation to in all versions of a package
      RelaxDepScopePackage !PackageName
    | -- | Apply relaxation to a specific version of a package only
      RelaxDepScopePackageId !PackageId
    deriving (Eq, Generic, Show)

-- | Modifier for dependency relaxation
data RelaxDepMod
    = -- | Default semantics
      RelaxDepModNone
    | -- | Apply relaxation only to @^>=@ constraints
      RelaxDepModCaret
    deriving (Eq, Generic, Show)

-- | Express whether to relax bounds /on/ @all@ packages, or a single package
data RelaxDepSubject
    = RelaxDepSubjectAll
    | RelaxDepSubjectPkg !PackageName
    deriving (Eq, Generic, Ord, Show)


instance Parsec RelaxedDep where
    parsec = P.char '*' *> relaxedDepStarP <|> (parsec >>= relaxedDepPkgidP)


-- continuation after *
relaxedDepStarP :: CabalParsing m => m RelaxedDep
relaxedDepStarP =
    RelaxedDep RelaxDepScopeAll
        <$ P.char ':'
        <*> modP
        <*> parsec
            <|> pure (RelaxedDep RelaxDepScopeAll RelaxDepModNone RelaxDepSubjectAll)

-- continuation after package identifier
relaxedDepPkgidP :: CabalParsing m => PackageIdentifier -> m RelaxedDep
relaxedDepPkgidP pid@(PackageIdentifier pn v)
    | pn == mkPackageName "all"
    , v == nullVersion =
        RelaxedDep RelaxDepScopeAll
            <$ P.char ':'
            <*> modP
            <*> parsec
                <|> pure (RelaxedDep RelaxDepScopeAll RelaxDepModNone RelaxDepSubjectAll)
    | v == nullVersion =
        RelaxedDep (RelaxDepScopePackage pn)
            <$ P.char ':'
            <*> modP
            <*> parsec
                <|> pure (RelaxedDep RelaxDepScopeAll RelaxDepModNone (RelaxDepSubjectPkg pn))
    | otherwise =
        RelaxedDep (RelaxDepScopePackageId pid) <$ P.char ':' <*> modP <*> parsec

modP :: P.CharParsing m => m RelaxDepMod
modP = RelaxDepModCaret <$ P.char '^' <|> pure RelaxDepModNone


instance Parsec RelaxDepSubject where
    parsec = RelaxDepSubjectAll <$ P.char '*' <|> pkgn
      where
        pkgn = do
            pn <- parsec
            pure $
                if pn == mkPackageName "all"
                    then RelaxDepSubjectAll
                    else RelaxDepSubjectPkg pn


-- |
--
-- >>> simpleParsec "all" :: Maybe RelaxDeps
-- Just RelaxDepsAll
--
-- >>> simpleParsec "none" :: Maybe RelaxDeps
-- Just (RelaxDepsSome [])
--
-- >>> simpleParsec "*, *" :: Maybe RelaxDeps
-- Just RelaxDepsAll
--
-- >>> simpleParsec "*:*" :: Maybe RelaxDeps
-- Just RelaxDepsAll
--
-- >>> simpleParsec "foo:bar, quu:puu" :: Maybe RelaxDeps
-- Just (RelaxDepsSome [RelaxedDep (RelaxDepScopePackage (PackageName "foo")) RelaxDepModNone (RelaxDepSubjectPkg (PackageName "bar")),RelaxedDep (RelaxDepScopePackage (PackageName "quu")) RelaxDepModNone (RelaxDepSubjectPkg (PackageName "puu"))])
--
-- This is not a glitch, even it looks like:
--
-- >>> simpleParsec ", all" :: Maybe RelaxDeps
-- Just RelaxDepsAll
--
-- >>> simpleParsec "" :: Maybe RelaxDeps
-- Nothing
instance Parsec RelaxDeps where
    parsec = do
        xs <- parsecLeadingCommaNonEmpty parsec
        pure $ case toList xs of
            [RelaxedDep RelaxDepScopeAll RelaxDepModNone RelaxDepSubjectAll] ->
                RelaxDepsAll
            [RelaxedDep RelaxDepScopeAll RelaxDepModNone (RelaxDepSubjectPkg pn)]
                | pn == mkPackageName "none" ->
                    mempty
            xs' -> mkRelaxDepSome xs'


-- | Return 'True' if 'RelaxDeps' specifies a non-empty set of relaxations
--
-- Equivalent to @isRelaxDeps = (/= 'mempty')@
isRelaxDeps :: RelaxDeps -> Bool
isRelaxDeps (RelaxDepsSome []) = False
isRelaxDeps (RelaxDepsSome (_ : _)) = True
isRelaxDeps RelaxDepsAll = True

-- | A smarter 'RelaxedDepsSome', @*:*@ is the same as @all@.
mkRelaxDepSome :: [RelaxedDep] -> RelaxDeps
mkRelaxDepSome xs
    | RelaxedDep RelaxDepScopeAll RelaxDepModNone RelaxDepSubjectAll `elem` xs =
        RelaxDepsAll
    | otherwise =
        RelaxDepsSome xs

-- | 'RelaxDepsAll' is the /absorbing element/
instance Semigroup RelaxDeps where
    -- identity element
    RelaxDepsSome [] <> r = r
    l@(RelaxDepsSome _) <> RelaxDepsSome [] = l
    -- absorbing element
    l@RelaxDepsAll <> _ = l
    (RelaxDepsSome _) <> r@RelaxDepsAll = r
    -- combining non-{identity,absorbing} elements
    (RelaxDepsSome a) <> (RelaxDepsSome b) = RelaxDepsSome (a ++ b)

-- | @'RelaxDepsSome' []@ is the /identity element/
instance Monoid RelaxDeps where
    mempty = RelaxDepsSome []
    mappend = (<>)

instance Semigroup AllowNewer where
    AllowNewer x <> AllowNewer y = AllowNewer (x <> y)

instance Semigroup AllowOlder where
    AllowOlder x <> AllowOlder y = AllowOlder (x <> y)

instance Monoid AllowNewer where
    mempty = AllowNewer mempty
    mappend = (<>)

instance Monoid AllowOlder where
    mempty = AllowOlder mempty
    mappend = (<>)
