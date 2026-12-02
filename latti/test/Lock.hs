-- | Tests for "Latti.Lock", for the changes "Latti.Locking" reports, and for
-- the pin check and the constraint check of "Latti.LockedPlan".
--
-- The rendering of a lock that uses every source kind is pinned line by
-- line; reading it back must give the same lock. Then one case per error the
-- reader reports, each with its full message, so a change to any message
-- shows up here. Then the lines that report how a lock changed. Then the
-- pin check of a package from the index, against each kind of lock entry.
-- Then the constraints of a project that a lock does not meet, one case
-- per kind of constraint and per reason one is not checked, and the same
-- for the packages a plan made from a lock takes installed with the
-- compiler, which have no lock entry. Then a manual flag set through a
-- constraint, over a toy index: what the solver resolves ("Latti.Solve")
-- and the plan made of it and of a lock. Last, the plans a resolution
-- gives whose edges each fit and which are refused all the same
-- ("Latti.Resolved").
module Main (main) where

import Control.Monad (unless)
import Data.ByteString.Char8 qualified as B8
import Data.ByteString.Lazy.Char8 qualified as LB8
import Data.List (intercalate, sort)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Distribution.Client.IndexUtils.Timestamp (Timestamp (NoTimestamp))
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.PackageSpecifier (PackageSpecifier (..))
import Distribution.Client.Types.Repo (Repo (..), emptyRemoteRepo)
import Distribution.Client.Types.RepoName (RepoName (..))
import Distribution.Compiler (AbiTag (NoAbiTag), CompilerId, CompilerInfo, unknownCompilerInfo)
import Distribution.InstalledPackageInfo qualified as IPI
import Distribution.Package (packageId)
import Distribution.Parsec (Parsec, simpleParsec)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.PackageIndex qualified as SI
import Distribution.Solver.Types.ComponentDeps qualified as CD
import Distribution.Solver.Types.ConstraintSource (ConstraintSource (..))
import Distribution.Solver.Types.LabeledPackageConstraint (LabeledPackageConstraint (..))
import Distribution.Solver.Types.PackageConstraint (PackageConstraint (..), PackageProperty (..), scopeToplevel)
import Distribution.Solver.Types.PackageIndex qualified as CI
import Distribution.Solver.Types.SourcePackage (SourcePackage (..))
import Distribution.System (Platform)
import Distribution.Types.Flag (FlagAssignment, showFlagAssignment)
import Distribution.Types.PackageId (PackageIdentifier)
import Distribution.Types.UnitId (mkUnitId)
import Latti.DerivedIndex (StoredLookup (..))
import Latti.Lock
import Latti.LockedPlan (Choice (..), LockProblem (..), Resolution (..), checkPin, planFromLock, planFromResolution, unmetByInstalled, unmetConstraints)
import Latti.Locking (lockChanges)
import Latti.Logger (nullLogger)
import Latti.Namespace (Namespace (..), parseNamespace, renderNamespace)
import Latti.Package.Read (indexPackage, placeholder)
import Latti.Resolved (Ref (..), ResolvedPackage (..), ResolvedPlan (..))
import Latti.Solve (World (..), solve)
import System.Exit (exitFailure)

main :: IO ()
main = do
    results <- sequence (golden : roundTrips ++ map runCase errorCases ++ changeCases ++ pinCases ++ constraintCases ++ installedCases ++ manualFlagCases ++ planProblemCases)
    let failures = length (filter not results)
    unless (failures == 0) $ do
        putStrLn (show failures ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

-------------------------------------------------------------------------------
-- A lock with every source kind
-------------------------------------------------------------------------------

sample :: Lock
sample =
    Lock
        { lockCompiler = parse "ghc-9.12.4"
        , lockPlatforms = [parse "x86_64-linux", parse "aarch64-osx", parse "x86_64-windows"]
        , lockIndexState = parse "2026-09-23T10:41:07Z"
        , lockPackages =
            Map.fromList
                [ ( parse "aeson-2.2.3.0"
                  , inMain
                        (SourceHackage (HackagePin 3 emptyHash abcHash))
                        (parse "-cffi +ordered-keymap")
                  )
                , (parse "my-app-0.1.0.0", inMain (SourcePath ".") mempty)
                , (parse "my-lib-0.1.0.0", inMain (SourcePath "libs/my lib") mempty)
                , (parse "text-2.1.2", inMain (SourceHackage (HackagePin 0 abcHash emptyHash)) mempty)
                , (parse "fork-1.0", inMain (SourceGit "https://example.org/fork.git" commit) mempty)
                , (parse "tarred-0.2", inMain (SourceTarball "https://example.org/tarred-0.2.tar.gz" abcHash) mempty)
                ]
        }
  where
    commit = maybe (error "commit") id (gitCommit "0123456789abcdef0123456789abcdef01234567")

-- | Packages come out sorted by name (byte order) and then version, whatever
-- order the map was built in.
sampleText :: [String]
sampleText =
    [ "-- This file is generated by latti and is not meant to be edited by hand."
    , "lock-version: 2"
    , "compiler: ghc-9.12.4"
    , "platforms: x86_64-linux, aarch64-osx, x86_64-windows"
    , "index-state: 2026-09-23T10:41:07Z"
    , ""
    , "package aeson"
    , "    version: 2.2.3.0"
    , "    source: hackage"
    , "    revision: 3"
    , "    cabal-hash: sha256:" ++ emptyHex
    , "    tarball-hash: sha256:" ++ abcHex
    , "    flags: -cffi +ordered-keymap"
    , ""
    , "package fork"
    , "    version: 1.0"
    , "    source: git https://example.org/fork.git"
    , "    commit: 0123456789abcdef0123456789abcdef01234567"
    , ""
    , "package my-app"
    , "    version: 0.1.0.0"
    , "    source: path ."
    , ""
    , "package my-lib"
    , "    version: 0.1.0.0"
    , "    source: path libs/my lib"
    , ""
    , "package tarred"
    , "    version: 0.2"
    , "    source: url https://example.org/tarred-0.2.tar.gz"
    , "    tarball-hash: sha256:" ++ abcHex
    , ""
    , "package text"
    , "    version: 2.1.2"
    , "    source: hackage"
    , "    revision: 0"
    , "    cabal-hash: sha256:" ++ abcHex
    , "    tarball-hash: sha256:" ++ emptyHex
    ]

golden :: IO Bool
golden = check "golden rendering" (B8.pack (unlines sampleText)) (renderLock sample)

roundTrips :: [IO Bool]
roundTrips =
    [ check "round trip" (Right sample) (parseLock (renderLock sample))
    , check "round trip without index state" (Right noIndex) (parseLock (renderLock noIndex))
    , check "round trip without packages" (Right noPackages) (parseLock (renderLock noPackages))
    , check "round trip with namespaces" (Right namespaced) (parseLock (renderLock namespaced))
    , check
        "namespaces rendered one per line, main first"
        (B8.pack (unlines ("-- This file is generated by latti and is not meant to be edited by hand." : hdr ++ happyText)))
        (renderLock (Lock (parse "ghc-9.12.4") [parse "x86_64-linux"] NoTimestamp (Map.singleton (parse "happy-2.1.5") happy)))
    , check
        "namespace requirements in any order"
        (Right (ToolsOf [parse "alex:alex >=3.2", parse "happy:happy >=1.19"]))
        (parseNamespace "tools: happy:happy >=1.19, alex:alex >=3.2")
    , check
        "packages in any order, CRLF, comments, other spacing"
        (Right sample)
        (parseLock (B8.pack (concatMap (++ "\r\n") reordered)))
    , check
        "one name at two versions"
        (Right [parse "a-1", parse "a-2"])
        ( Map.keys . lockPackages
            <$> parseLock
                (B8.pack (unlines (hdr ++ ["package a", "  version: 1", "  source: path a", "package a", "  version: 2", "  source: path b"])))
        )
    ]
  where
    noIndex = sample{lockIndexState = NoTimestamp}
    namespaced = sample{lockPackages = Map.insert (parse "happy-2.1.5") happy (lockPackages sample)}
    noPackages = sample{lockPackages = Map.empty}
    -- The last package first, a comment, and a value continued on a second
    -- line, all of which the reader accepts and the renderer never writes.
    reordered =
        drop 32 sampleText
            ++ ["-- moved up"]
            ++ take 3 sampleText
            ++ ["platforms:   x86_64-linux,", "  aarch64-osx ,x86_64-windows"]
            ++ take 28 (drop 4 sampleText)

-- | A package in the main plan and in the namespace of a set of tools.
happy :: LockedPackage
happy =
    LockedPackage
        (SourceHackage (HackagePin 0 abcHash emptyHash))
        mempty
        (Set.fromList [MainPlan, ToolsOf [parse "happy:happy >=1.19"]])

happyText :: [String]
happyText =
    [ ""
    , "package happy"
    , "    version: 2.1.5"
    , "    source: hackage"
    , "    revision: 0"
    , "    cabal-hash: sha256:" ++ abcHex
    , "    tarball-hash: sha256:" ++ emptyHex
    , "    for:"
    , "        main"
    , "        tools: happy:happy >=1.19"
    ]

-- | A package in the main plan alone, as most are.
inMain :: LockedSource -> FlagAssignment -> LockedPackage
inMain src flags = LockedPackage src flags (Set.singleton MainPlan)

-------------------------------------------------------------------------------
-- Errors
-------------------------------------------------------------------------------

-- | A label, the input lines, and the expected errors as (line, message).
data Case = Case String [String] [(Int, String)]

runCase :: Case -> IO Bool
runCase (Case label input expected) =
    check label (Left (map (uncurry LockError) expected)) (parseLock (B8.pack (unlines input)))

-- | A valid header, to put in front of package sections.
hdr :: [String]
hdr = ["lock-version: 2", "compiler: ghc-9.12.4", "platforms: x86_64-linux"]

-- | A valid Hackage package section, starting on line 4 after 'hdr'.
hackagePkg :: [String]
hackagePkg =
    [ "package text"
    , "  version: 2.1.2"
    , "  source: hackage"
    , "  revision: 0"
    , "  cabal-hash: sha256:" ++ abcHex
    , "  tarball-hash: sha256:" ++ emptyHex
    ]

errorCases :: [Case]
errorCases =
    -- The format version comes first and alone.
    [ Case "empty file" [] [(1, "lock-version: missing")]
    , Case "no lock-version" (drop 1 hdr) [(1, "lock-version: missing")]
    , Case
        "newer format version, nothing else read"
        ["lock-version: 3", "compiler: ???", "whatever: x"]
        [(1, "lock-version: this file is in format version 3, and this latti reads version 2 only")]
    , Case "lock-version not a number" ["lock-version: one"] [(1, "lock-version: invalid value 'one'")]
    , -- Header fields.
      Case "missing compiler and platforms" ["lock-version: 2"] [(1, "compiler: missing"), (1, "platforms: missing")]
    , Case "invalid compiler" ["lock-version: 2", "compiler: ghc 9", "platforms: x86_64-linux"] [(2, "compiler: invalid value 'ghc 9'")]
    , Case "empty platforms" ["lock-version: 2", "compiler: ghc-9.12.4", "platforms: , "] [(3, "platforms: expected at least one platform")]
    , Case "invalid platform" ["lock-version: 2", "compiler: ghc-9.12.4", "platforms: x86_64-linux, ???"] [(3, "platforms: invalid platform '???'")]
    , Case "repeated platform" ["lock-version: 2", "compiler: ghc-9.12.4", "platforms: x86_64-linux, aarch64-osx, x86_64-linux"] [(3, "platforms: platform 'x86_64-linux' is listed twice")]
    , Case "invalid index state" (hdr ++ ["index-state: yesterday"]) [(4, "index-state: invalid value 'yesterday'")]
    , Case "unknown header field" (hdr ++ ["flags: +foo"]) [(4, "field 'flags' is not supported")]
    , Case "repeated header field" (hdr ++ ["compiler: ghc-9.10.1"]) [(4, "compiler: given more than once (first on line 2)")]
    , Case "repeated lock-version" (hdr ++ ["lock-version: 2"]) [(4, "lock-version: given more than once (first on line 1)")]
    , -- Sections.
      Case "unknown section" (hdr ++ ["source-repository head", "  type: git"]) [(4, "section 'source-repository' is not supported")]
    , Case "package without a name" (hdr ++ ["package", "  version: 1"]) [(4, "package: expected exactly one package name"), (4, "source: missing")]
    , Case "package with two names" (hdr ++ ["package a b", "  version: 1", "  source: path ."]) [(4, "package: expected exactly one package name")]
    , Case "invalid package name" (hdr ++ ["package 123", "  version: 1", "  source: path ."]) [(4, "package: invalid package name '123'")]
    , Case "nested section" (hackagePkg' ++ ["  if os(windows)", "    flags: +foo"]) [(10, "section 'if' is not allowed inside a package section")]
    , Case "duplicate package" (hdr ++ hackagePkg ++ hackagePkg) [(10, "package text-2.1.2 is listed twice")]
    , -- Package fields.
      Case "missing version and source" (hdr ++ ["package text"]) [(4, "version: missing"), (4, "source: missing")]
    , Case "invalid version" (hdr ++ ["package a", "  version: 1.x", "  source: path ."]) [(5, "version: invalid value '1.x'")]
    , Case "unknown package field" (hackagePkg' ++ ["  build-depends: base"]) [(10, "field 'build-depends' is not supported")]
    , Case "repeated package field" (hackagePkg' ++ ["  revision: 1"]) [(10, "revision: given more than once (first on line 7)")]
    , Case "unknown source kind" (hdr ++ ["package a", "  version: 1", "  source: svn http://x"]) [(6, "source: expected 'hackage', 'path PATH', 'git URL' or 'url URL', found 'svn http://x'")]
    , Case "path without a path" (hdr ++ ["package a", "  version: 1", "  source: path"]) [(6, "source: expected 'hackage', 'path PATH', 'git URL' or 'url URL', found 'path'")]
    , Case "hackage with an argument" (hdr ++ ["package a", "  version: 1", "  source: hackage foo"]) [(6, "source: expected 'hackage', 'path PATH', 'git URL' or 'url URL', found 'hackage foo'")]
    , Case
        "hackage without pins"
        (hdr ++ ["package a", "  version: 1", "  source: hackage"])
        [(4, "revision: missing"), (4, "cabal-hash: missing"), (4, "tarball-hash: missing")]
    , Case "git without commit" (hdr ++ ["package a", "  version: 1", "  source: git https://x/a.git"]) [(4, "commit: missing")]
    , Case "url without hash" (hdr ++ ["package a", "  version: 1", "  source: url https://x/a-1.tar.gz"]) [(4, "tarball-hash: missing")]
    , Case "pin on a path source" (hdr ++ ["package a", "  version: 1", "  source: path .", "  revision: 2"]) [(7, "revision: does not apply to a 'path' source")]
    , Case "commit on a hackage source" (hackagePkg' ++ ["  commit: 0123456789abcdef0123456789abcdef01234567"]) [(10, "commit: does not apply to a 'hackage' source")]
    , Case "revision on a url source" (hdr ++ ["package a", "  version: 1", "  source: url https://x/a-1.tar.gz", "  tarball-hash: sha256:" ++ abcHex, "  revision: 1"]) [(8, "revision: does not apply to a 'url' source")]
    , Case "negative revision" (hackageWith "revision" "-1") [(7, "revision: expected a revision number, found '-1'")]
    , Case "upper-case hash" (hackageWith "cabal-hash" ("sha256:" ++ map toUpperHex abcHex)) [(8, "cabal-hash: expected 'sha256:' and 64 lower-case hex digits, found 'sha256:" ++ map toUpperHex abcHex ++ "'")]
    , Case "short hash" (hackageWith "tarball-hash" "sha256:abcd") [(9, "tarball-hash: expected 'sha256:' and 64 lower-case hex digits, found 'sha256:abcd'")]
    , Case "hash without algorithm" (hackageWith "tarball-hash" abcHex) [(9, "tarball-hash: expected 'sha256:' and 64 lower-case hex digits, found '" ++ abcHex ++ "'")]
    , Case "short commit" (hdr ++ ["package a", "  version: 1", "  source: git https://x/a.git", "  commit: abc123"]) [(7, "commit: expected a commit id of 40 or 64 lower-case hex digits, found 'abc123'")]
    , Case "invalid flags" (hackagePkg' ++ ["  flags: foo"]) [(10, "flags: invalid value 'foo'")]
    , Case "empty for" (hackagePkg' ++ ["  for:"]) [(10, "for: expected at least one namespace")]
    , Case "for main alone" (hackagePkg' ++ ["  for:", "    main"]) [(10, "for: 'main' alone is written by leaving the field out")]
    , Case
        "unknown namespace"
        (hackagePkg' ++ ["  for:", "    main", "    test: foo"])
        [(10, "for: expected 'main', 'setup: DEPENDENCIES' or 'tools: TOOLS', found 'test: foo'")]
    , Case "invalid requirements" (hackagePkg' ++ ["  for:", "    setup: base >=="]) [(10, "for: invalid requirements 'base >=='")]
    , Case "namespace without requirements" (hackagePkg' ++ ["  for:", "    tools:"]) [(10, "for: expected at least one requirement")]
    , Case
        "namespace listed twice"
        (hackagePkg' ++ ["  for:", "    setup: base, Cabal >=3", "    setup: Cabal >=3, base"])
        [(10, "for: a namespace is listed twice")]
    , -- Several errors at once, in line order.
      Case
        "errors across header and packages, in line order"
        (["lock-version: 2", "compiler: ???", "platforms: x86_64-linux"] ++ ["package a", "  version: 1", "  source: path .", "  colour: blue", "bogus: 1"])
        [(2, "compiler: invalid value '???'"), (7, "field 'colour' is not supported"), (8, "field 'bogus' is not supported")]
    , -- The field layer.
      Case "field-layer parse error" ["lock-version: 2", "package a {"] [(2, "parse error at column 12: unexpected \"\", expecting \"}\"")]
    ]
  where
    hackagePkg' = hdr ++ hackagePkg
    hackageWith name value =
        hdr ++ [if takeWhile (/= ':') (dropWhile (== ' ') l) == name then "  " ++ name ++ ": " ++ value else l | l <- hackagePkg]
    toUpperHex c = if c >= 'a' && c <= 'f' then toEnum (fromEnum c - 32) else c

-------------------------------------------------------------------------------
-- Changes between two locks
-------------------------------------------------------------------------------

-- | Each case edits the sample lock and pins the report. A new version
-- always has a new pin, so a pin is reported only for a package that kept
-- its version; a change of source kind is reported either way.
changeCases :: [IO Bool]
changeCases =
    [ changes "no change" id []
    , changes
        "a new version, with its new pin"
        (replace "text-2.1.2" "text-2.1.3" (inMain (SourceHackage (HackagePin 0 emptyHash abcHash)) mempty))
        ["~ text 2.1.2 -> 2.1.3"]
    , changes
        "a new revision"
        (adjust "aeson-2.2.3.0" (\lp -> lp{lpSource = SourceHackage (HackagePin 4 emptyHash abcHash)}))
        ["~ aeson 2.2.3.0, source hackage revision 3 -> hackage revision 4"]
    , changes
        "the same revision with another tarball"
        (adjust "aeson-2.2.3.0" (\lp -> lp{lpSource = SourceHackage (HackagePin 3 emptyHash emptyHash)}))
        ["~ aeson 2.2.3.0, pin changed"]
    , changes
        "other flags"
        (adjust "aeson-2.2.3.0" (\lp -> lp{lpFlags = parse "+cffi +ordered-keymap"}))
        ["~ aeson 2.2.3.0, flags -cffi +ordered-keymap -> +cffi +ordered-keymap"]
    , changes
        "another namespace"
        (adjust "text-2.1.2" (\lp -> lp{lpFor = Set.fromList [MainPlan, SetupOf [parse "text >=2"]]}))
        ["~ text 2.1.2, for main -> main; setup: text >=2"]
    , changes
        "a new version from another kind of source"
        (replace "fork-1.0" "fork-1.1" (inMain (SourceHackage (HackagePin 0 emptyHash abcHash)) mempty))
        ["~ fork 1.0 -> 1.1, source git https://example.org/fork.git 0123456789abcdef0123456789abcdef01234567 -> hackage revision 0"]
    , changes
        "a package added, one removed, another compiler"
        ( \lock ->
            lock
                { lockCompiler = parse "ghc-9.10.1"
                , lockPackages =
                    Map.insert (parse "new-1.0") (inMain (SourcePath "new") mempty) $
                        Map.delete (parse "tarred-0.2") (lockPackages lock)
                }
        )
        ["compiler: ghc-9.12.4 -> ghc-9.10.1", "+ new 1.0", "- tarred 0.2"]
    ]
  where
    changes label edit expected = check ("changes: " ++ label) expected (lockChanges sample (edit sample))
    adjust pid f lock = lock{lockPackages = Map.adjust f (parse pid) (lockPackages lock)}
    replace old new lp lock = lock{lockPackages = Map.insert (parse new) lp (Map.delete (parse old) (lockPackages lock))}

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------
-- The pin check
-------------------------------------------------------------------------------

-- | A release of the index, @pkg-1.0@ at revision 0 with the bytes "abc" as
-- its @.cabal@ file, checked against a lock whose one entry is @pkg-1.0@
-- from the given source.
pinCases :: [IO Bool]
pinCases =
    [ check "pin: the same revision and bytes" (Right ()) (against (SourceHackage (HackagePin 0 abcHash emptyHash)))
    , check
        "pin: another revision"
        (Left "pkg-1.0: latti.lock pins revision 2, and the index has revision 0")
        (against (SourceHackage (HackagePin 2 abcHash emptyHash)))
    , check
        "pin: other bytes"
        (Left "pkg-1.0: the .cabal file in the index does not match the hash in latti.lock")
        (against (SourceHackage (HackagePin 0 emptyHash emptyHash)))
    , -- A workspace package given by path that left the project, taken from
      -- the index in its place at the same version: the lock pinned nothing
      -- of it.
      check "pin: a path package that left the project" (Right ()) (against (SourcePath "../pkg"))
    , check
        "pin: a git package"
        (Left "pkg-1.0 comes from Hackage, and latti.lock says otherwise")
        (against (SourceGit "https://example.org/pkg.git" commit))
    , check
        "pin: a tarball package"
        (Left "pkg-1.0 comes from Hackage, and latti.lock says otherwise")
        (against (SourceTarball "https://example.org/pkg-1.0.tar.gz" abcHash))
    , check "pin: a package the lock does not name" (Right ()) (checkPin (lockOf []) release)
    ]
  where
    against src = checkPin (lockOf [(pid, inMain src mempty)]) release
    lockOf entries = sample{lockPackages = Map.fromList entries}
    pid = parse "pkg-1.0" :: PackageIdentifier
    release =
        SourcePackage
            { srcpkgPackageId = pid
            , srcpkgModel = placeholder pid
            , srcpkgSource = RepoTarballPackage (RepoSecure (emptyRemoteRepo (RepoName "hackage.haskell.org")) "") pid
            , srcpkgDescrOverride = Just (LB8.pack "abc")
            }
    commit = maybe (error "commit") id (gitCommit "0123456789abcdef0123456789abcdef01234567")

-- | The constraints of a project against a lock that has, in the main
-- plan, @aeson-2.2.3.0@ with @-cffi +ordered-keymap@, @text-2.1.2@ and the
-- workspace package @my-app@, and @happy-2.1.5@ for a set of tools only.
constraintCases :: [IO Bool]
constraintCases =
    [ check "constraint: a version the lock has" [] (unmet [version "text" ">=2.1"])
    , check
        "constraint: a version the lock does not have"
        ["the project constrains text <2.1, and main has text-2.1.2"]
        (unmet [version "text" "<2.1"])
    , check "constraint: flags as locked" [] (unmet [flags "aeson" "-cffi +ordered-keymap"])
    , check
        "constraint: an automatic flag locked the other way"
        ["the project constrains aeson +cffi, and aeson-2.2.3.0 is locked with -cffi"]
        (unmet [flags "aeson" "+cffi +ordered-keymap"])
    , -- A manual flag, or one the package does not declare: the lock
      -- records automatic flags, and has nothing to compare.
      check "constraint: a flag the lock has no value for" [] (unmet [flags "aeson" "+manual"])
    , check
        "constraint: installed, of a package locked from source"
        ["the project constrains text installed, and main has text-2.1.2 from source"]
        (unmet [constraint "text" PackagePropertyInstalled])
    , check "constraint: source, of a package locked from source" [] (unmet [constraint "text" PackagePropertySource])
    , -- A constraint applies to the main plan, as the solver reads it.
      check "constraint: a package of another namespace" [] (unmet [version "happy" "<2"])
    , -- A package installed with the compiler has no lock entry: it is
      -- checked against the plan ('installedCases').
      check "constraint: a package the lock does not have" [] (unmet [version "containers" "<0.6"])
    , -- A workspace package's version is its .cabal file's, not the lock's.
      check
        "constraint: a workspace package, at its version now"
        ["the project constrains my-app <0.2, and main has my-app-0.2"]
        (unmet [version "my-app" "<0.2"])
    , check
        "constraint: every one that is not met, once"
        [ "the project constrains text <2.1, and main has text-2.1.2"
        , "the project constrains aeson +cffi, and aeson-2.2.3.0 is locked with -cffi"
        ]
        (unmet [version "text" "<2.1", flags "aeson" "+cffi", version "text" "<2.1"])
    ]
  where
    unmet constraints = unmetConstraints constraints [parse "my-app-0.2", parse "my-lib-0.1.0.0"] lock
    lock = sample{lockPackages = Map.insert (parse "happy-2.1.5") toolOnly (lockPackages sample)}
    toolOnly = happy{lpFor = Set.singleton (ToolsOf [parse "happy:happy >=1.19"])}
    constraint name prop = LabeledPackageConstraint (PackageConstraint (scopeToplevel (parse name)) prop) ConstraintSourceUserTarget
    version name range = constraint name (PackagePropertyVersion (parse range))
    flags name assignment = constraint name (PackagePropertyFlags (parse assignment))

-------------------------------------------------------------------------------
-- Constraints and installed packages
-------------------------------------------------------------------------------

-- | The constraints of a project against the packages its plan takes
-- installed with the compiler, which a lock has no entry for
-- (@DESIGN.md@ §5). The workspace package @app@ is a Custom package: its
-- library needs @inst@ and its Setup needs @setup-lib@. Installed are
-- @inst-2.0@, which needs @deep-1.0@; @setup-lib-1.0@; and @spare-1.0@,
-- which nothing needs. The lock has @app@ alone.
--
-- A constraint is for the main plan, so one that @inst@ or @deep@ does
-- not meet is a mismatch, and one on the Setup's package, or on a package
-- the plan does not use, is none.
installedCases :: [IO Bool]
installedCases =
    [ check "installed: no constraint" planned (planWith [])
    , check "installed: a version the plan's package has" planned (planWith [version "inst" ">=2"])
    , check
        "installed: a version the plan's package does not have"
        (Left ["the project constrains inst <2, and main has inst-2.0, installed with the compiler"])
        (planWith [version "inst" "<2"])
    , check
        "installed: a version a package the plan's package needs does not have"
        (Left ["the project constrains deep <1, and main has deep-1.0, installed with the compiler"])
        (planWith [version "deep" "<1"])
    , check "installed: a package of the Setup alone" planned (planWith [version "setup-lib" "<1"])
    , check "installed: a package the plan does not use" planned (planWith [version "spare" "<1"])
    , check
        "installed: every one that is not met, once"
        ( Left
            [ "the project constrains deep <1, and main has deep-1.0, installed with the compiler"
            , "the project constrains inst <2, and main has inst-2.0, installed with the compiler"
            ]
        )
        (planWith [version "deep" "<1", version "inst" "<2", version "spare" "<1", version "deep" "<1"])
    , -- Each kind of constraint, against the packages a plan uses.
      check
        "installed: source, of a package the plan takes installed"
        ["the project constrains inst source, and main has inst-2.0, installed with the compiler"]
        (unmetByInstalled [constraint "inst" PackagePropertySource] used)
    , check "installed: installed, of a package the plan takes installed" [] (unmetByInstalled [constraint "inst" PackagePropertyInstalled] used)
    , -- An installed package has no flags to compare.
      check "installed: a flag" [] (unmetByInstalled [constraint "inst" (PackagePropertyFlags (parse "+fast"))] used)
    , check
        "installed: a name the plan has at two versions"
        ["the project constrains deep <1.5, and main has deep-2.0, installed with the compiler"]
        (unmetByInstalled [version "deep" "<1.5"] (parse "deep-2.0" : used))
    ]
  where
    used = [parse "deep-1.0", parse "inst-2.0"]
    planned = Right ["app-0.1 -> inst-2.0 (installed) setup-lib-1.0 (installed)"]
    planWith constraints = shape (planFromLock toyPlatform toyCompiler installed sources roots constraints lock)
    lock =
        Lock
            { lockCompiler = toyCompilerId
            , lockPlatforms = [toyPlatform]
            , lockIndexState = NoTimestamp
            , lockPackages = Map.singleton (parse "app-0.1") (inMain (SourcePath ".") mempty)
            }
    roots = [SpecificSourcePackage app]
    sources = CI.fromList [app]
    app =
        toyPackage
            (LocalUnpackedPackage ".")
            "app-0.1"
            ["build-type: Custom", "custom-setup", "  setup-depends: setup-lib", "library", "  build-depends: inst"]
    installed =
        SI.fromList
            [ unit "inst-2.0" ["deep-1.0"]
            , unit "deep-1.0" []
            , unit "setup-lib-1.0" []
            , unit "spare-1.0" []
            ]
    unit pid deps =
        IPI.emptyInstalledPackageInfo
            { IPI.sourcePackageId = parse pid
            , IPI.installedUnitId = mkUnitId (pid ++ "-unit")
            , IPI.depends = [mkUnitId (dep ++ "-unit") | dep <- deps]
            }
    constraint name prop = LabeledPackageConstraint (PackageConstraint (scopeToplevel (parse name)) prop) ConstraintSourceUserTarget
    version name range = constraint name (PackagePropertyVersion (parse range))

-------------------------------------------------------------------------------
-- Manual flags
-------------------------------------------------------------------------------

-- | A manual flag set through a constraint (@DESIGN.md@ §4), over a toy
-- index and no installed package. The workspace package @app@ needs the
-- library @dep@ and the tool @tool@, which needs @dep@ too. @dep-1.0@ and
-- @tool-1.0@ each have a manual flag @fast@, off by default, under which
-- they need @extra@.
--
-- The solver chooses no manual flag and a lock records none, so the value
-- is the project's each time: the solver has to resolve what the package
-- needs with the flag as constrained, and the plan, from the resolution
-- and from a lock alike, has to configure the package so. A constraint is
-- for the main plan. The @dep@ the tool needs is the main plan's, one
-- package configured once, so it has the flag there too, and @extra@ is
-- in both namespaces; @tool@, which only the tools' namespace has, is not
-- constrained.
manualFlagCases :: [IO Bool]
manualFlagCases =
    [ solved "manual flag: at its default" [] (Right resolutionOff) (Right planOff)
    , solved "manual flag: set by a constraint" [fast "dep" "+fast"] (Right resolutionOn) (Right planOn)
    , solved "manual flag: set to its default by a constraint" [fast "dep" "-fast"] (Right resolutionOff) (Right planOff)
    , solved "manual flag: of a package no namespace but the tools' has" [fast "tool" "+fast"] (Right resolutionOff) (Right planOff)
    , solved "manual flag: a flag the package does not declare" [fast "dep" "+quick"] (Right resolutionOff) (Right planOff)
    , solved "manual flag: constrained both ways" [fast "dep" "+fast", fast "dep" "-fast"] (Left bothWays) (Left [bothWays])
    , -- One lock, which has extra: the constraint alone moves the plan,
      -- and the solver is not asked.
      check "manual flag: from a lock, set by a constraint" (Right planOn) (shape (fromLock [fast "dep" "+fast"] lockOn))
    , check "manual flag: from the same lock, without the constraint" (Right planOff) (shape (fromLock [] lockOn))
    , -- The flag brings a dependency the lock does not have: the lock
      -- does not fit, which is what makes latti solve around it.
      check
        "manual flag: from a lock that lacks what the flag needs"
        (Left ["dep-1.0 needs extra, which is neither in the resolution nor installed with the compiler"])
        (shape (fromLock [fast "dep" "+fast"] lockOff))
    , check "manual flag: from a lock, constrained both ways" (Left [bothWays]) (shape (fromLock [fast "dep" "+fast", fast "dep" "-fast"] lockOn))
    ]
  where
    resolutionOff = ["dep-1.0 in main, tools: tool:tool", "tool-1.0 in tools: tool:tool"]
    resolutionOn = ["dep-1.0 in main, tools: tool:tool", "extra-1.0 in main, tools: tool:tool", "tool-1.0 in tools: tool:tool"]
    planOff = ["app-0.1 -> dep-1.0 tool-1.0", "dep-1.0 -fast", "tool-1.0 -fast -> dep-1.0"]
    planOn = ["app-0.1 -> dep-1.0 tool-1.0", "dep-1.0 +fast -> extra-1.0", "extra-1.0", "tool-1.0 -fast -> dep-1.0"]
    bothWays = "the project constrains dep +fast and -fast, and dep-1.0 has one value for a manual flag"

    -- Solve, and plan from the resolution: the two must agree, so the
    -- plan of a resolution is never a misfit.
    solved label constraints expectedResolution expectedPlan = do
        answer <- solve nullLogger (world constraints)
        a <- check (label ++ ": the resolution") expectedResolution (resolved <$> answer)
        b <-
            check
                (label ++ ": the plan")
                expectedPlan
                (either (Left . pure) (shape . planFromResolution toyPlatform toyCompiler mempty sources roots constraints (const (Right ()))) answer)
        pure (a && b)

    fromLock constraints lock = planFromLock toyPlatform toyCompiler mempty sources roots constraints lock

    world constraints =
        World
            { wPlatform = toyPlatform
            , wCompiler = toyCompiler
            , wPkgConfig = Nothing
            , wInstalled = mempty
            , wSources = sources
            , wRoots = roots
            , wConstraints = constraints
            , wStored = StoredLookup (\_ -> pure Nothing) (pure 0)
            }

    fast name assignment = LabeledPackageConstraint (PackageConstraint (scopeToplevel (parse name)) (PackagePropertyFlags (parse assignment))) ConstraintSourceUserTarget

    -- The lock of the resolution with the flag on, and of the one with
    -- it off.
    lockOn = toyLock [("dep-1.0", [MainPlan, tools]), ("extra-1.0", [MainPlan, tools]), ("tool-1.0", [tools])]
    lockOff = toyLock [("dep-1.0", [MainPlan, tools]), ("tool-1.0", [tools])]
    tools = ToolsOf [parse "tool:tool"]

    toyLock entries =
        Lock
            { lockCompiler = toyCompilerId
            , lockPlatforms = [toyPlatform]
            , lockIndexState = NoTimestamp
            , lockPackages =
                Map.fromList $
                    (parse "app-0.1", inMain (SourcePath ".") mempty)
                        : [ (packageId p, LockedPackage (SourceHackage (HackagePin 0 (pinned p) emptyHash)) mempty (Set.fromList nss))
                          | (pid, nss) <- entries
                          , p <- releases
                          , packageId p == parse pid
                          ]
            }
    pinned = maybe emptyHash (sha256 . LB8.toStrict) . srcpkgDescrOverride

    roots = [SpecificSourcePackage app]
    sources = CI.fromList (app : releases)
    app =
        toyPackage
            (LocalUnpackedPackage ".")
            "app-0.1"
            ["library", "  build-depends: dep", "  build-tool-depends: tool:tool"]
    releases =
        [ release "dep-1.0" (manualFlag ++ ["library", "  if flag(fast)", "    build-depends: extra"])
        , release "tool-1.0" (manualFlag ++ ["executable tool", "  main-is: Main.hs", "  build-depends: dep", "  if flag(fast)", "    build-depends: extra"])
        , release "extra-1.0" ["library"]
        ]
    manualFlag = ["flag fast", "  manual: True", "  default: False"]
    release pid = toyPackage (RepoTarballPackage (RepoSecure (emptyRemoteRepo (RepoName "hackage.haskell.org")) "") (parse pid)) pid

-------------------------------------------------------------------------------
-- Plans refused
-------------------------------------------------------------------------------

-- | What the edges alone do not rule out ('planProblems'), over a toy
-- index: packages that depend on each other, and a library at two
-- versions where they would be linked together, which is allowed only
-- when one of the two depends on the other.
planProblemCases :: [IO Bool]
planProblemCases =
    [ check
        "plan: a workspace package's test suite needs a package that needs it"
        (Left ["these packages depend on each other: app-0.1 dep-1.0"])
        ( plan
            (workspace ["library", "test-suite t", "  type: exitcode-stdio-1.0", "  main-is: T.hs", "  build-depends: dep"])
            [release "dep-1.0" ["library", "  build-depends: app"]]
            []
        )
    , check
        "plan: an installed package needs another version of a package built from source"
        (Left ["deep is needed at more than one version where they would be linked together: inst-2.0 needs deep-1.0, app-0.1 needs deep-2.0"])
        ( plan
            (workspace ["library", "  build-depends: inst, deep"])
            [release "deep-2.0" ["library"]]
            [unit "inst-2.0" ["deep-1.0"], unit "deep-1.0" []]
        )
    , check
        "plan: two installed versions, one needing the other"
        (Right ["app-0.1 -> deep-2.0 (installed) inst-2.0 (installed)"])
        ( plan
            (workspace ["library", "  build-depends: inst, deep"])
            []
            [unit "inst-2.0" ["deep-1.0"], unit "deep-2.0" ["deep-1.0"], unit "deep-1.0" []]
        )
    , check
        "plan: two installed versions, neither needing the other"
        (Left ["deep is needed at more than one version where they would be linked together: inst-2.0 needs deep-1.0, app-0.1 needs deep-2.0"])
        ( plan
            (workspace ["library", "  build-depends: inst, deep"])
            []
            [unit "inst-2.0" ["deep-1.0"], unit "deep-2.0" [], unit "deep-1.0" []]
        )
    ]
  where
    -- The plan of a resolution that has the releases given in the main
    -- plan, with these packages installed.
    plan app releases installed =
        shape $
            planFromResolution
                toyPlatform
                toyCompiler
                (SI.fromList installed)
                (CI.fromList (app : releases))
                [SpecificSourcePackage app]
                []
                (const (Right ()))
                Resolution
                    { resPackages = Map.fromList [(packageId r, Choice mempty (Set.singleton MainPlan)) | r <- releases]
                    , resLocals = Map.singleton (parse "app") (Choice mempty (Set.singleton MainPlan))
                    }
    workspace = toyPackage (LocalUnpackedPackage ".") "app-0.1"
    release pid = toyPackage (RepoTarballPackage (RepoSecure (emptyRemoteRepo (RepoName "hackage.haskell.org")) "") (parse pid)) pid
    unit pid deps =
        IPI.emptyInstalledPackageInfo
            { IPI.sourcePackageId = parse pid
            , IPI.installedUnitId = mkUnitId (pid ++ "-unit")
            , IPI.depends = [mkUnitId (dep ++ "-unit") | dep <- deps]
            }

-- | A package of the toy index, from the lines of its @.cabal@ file after
-- the name and the version.
toyPackage :: PackageLocation -> String -> [String] -> SourcePackage PackageLocation
toyPackage location pid body =
    SourcePackage
        { srcpkgPackageId = parse pid
        , srcpkgModel = indexPackage (parse pid) (LB8.toStrict bytes)
        , srcpkgSource = location
        , srcpkgDescrOverride = Just bytes
        }
  where
    (name, version) = case break (== '-') pid of
        (n, '-' : v) -> (n, v)
        _ -> error ("test fixture is no package id: " ++ pid)
    bytes = LB8.pack (unlines (["cabal-version: 2.4", "name: " ++ name, "version: " ++ version, "build-type: Simple"] ++ body))

toyPlatform :: Platform
toyPlatform = parse "x86_64-linux"

toyCompilerId :: CompilerId
toyCompilerId = parse "ghc-9.12.4"

toyCompiler :: CompilerInfo
toyCompiler = unknownCompilerInfo toyCompilerId NoAbiTag

-- | A resolution, a line for each package from the index: its id and the
-- namespaces it is in.
resolved :: Resolution -> [String]
resolved resolution =
    [ prettyShow pid ++ " in " ++ intercalate ", " (map renderNamespace (Set.toList (choiceFor c)))
    | (pid, c) <- Map.toList (resPackages resolution)
    ]

-- | A plan, a line for each package built: its id, its flags, and what it
-- depends on, which is built too or is installed with the compiler. Or
-- each line that says why there is none.
shape :: Either [LockProblem] ResolvedPlan -> Either [String] [String]
shape (Left problems) = Left [m | Misfit m <- problems]
shape (Right plan) =
    Right . sort $
        [ unwords (filter (not . null) [prettyShow (packageId p), showFlagAssignment (resolvedFlags p), deps])
        | p <- Map.elems (planBuilt plan)
        , let ids = sort (concatMap snd (CD.toList (resolvedLibraries p) ++ CD.toList (resolvedTools p)))
              deps = if null ids then "" else "-> " ++ unwords (map dependency ids)
        ]
  where
    dependency (FromSource pid) = prettyShow pid
    dependency (WithCompiler pid _) = prettyShow pid ++ " (installed)"

check :: (Eq a, Show a) => String -> a -> a -> IO Bool
check label expected actual
    | expected == actual = pure True
    | otherwise = do
        putStrLn ("FAIL " ++ label)
        putStrLn ("  expected: " ++ show expected)
        putStrLn ("  actual:   " ++ show actual)
        pure False

parse :: Parsec a => String -> a
parse s = maybe (error ("test fixture does not parse: " ++ s)) id (simpleParsec s)

-- | The SHA-256 digests of the empty string and of "abc", from FIPS 180-2.
emptyHash, abcHash :: Sha256
emptyHash = sha256 B8.empty
abcHash = sha256 (B8.pack "abc")

emptyHex, abcHex :: String
emptyHex = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
abcHex = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
