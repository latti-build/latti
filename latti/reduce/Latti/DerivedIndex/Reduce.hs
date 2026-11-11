-- | What the derived index ("Latti.DerivedIndex") stores of a @.cabal@
-- revision: the file read by @cabal-parsing-description@ and reduced by
-- @pubgrub-cabal@'s 'toStored'.
--
-- It is the one place @latti@ reads a @.cabal@ file with @Cabal-syntax@, in
-- a library of its own so that the compiler holds the rest of @latti@ to
-- the package model (DESIGN.md §7). Only @latti update@ runs it. A solve
-- reads the model of a release the store lacks, converted at the solver's
-- boundary to what 'toStored' makes of the same file
-- (@solver-differential@); the store keeps this reading until a change of
-- its format replaces it (DESIGN.md §16).
module Latti.DerivedIndex.Reduce (
    reduce,
) where

import qualified Data.ByteString as BS

import Distribution.PackageDescription.Flat (parseGenericPackageDescriptionMaybe)
import PubGrub.Cabal.Flatten (StoredRelease, toStored)

-- | A revision's stored form. A file that does not parse is 'Nothing', and
-- is left out of the store.
reduce :: BS.ByteString -> Maybe StoredRelease
reduce = fmap toStored . parseGenericPackageDescriptionMaybe
