{-# LANGUAGE OverloadedStrings #-}

-- | The one warning about a @.cabal@ file (DESIGN.md §2): a field whose
-- name is no field of cabal's, in any section, is likely a misspelling
-- (@build-depend:@), which cabal would skip as Lattice does. A field
-- Lattice does not read is no warning; so a field cabal knows in a
-- section other than the one it is in is none either.
module Latti.Package.Warning
  ( unknownFields
  , cabalFieldNames
  ) where

import Data.Set (Set)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Set as Set

import Latti.Fields.Field (Field (..), Name (..))
import Latti.Package.Parse (desugar)

-- | The fields of a file that are no field of cabal's, in the order of
-- the file once a file without sections is given them ('desugar'). A
-- section cabal does not know is skipped whole, as cabal skips it; a
-- field named @x-@ something is the package's own.
unknownFields :: [Field ann] -> [Name ann]
unknownFields = concatMap top . desugar
  where
    top f = case f of
      Section (Name _ kind) _ fields
        | kind `Set.member` sections -> concatMap inner fields
        | otherwise -> []
      _ -> inner f
    inner f = case f of
      Field name@(Name _ n) _
        | n `Set.member` cabalFieldNames || "x-" `T.isPrefixOf` n -> []
        | otherwise -> [name]
      Section _ _ fields -> concatMap inner fields
    sections =
      Set.fromList
        [ "library", "foreign-library", "executable", "test-suite", "benchmark"
        , "flag", "source-repository", "custom-setup", "common"
        ]

-- | Every field name of cabal's grammars, of every section, and the
-- @import@ of a common stanza.
cabalFieldNames :: Set Text
cabalFieldNames =
  Set.fromList
    [ "asm-options", "asm-sources", "author", "autogen-includes", "autogen-modules"
    , "benchmark-module", "branch", "bug-reports", "build-depends", "build-tool-depends"
    , "build-tools", "build-type", "buildable", "c-sources", "cabal-version", "category"
    , "cc-options", "cmm-options", "cmm-sources", "code-generators", "copyright"
    , "cpp-options", "cxx-options", "cxx-sources", "data-dir", "data-files", "default"
    , "default-extensions", "default-language", "description", "exposed"
    , "exposed-modules", "extensions", "extra-bundled-libraries", "extra-doc-files"
    , "extra-dynamic-library-flavours", "extra-files", "extra-framework-dirs"
    , "extra-ghci-libraries", "extra-lib-dirs", "extra-lib-dirs-static"
    , "extra-libraries", "extra-libraries-static", "extra-library-flavours"
    , "extra-source-files", "extra-tmp-files", "frameworks", "ghc-options"
    , "ghc-prof-options", "ghc-prof-shared-options", "ghc-shared-options"
    , "ghcjs-options", "ghcjs-prof-options", "ghcjs-prof-shared-options"
    , "ghcjs-shared-options", "homepage", "hs-source-dir", "hs-source-dirs"
    , "hsc2hs-options", "hugs-options", "import", "include-dirs", "includes"
    , "install-includes", "jhc-options", "js-sources", "jspp-options", "ld-options"
    , "lib-version-info", "lib-version-linux", "license", "license-file"
    , "license-files", "location", "main-is", "maintainer", "manual", "mhs-options"
    , "mixins", "mod-def-file", "module", "name", "nhc98-options", "options"
    , "other-extensions", "other-languages", "other-modules", "package-url"
    , "pkgconfig-depends", "reexported-modules", "scope", "setup-depends"
    , "signatures", "stability", "subdir", "synopsis", "tag", "test-module"
    , "tested-with", "type", "version", "virtual-modules", "visibility"
    ]
