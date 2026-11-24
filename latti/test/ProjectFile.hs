-- | Tests for "Latti.ProjectFile".
--
-- One case per rule: each accepted field, each way of separating and
-- continuing a list, each kind of @packages:@ entry, and each kind of error.
-- Every expectation is the full result, error messages included, so a change
-- to any message shows up here.
module Main (main) where

import Control.Monad (unless)
import Data.ByteString.Char8 qualified as B8
import Latti.ProjectFile
import System.Exit (exitFailure)

-- | A label, the input lines, and the expected result. Errors are given as
-- (line, message) pairs.
data Case = Case String [String] (Either [(Int, String)] ProjectFile)

main :: IO ()
main = do
    bad <- concat <$> mapM run cases
    renderOk <- checkRender
    let failures = length bad + (if renderOk then 0 else 1)
    unless (failures == 0) $ do
        putStrLn (show failures ++ " of " ++ show (length cases + 1) ++ " cases failed")
        exitFailure
    putStrLn (show (length cases + 1) ++ " cases passed")

run :: Case -> IO [String]
run (Case label input expected)
    | actual == expected' = pure []
    | otherwise = do
        putStrLn ("FAIL " ++ label)
        putStrLn ("  input:    " ++ show (unlines input))
        putStrLn ("  expected: " ++ show expected')
        putStrLn ("  actual:   " ++ show actual)
        pure [label]
  where
    actual = parseProjectFile (B8.pack (unlines input))
    expected' = either (Left . map (uncurry ProjectFileError)) Right expected

checkRender :: IO Bool
checkRender
    | actual == expected = pure True
    | otherwise = do
        putStrLn "FAIL renderProjectFileError"
        putStrLn ("  expected: " ++ show expected)
        putStrLn ("  actual:   " ++ show actual)
        pure False
  where
    actual = renderProjectFileError "cabal.project" (ProjectFileError 3 "field 'tests' is not supported")
    expected = "cabal.project:3: field 'tests' is not supported"

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

empty :: ProjectFile
empty = ProjectFile [] Nothing [] [] []

packages :: [PackageEntry] -> Either a ProjectFile
packages ps = Right empty{pfPackages = ps}

local :: [FilePath] -> [PackageEntry]
local = map LocalPackage

-------------------------------------------------------------------------------
-- Cases
-------------------------------------------------------------------------------

cases :: [Case]
cases =
    -- Empty and trivial files.
    [ Case "empty file" [] (Right empty)
    , Case "only comments and blank lines" ["-- a comment", "", "  -- indented comment"] (Right empty)
    , Case "empty packages field" ["packages:"] (Right empty)
    , Case "packages with only whitespace" ["packages:   ", "    "] (Right empty)
    , -- packages: separation and continuation.
      Case "one package" ["packages: foo"] (packages (local ["foo"]))
    , Case "space separated" ["packages: foo bar  baz"] (packages (local ["foo", "bar", "baz"]))
    , Case "comma separated" ["packages: foo,bar,baz"] (packages (local ["foo", "bar", "baz"]))
    , Case "comma and space separated" ["packages: foo, bar ,baz , qux"] (packages (local ["foo", "bar", "baz", "qux"]))
    , Case "leading and trailing commas" ["packages: ,foo,, bar,"] (packages (local ["foo", "bar"]))
    , Case "tab separated" ["packages: foo\tbar"] (packages (local ["foo", "bar"]))
    , Case "continuation lines" ["packages:", "  foo", "  bar baz", "  qux"] (packages (local ["foo", "bar", "baz", "qux"]))
    , Case "value on the first line and continuation" ["packages: foo", "  bar,", "  baz"] (packages (local ["foo", "bar", "baz"]))
    , Case "comments between continuation lines" ["packages:", "  foo", "-- comment", "  bar"] (packages (local ["foo", "bar"]))
    , Case "repeated packages accumulate in order" ["packages: a b", "with-compiler: ghc", "packages: c", "packages:", "  d"] (Right empty{pfPackages = local ["a", "b", "c", "d"], pfWithCompiler = Just "ghc"})
    , Case "braced packages field" ["packages: { foo bar }"] (packages (local ["foo", "bar"]))
    , -- packages: entry kinds.
      Case "local directory forms" ["packages: . ./ ../sibling sub/dir/ /abs/path ~/home"] (packages (local [".", "./", "../sibling", "sub/dir/", "/abs/path", "~/home"]))
    , Case "local .cabal file" ["packages: foo/foo.cabal ./bar.cabal"] (packages (local ["foo/foo.cabal", "./bar.cabal"]))
    , Case "windows paths" ["packages: C:\\src\\foo c:/src/bar ..\\baz"] (packages (local ["C:\\src\\foo", "c:/src/bar", "..\\baz"]))
    , Case "non-ascii path" ["packages: pkgs/caf\195\169"] (packages (local ["pkgs/caf\233"]))
    , Case "hackage by name" ["packages: hackage:text"] (packages [HackagePackage "text" Nothing])
    , Case "hackage with version" ["packages: hackage:text@2.1.1"] (packages [HackagePackage "text" (Just "2.1.1")])
    , Case "hackage hyphenated name" ["packages: hackage:ghc-lib-parser@9.12.1.20250314"] (packages [HackagePackage "ghc-lib-parser" (Just "9.12.1.20250314")])
    , Case "hackage name with digits" ["packages: hackage:base64-bytestring hackage:h2o hackage:x509"] (packages [HackagePackage "base64-bytestring" Nothing, HackagePackage "h2o" Nothing, HackagePackage "x509" Nothing])
    , Case "hackage scheme is case-insensitive" ["packages: Hackage:aeson"] (packages [HackagePackage "aeson" Nothing])
    , Case "mixed entry kinds in order" ["packages: ./a, hackage:b, c/c.cabal", "  hackage:d@1"] (packages [LocalPackage "./a", HackagePackage "b" Nothing, LocalPackage "c/c.cabal", HackagePackage "d" (Just "1")])
    , -- Other accepted fields.
      Case "with-compiler program name" ["with-compiler: ghc-9.12.4"] (Right empty{pfWithCompiler = Just "ghc-9.12.4"})
    , Case "with-compiler path" ["with-compiler: /opt/ghc/bin/ghc"] (Right empty{pfWithCompiler = Just "/opt/ghc/bin/ghc"})
    , Case "with-compiler on a continuation line" ["with-compiler:", "  ghc"] (Right empty{pfWithCompiler = Just "ghc"})
    , Case "constraints" ["constraints: foo >= 1.0, bar ==2.*"] (Right empty{pfConstraints = ["foo >= 1.0", "bar ==2.*"]})
    , Case "constraints whitespace collapsed" ["constraints:   foo    >=   1.0  ,\tbar  installed "] (Right empty{pfConstraints = ["foo >= 1.0", "bar installed"]})
    , Case "constraints element spanning lines" ["constraints: foo", "    >= 1.0 && < 2,", "  bar +flag"] (Right empty{pfConstraints = ["foo >= 1.0 && < 2", "bar +flag"]})
    , Case "constraints leading-comma style" ["constraints:", "    , foo == 1", "    , bar == 2"] (Right empty{pfConstraints = ["foo == 1", "bar == 2"]})
    , Case "constraints repeat and accumulate" ["constraints: a", "packages: .", "constraints: b, c"] (Right empty{pfPackages = local ["."], pfConstraints = ["a", "b", "c"]})
    , Case "empty constraints" ["constraints:"] (Right empty)
    , Case "allow-newer" ["allow-newer: base, foo:bar, *:template-haskell"] (Right empty{pfAllowNewer = ["base", "foo:bar", "*:template-haskell"]})
    , Case "allow-newer repeat and accumulate" ["allow-newer: all", "allow-newer:", "  foo,", "  bar"] (Right empty{pfAllowNewer = ["all", "foo", "bar"]})
    , Case "allow-older" ["allow-older: base, foo:bar, *:template-haskell, baz:^qux"] (Right empty{pfAllowOlder = ["base", "foo:bar", "*:template-haskell", "baz:^qux"]})
    , Case "allow-older repeat and accumulate" ["allow-older: all", "allow-older:", "  foo,", "  bar"] (Right empty{pfAllowOlder = ["all", "foo", "bar"]})
    , Case "allow-newer and allow-older are kept apart" ["allow-older: a", "allow-newer: b", "allow-older: c"] (Right empty{pfAllowNewer = ["b"], pfAllowOlder = ["a", "c"]})
    , Case "empty allow-older" ["allow-older:"] (Right empty)
    , Case "all fields together" ["packages: .", "with-compiler: ghc", "constraints: a < 2", "allow-newer: b", "allow-older: c"] (Right (ProjectFile (local ["."]) (Just "ghc") ["a < 2"] ["b"] ["c"]))
    , -- Case-insensitive field names.
      Case "upper-case field names" ["PACKAGES: a", "With-Compiler: ghc", "Constraints: c", "ALLOW-NEWER: d", "Allow-Older: e"] (Right (ProjectFile (local ["a"]) (Just "ghc") ["c"] ["d"] ["e"]))
    , -- Errors in packages entries.
      Case "git url" ["packages: git+https://github.com/haskell/text@main"] (Left [(1, "packages: entry 'git+https://github.com/haskell/text@main': 'git+https:' entries are not supported yet")])
    , Case "https tarball" ["packages: https://example.org/foo-1.0.tar.gz"] (Left [(1, "packages: entry 'https://example.org/foo-1.0.tar.gz': 'https:' entries are not supported yet")])
    , Case "http url" ["packages: http://example.org/foo-1.0.tar.gz"] (Left [(1, "packages: entry 'http://example.org/foo-1.0.tar.gz': 'http:' entries are not supported yet")])
    , Case "file url" ["packages: file:///src/foo"] (Left [(1, "packages: entry 'file:///src/foo': 'file:' entries are not supported yet")])
    , Case "file scheme without slashes" ["packages: file:foo"] (Left [(1, "packages: entry 'file:foo': 'file:' entries are not supported yet")])
    , Case "unknown scheme" ["packages: github:haskell/text"] (Left [(1, "packages: entry 'github:haskell/text': 'github:' entries are not supported yet")])
    , Case "url with glob characters is a url error" ["packages: https://example.org/*.tar.gz"] (Left [(1, "packages: entry 'https://example.org/*.tar.gz': 'https:' entries are not supported yet")])
    , Case "glob star" ["packages: */*.cabal"] (Left [(1, "packages: entry '*/*.cabal': globs are not supported")])
    , Case "glob question mark" ["packages: pkg?"] (Left [(1, "packages: entry 'pkg?': globs are not supported")])
    , Case "glob brackets" ["packages: pkg[12]"] (Left [(1, "packages: entry 'pkg[12]': globs are not supported")])
    , -- A brace glob is split at its comma like any entry, so it is reported
      -- as two entries; either way it is an error.
      Case "glob braces" ["packages: pkgs/{a,b}"] (Left [(1, "packages: entry 'pkgs/{a': globs are not supported"), (1, "packages: entry 'b}': globs are not supported")])
    , -- A value that starts with a brace is the field layer's braced form, so
      -- the braces never reach the entry reader.
      Case "leading braces are field syntax, not a glob" ["packages: {a,b}"] (packages (local ["a", "b"]))
    , Case "glob lone closing bracket" ["packages: a]"] (Left [(1, "packages: entry 'a]': globs are not supported")])
    , Case "quoted entry" ["packages: \"my dir\""] (Left [(1, "packages: entry '\"my': quoted entries are not supported yet")])
    , Case "hackage empty name" ["packages: hackage:"] (Left [(1, "packages: entry 'hackage:': expected hackage:NAME or hackage:NAME@VERSION, with NAME a package name")])
    , Case "hackage empty name with version" ["packages: hackage:@1.0"] (Left [(1, "packages: entry 'hackage:@1.0': expected hackage:NAME or hackage:NAME@VERSION, with NAME a package name")])
    , Case "hackage all-digit component" ["packages: hackage:foo-1"] (Left [(1, "packages: entry 'hackage:foo-1': expected hackage:NAME or hackage:NAME@VERSION, with NAME a package name")])
    , Case "hackage trailing hyphen" ["packages: hackage:foo-"] (Left [(1, "packages: entry 'hackage:foo-': expected hackage:NAME or hackage:NAME@VERSION, with NAME a package name")])
    , Case "hackage double hyphen" ["packages: hackage:foo--bar"] (Left [(1, "packages: entry 'hackage:foo--bar': expected hackage:NAME or hackage:NAME@VERSION, with NAME a package name")])
    , Case "hackage bad character" ["packages: hackage:foo_bar"] (Left [(1, "packages: entry 'hackage:foo_bar': expected hackage:NAME or hackage:NAME@VERSION, with NAME a package name")])
    , Case "hackage glob in name" ["packages: hackage:foo*"] (Left [(1, "packages: entry 'hackage:foo*': expected hackage:NAME or hackage:NAME@VERSION, with NAME a package name")])
    , Case "hackage empty version" ["packages: hackage:foo@"] (Left [(1, "packages: entry 'hackage:foo@': expected a version of dot-separated numbers after '@'")])
    , Case "hackage version range" ["packages: hackage:foo@>=1"] (Left [(1, "packages: entry 'hackage:foo@>=1': expected a version of dot-separated numbers after '@'")])
    , Case "hackage version trailing dot" ["packages: hackage:foo@1."] (Left [(1, "packages: entry 'hackage:foo@1.': expected a version of dot-separated numbers after '@'")])
    , Case "hackage version wildcard" ["packages: hackage:foo@1.*"] (Left [(1, "packages: entry 'hackage:foo@1.*': expected a version of dot-separated numbers after '@'")])
    , Case "hackage two versions" ["packages: hackage:foo@1@2"] (Left [(1, "packages: entry 'hackage:foo@1@2': expected a version of dot-separated numbers after '@'")])
    , Case "entry errors are reported at their own line" ["packages:", "  good", "  git+https://x/y", "  also-good", "  bad*"] (Left [(3, "packages: entry 'git+https://x/y': 'git+https:' entries are not supported yet"), (5, "packages: entry 'bad*': globs are not supported")])
    , -- Errors in with-compiler.
      Case "with-compiler twice" ["with-compiler: ghc", "packages: .", "with-compiler: ghc-9.12"] (Left [(3, "with-compiler: given more than once (first on line 1)")])
    , Case "with-compiler three times" ["with-compiler: a", "with-compiler: b", "with-compiler: c"] (Left [(2, "with-compiler: given more than once (first on line 1)"), (3, "with-compiler: given more than once (first on line 1)")])
    , Case "with-compiler empty" ["with-compiler:"] (Left [(1, "with-compiler: expected a compiler path or program name")])
    , Case "with-compiler two words" ["with-compiler: ghc 9.12"] (Left [(1, "with-compiler: expected a single compiler path or program name, found 2 words")])
    , -- Unsupported fields and sections.
      Case "unknown field" ["packages: .", "tests: True"] (Left [(2, "field 'tests' is not supported")])
    , Case "unknown field reported lower-cased" ["Optimization: 2"] (Left [(1, "field 'optimization' is not supported")])
    , Case "import is unsupported" ["import: cabal.project.local"] (Left [(1, "field 'import' is not supported")])
    , Case "extra-packages is unsupported" ["extra-packages: foo"] (Left [(1, "field 'extra-packages' is not supported")])
    , Case "package section" ["package foo", "  ghc-options: -O2"] (Left [(1, "section 'package foo' is not supported")])
    , Case "package star section" ["package *", "  optimization: 2"] (Left [(1, "section 'package *' is not supported")])
    , Case "source-repository-package section" ["source-repository-package", "  type: git", "  location: https://github.com/haskell/text"] (Left [(1, "section 'source-repository-package' is not supported")])
    , Case "repository section" ["repository head.hackage.ghc.haskell.org", "  url: https://ghc.gitlab.haskell.org/head.hackage/"] (Left [(1, "section 'repository head.hackage.ghc.haskell.org' is not supported")])
    , Case "program-options section" ["program-options", "  ghc-options: -Werror"] (Left [(1, "section 'program-options' is not supported")])
    , Case "conditional section" ["if os(windows)", "  constraints: foo"] (Left [(1, "section 'if os ( windows )' is not supported")])
    , Case "section name is lower-cased" ["Package foo", "  ghc-options: -O2"] (Left [(1, "section 'package foo' is not supported")])
    , Case "braced section" ["package foo { ghc-options: -O2 }"] (Left [(1, "section 'package foo' is not supported")])
    , -- Several errors at once, in source order.
      Case "all errors in source order" ["with-compiler: a", "tests: True", "packages: ok hackage:1", "package foo", "  ghc-options: -O2", "with-compiler: b", "packages: x*"] (Left [(2, "field 'tests' is not supported"), (3, "packages: entry 'hackage:1': expected hackage:NAME or hackage:NAME@VERSION, with NAME a package name"), (4, "section 'package foo' is not supported"), (6, "with-compiler: given more than once (first on line 1)"), (7, "packages: entry 'x*': globs are not supported")])
    , -- Field-layer parse errors stop the reading.
      Case "parse error: unterminated brace" ["packages: {", "  foo"] (Left [(2, "parse error at column 6: unexpected \"\", expecting \"}\"")])
    , Case "parse error: missing field name" ["packages: .", ": x"] (Left [(2, "parse error at column 1: unexpected \": x\", expecting field or section name")])
    , Case "parse error: two-word field name" ["packages: .", "foo bar: baz"] (Left [(2, "parse error at column 8: unexpected \":\", expecting end of file")])
    , -- A bare name with no colon is a section with an empty body, as in cabal.
      Case "bare name is a section" ["packages: .", "tests"] (Left [(2, "section 'tests' is not supported")])
    , Case "parse error hides other errors" ["tests: True", "packages: {"] (Left [(2, "parse error at column 12: unexpected \"\", expecting \"}\"")])
    , -- A realistic file, of the shape of this repository's cabal.project.
      Case "repository cabal.project" latticeCabalProject (packages (local ["latti-parsing", "cabal-parsing-description", "latti"]))
    , Case "typical cabal-install project in the subset" typicalProject (Right typicalExpected)
    ]

-- | A project file of the shape of this repository's @cabal.project@.
latticeCabalProject :: [String]
latticeCabalProject =
    [ "-- Three of the four packages of this repository, in one project."
    , "-- Cabal-syntax comes from Hackage, so nothing outside the repository is"
    , "-- needed to build these."
    , "--"
    , "-- differential/ has its own cabal.project, which says how to run it."
    , "packages:"
    , "  latti-parsing"
    , "  cabal-parsing-description"
    , "  latti"
    ]

typicalProject :: [String]
typicalProject =
    [ "-- A multi-package project."
    , "packages: core/"
    , "          server/server.cabal"
    , "          , hackage:aeson@2.2.3.0"
    , ""
    , "with-compiler: ghc-9.12.4"
    , ""
    , "constraints:"
    , "  -- keep in step with the server"
    , "  , text >= 2.1"
    , "  , bytestring ^>= 0.12"
    , ""
    , "allow-newer: aeson:ghc-prim"
    , "allow-older: server:containers"
    ]

typicalExpected :: ProjectFile
typicalExpected =
    ProjectFile
        { pfPackages = [LocalPackage "core/", LocalPackage "server/server.cabal", HackagePackage "aeson" (Just "2.2.3.0")]
        , pfWithCompiler = Just "ghc-9.12.4"
        , pfConstraints = ["text >= 2.1", "bytestring ^>= 0.12"]
        , pfAllowNewer = ["aeson:ghc-prim"]
        , pfAllowOlder = ["server:containers"]
        }
