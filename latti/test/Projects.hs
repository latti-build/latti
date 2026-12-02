-- | End-to-end check of the @latti@ executable on the projects under
-- @test/projects@. Each project is copied to a scratch directory and built
-- with a fresh build directory; the steps a project promises are checked, and so
-- is that a second run is "Up to date". The first build writes @latti.lock@;
-- later steps run with @--locked@, so they plan from the lock without
-- solving, and a second run being "Up to date" shows the plan from the lock
-- has the solver's unit ids. A module added to @with-split@'s library
-- must reach its registration record, though the unit id does not hash
-- the modules. Planning keeps its session between runs: a run after one
-- that planned the same project computes no planning task. Its oracle is
-- a plan made from nothing (DESIGN.md §8): after an edit to
-- @with-split@'s @.cabal@ file, after one to its project file, and after
-- one to its lock, which then does not fit, @latti plan@ brought up to
-- date must write the JSON and the Ninja build, and say, what it writes
-- and says with nothing kept. Then @with-split@ gains a dependency and a
-- tighter bound, which the lock does not fit: @--locked@ must refuse, and
-- @latti lock@ must solve around the lock, moving only what it has to.
-- Then the project file gains a constraint the lock does not meet, on a
-- version and on a flag, with the same two checks, and one on a manual
-- flag, which the lock does not record: the plan has the flag from the
-- lock as it is, brought up to date as it is made from nothing, and from
-- no lock. Last, a constraint that a package
-- installed with the compiler does not meet, which has no lock entry:
-- the same two checks again. @relax@ is never built:
-- each of its bounds has no solution until @allow-newer:@ or
-- @allow-older:@ relaxes it, the workspace package's own bound in each
-- form of the field and a dependency's bound, and the lock so made is
-- refused by @--locked@ once the field is gone. The
-- scratch cache keeps its package
-- cache between runs: the first run downloads the Hackage index with
-- @latti update@, later runs only update it.
--
-- The export is checked in a second, fresh copy of each project: @latti
-- plan --format ninja@ writes the build, @ninja@ runs it, a second @ninja@
-- has nothing to do, @ninja test@ passes, and the executables it built
-- print what the build's did. Without @ninja@ on the PATH that check is
-- skipped, and says so.
--
-- Usage: @latti-projects [LATTI]@, from the repository root or from
-- @latti/@. Without an argument the executable is found with
-- @cabal list-bin latti:exe:latti@.
module Main (main) where

import Control.Monad (filterM, forM, unless)
import Data.Char (isSpace)
import Data.List (dropWhileEnd, isInfixOf, isPrefixOf, sort)
import Data.Maybe (listToMaybe)
import System.Directory
import System.Environment (getArgs, getEnvironment)
import System.Exit (ExitCode (..), exitFailure, exitSuccess)
import System.FilePath (makeRelative, takeDirectory, takeFileName, (<.>), (</>))
import System.IO (IOMode (ReadMode), hFlush, hGetContents, hPutStrLn, stderr, stdout, withBinaryFile)
import System.Process

-- | One step of a project's check.
data Step
    = -- | Run @latti@ with these arguments; it must exit successfully.
      Latti [String]
    | -- | Run @latti@ with these arguments; its last line must be @Up to date@.
      UpToDate [String]
    | -- | Planning is kept whole (DESIGN.md §11, "Planning tasks"): run
      -- @latti@ with these arguments after a run that planned the same
      -- project. It must say, with @--verbose@, that it computed no
      -- planning task: the workspace, the resolution and the configured
      -- target graph are the ones it kept.
      PlanningStands [String]
    | -- | Run the executable of this name that the build produced under
      -- @.latti@; its output must be this.
      RunsAndPrints String String
    | -- | Run @latti run@ with these arguments; it must exit with this
      -- status, and its standard output must be exactly this text: latti's
      -- own messages go to standard error.
      Runs [String] ExitCode String
    | -- | Delete @.latti@, so planning starts cold, and run
      -- @latti lock --locked@: the plan must come from @latti.lock@ without
      -- solving, and the lock must not change.
      ColdLock
    | -- | Replace the one occurrence of a text in a project file.
      Edit FilePath String String
    | -- | Write a file of the project, new or not.
      Write FilePath String
    | -- | Remove a file of the project, if it is there.
      Remove FilePath
    | -- | Set the @index-state:@ of @latti.lock@, as a hand-edited lock would.
      SetIndexState String
    | -- | Run @latti@ with these arguments; it must exit successfully, and
      -- its output must contain each of the first texts and none of the
      -- second.
      Succeeds [String] [String] [String]
    | -- | As 'Succeeds', for a run that must fail.
      Fails [String] [String] [String]
    | -- | In a fresh copy of the project: export the plan as a Ninja build
      -- with @latti plan --format ninja@, run @ninja@, check a second run
      -- has nothing to do, run @ninja test@, and run each executable named,
      -- which must print the text given. Skipped, with a note, when
      -- @ninja@ is not on the PATH.
      Export [(String, String)]
    | -- | Run @latti plan@: its standard output must be JSON holding each
      -- of these texts.
      PlanJson [String]
    | -- | The analysis reads the sources, never what the build writes
      -- (DESIGN.md §8): with no @.latti/build@, @latti plan --locked@
      -- prints a plan, @latti build --locked@ builds it, and @latti plan
      -- --locked@ must print the same plan again.
      PlanStable
    | -- | A unit is known before it is built (DESIGN.md §8, "What a
      -- dependent reads of a unit"): with @.latti/build@ deleted and
      -- this text of this file replaced by the other, so that the
      -- file's unit does not compile, @latti build --locked
      -- --keep-going@ must fail, and must still write the module graph
      -- of the unit whose directory's name holds the last text, which
      -- depends on the broken one. The file is put back.
      GraphBeforeBuild FilePath String String String
    | -- | No action writes into a source tree (DESIGN.md §8): with
      -- @.latti/build@ deleted and the project's files and the unpacked
      -- dependencies under @.latti/src@ made read-only, @latti build
      -- --locked@ must succeed. Read-only directories stop nothing on
      -- Windows, where the step is weaker.
      BuildReadOnly
    | -- | The oracle of planning (DESIGN.md §8, "The oracle is a plan made
      -- from nothing"): replace the one occurrence of a text in a file
      -- planning reads, and write @latti plan@ as JSON and as a Ninja
      -- build twice, from what planning kept before the edit and with
      -- nothing kept. The two must be the same, byte for byte: every
      -- file written, and what @latti@ said. They must not be the plan
      -- before the edit, which a planning that missed the edit would
      -- write. A failure names the file edited, and the file is put
      -- back. Without @--locked@: @latti plan@ never writes the lock, and
      -- where the edit leaves it unfitting both runs solve around it.
      PlanAfterEdit FilePath String String
    | -- | 'PlanAfterEdit' for a change of compiler: after this text,
      -- @cabal.project@ names the @ghc@ on the PATH by a path of its
      -- own, through @.@ in its directory, which is the same compiler at
      -- another path, and the JSON plan names it by the path given (the
      -- Ninja export names a program by its file name, and does not
      -- move). A planning that did not probe the toolchain again would
      -- plan with the compiler it found by name.
      PlanAfterCompilerPath String

data Project = Project
    { projectName :: String
    , projectSteps :: [Step]
    }

projects :: [Project]
projects =
    [ Project
        "with-split"
        [ Latti ["build"]
        , UpToDate ["build", "--locked"]
        , PlanningStands ["build", "--locked"]
        , RunsAndPrints "with-split" "a b\n"
        , PlanJson ["\"edges\"", "\"rule\":\"ghc\"", "\"fetch\":\"http"]
        , PlanStable
        , -- The plan brought up to date after an edit is the plan made
          -- from nothing: for a workspace package's file, which gains an
          -- option, and for the project file, which gains a package.
          PlanAfterEdit "with-split.cabal" "  hs-source-dirs: src\n" "  hs-source-dirs: src\n  ghc-options: -Wunused-imports\n"
        , Write "aside/aside.cabal" "cabal-version: 2.4\nname: aside\nversion: 0.1\n\nlibrary\n  exposed-modules: Aside\n  build-depends: base\n  default-language: Haskell2010\n"
        , Write "aside/Aside.hs" "module Aside (aside) where\n\naside :: String\naside = \"aside\"\n"
        , PlanAfterEdit "cabal.project" "packages: .\n" "packages: . aside\n"
        , Remove "aside"
        , -- And for the compiler the project file names.
          PlanAfterCompilerPath "packages: .\n"
        , -- And for the lock, which is then for another compiler: the
          -- resolution kept from before the edit fits, and the one made
          -- after it does not, and says so.
          PlanAfterEdit "latti.lock" "compiler: ghc-" "compiler: ghc-1"
        , BuildReadOnly
        , Export [("with-split", "a b\n")]
        , Runs ["with-split"] ExitSuccess "a b\n"
        , -- No program: the project's only executable.
          Runs [] ExitSuccess "a b\n"
        , Runs ["with-split", "3"] (ExitFailure 3) "a b\n"
        , Runs ["with-split:test:with-split-test"] ExitSuccess ""
        , Fails ["run", "Foo.hs"] ["'latti run runghc Foo.hs'"] []
        , -- The environment exposes the library's direct dependencies.
          Runs ["ghc", "-e", "Data.List.Split.splitOn \",\" \"x,y\""] ExitSuccess "[\"x\",\"y\"]\n"
        , -- A change rebuilds before running, and the build's messages stay
          -- off standard output. Options go before the program.
          Edit "app/Main.hs" "parts \"a,b\"" "parts \"a,b,c\""
        , Runs ["--locked", "with-split"] ExitSuccess "a b c\n"
        , Latti ["test", "--locked"]
        , -- A module added to the library, which the unit id does not
          -- hash: the library's registration record must name it, or the
          -- executable that imports it does not find it.
          Write "src/Extra.hs" "module Extra (extra) where\n\nextra :: String\nextra = \"extra\"\n"
        , Edit "with-split.cabal" "exposed-modules: WithSplit" "exposed-modules: WithSplit, Extra"
        , Edit "app/Main.hs" "import WithSplit\n" "import Extra\nimport WithSplit\n"
        , Edit "app/Main.hs" "(parts \"a,b,c\"))\n" "(parts \"a,b,c\"))\n    putStrLn extra\n"
        , Runs ["--locked", "with-split"] ExitSuccess "a b c\nextra\n"
        , ColdLock
        , Edit "with-split.cabal" "build-depends: base, split\n" "build-depends: base, split, splitmix\n"
        , Fails
            ["build", "--locked"]
            ["latti.lock does not fit the project:", "needs splitmix", "--locked does not allow solving around it."]
            ["Resolving dependencies"]
        , Succeeds ["lock"] ["Resolving dependencies, keeping", "latti.lock updated:", "+ splitmix "] ["~ split"]
        , Edit "with-split.cabal" "split, splitmix" "split <0.2.5, splitmix"
        , Succeeds ["lock"] ["needs split <0.2.5", "~ split "] ["splitmix"]
        , ColdLock
        , -- A constraint added after locking that a locked version does
          -- not meet: --locked refuses, naming both, and latti lock moves
          -- that package and no other.
          Edit "cabal.project" "packages: .\n" "packages: .\nconstraints: split <0.2.4\n"
        , Fails
            ["build", "--locked"]
            [ "latti.lock does not fit the project:"
            , "the project constrains split <0.2.4, and main has split-0.2.4"
            , "--locked does not allow solving around it."
            ]
            ["Resolving dependencies"]
        , Succeeds ["lock"] ["the project constrains split <0.2.4", "latti.lock updated:", "~ split 0.2.4"] ["splitmix"]
        , ColdLock
        , -- The same for an automatic flag, of a dependency added for it:
          -- the lock records async with its flag off.
          Edit "with-split.cabal" "split <0.2.5, splitmix" "split <0.2.5, splitmix, async"
        , Succeeds ["lock"] ["+ async "] ["~ split"]
        , Edit "cabal.project" "constraints: split <0.2.4\n" "constraints: split <0.2.4, async +bench\n"
        , Fails
            ["build", "--locked"]
            [ "latti.lock does not fit the project:"
            , "the project constrains async +bench, and async-"
            , " is locked with -bench"
            ]
            ["Resolving dependencies"]
        , Succeeds ["lock"] ["the project constrains async +bench", "flags -bench -> +bench"] ["~ split", "splitmix", "hashable"]
        , ColdLock
        , -- A manual flag, splitmix's optimised-mixer, off by default. The
          -- solver does not choose it and the lock does not record it, so
          -- a constraint sets it in the plan made from the lock as it is,
          -- without solving: the flag, and the option it gives the
          -- compiler.
          Succeeds ["plan", "--locked"] ["\"optimised-mixer\":false"] ["Resolving dependencies"]
        , -- The lock fits before and after, so the resolution stands and
          -- only the configured target graph moves: brought up to date,
          -- it is the one made from nothing.
          PlanAfterEdit "cabal.project" "async +bench\n" "async +bench, splitmix +optimised-mixer\n"
        , Edit "cabal.project" "async +bench\n" "async +bench, splitmix +optimised-mixer\n"
        , Succeeds
            ["plan", "--locked"]
            ["\"optimised-mixer\":true", "-optP-DOPTIMISED_MIX32=1"]
            ["Resolving dependencies", "\"optimised-mixer\":false"]
        , ColdLock
        , -- The same with no lock, and the lock then written plans it too.
          Remove "latti.lock"
        , Succeeds ["plan"] ["Resolving dependencies...", "\"optimised-mixer\":true"] ["\"optimised-mixer\":false"]
        , Succeeds ["lock"] ["latti.lock created"] []
        , Succeeds ["plan", "--locked"] ["\"optimised-mixer\":true"] ["Resolving dependencies"]
        , ColdLock
        , -- A constraint that a package the plan takes installed with the
          -- compiler does not meet: containers, which GHC 9.12 has at 0.7
          -- and the lock has no entry for. The plan made from the lock is
          -- what is checked: --locked refuses, naming both, and latti lock
          -- adds containers from source, with what came installed built
          -- on the installed one, and moves nothing that was locked.
          Edit "with-split.cabal" "splitmix, async" "splitmix, async, containers"
        , ColdLock
        , Edit "cabal.project" "splitmix +optimised-mixer\n" "splitmix +optimised-mixer, containers <0.7\n"
        , Fails
            ["build", "--locked"]
            [ "latti.lock does not fit the project:"
            , "the project constrains containers <0.7, and main has containers-0.7, installed with the compiler"
            , "--locked does not allow solving around it."
            ]
            ["Resolving dependencies"]
        , Succeeds
            ["lock"]
            ["the project constrains containers <0.7", "latti.lock updated:", "+ containers 0.6"]
            ["~ split", "splitmix", "async"]
        , ColdLock
        ]
    , Project
        "backpack"
        [ Latti ["build"]
        , RunsAndPrints "backpack" "instantiated\n"
        , PlanStable
        , BuildReadOnly
        , Export [("backpack", "instantiated\n")]
        , UpToDate ["build", "--locked"]
        , PlanningStands ["build", "--locked"]
        , ColdLock
        , -- A signature no package fills: the executable no longer
          -- depends on the library that implements Str, so mix-in linking
          -- leaves Str a requirement of a component that is no library.
          Edit "backpack.cabal" "build-depends: base, backpack:sig, backpack:impl" "build-depends: base, backpack:sig"
        , Fails
            ["build", "--locked"]
            [ "error: Non-library component has unfilled requirements:\n    Str brought into scope by build-depends: backpack:sig\nIn the stanza 'executable backpack'\nIn the package 'backpack-0.1'"
            ]
            ["Building"]
        , Edit "backpack.cabal" "build-depends: base, backpack:sig\n" "build-depends: base, backpack:sig, backpack:impl\n"
        , -- An index state between two entries of the index plans at the
          -- earlier one and is kept as written: --locked allows no change.
          -- The project depends on base alone, so no pin can disagree with
          -- the older index. ColdLock deleted .latti, so the first
          -- build builds again.
          SetIndexState "2020-01-01T00:00:00Z"
        , Latti ["build", "--locked"]
        , UpToDate ["build", "--locked"]
        , -- One past the newest entry is refused.
          SetIndexState "2099-01-01T00:00:00Z"
        , Fails ["build"] ["requested index-state (2099-01-01T00:00:00Z)", "Run 'latti update'"] ["Building"]
        ]
    , Project
        "configure"
        [ Latti ["build"]
        , RunsAndPrints "configured" "library configured\nexecutable configured\n"
        , PlanStable
        , BuildReadOnly
        , Export [("configured", "library configured\nexecutable configured\n")]
        , UpToDate ["build", "--locked"]
        , PlanningStands ["build", "--locked"]
        , -- A source change rebuilds without configuring again: the
          -- .buildinfo of the first run must still be merged.
          Edit "app/Main.hs" "putStrLn library" "putStrLn (library ++ \"!\")"
        , Latti ["build", "--locked"]
        , RunsAndPrints "configured" "library configured!\nexecutable configured\n"
        , ColdLock
        ]
    , Project
        "discovered"
        [ Latti ["build"]
        , RunsAndPrints "discovered" "hello\nmessage\n42\n"
        , UpToDate ["build", "--locked"]
        , PlanStable
        , BuildReadOnly
        , Export [("discovered", "hello\nmessage\n42\n")]
        , -- The executable's module graph needs the library's record
          -- and the header the library installs, which its main module
          -- includes, and nothing the library compiles.
          GraphBeforeBuild "src/Discovered.hs" "greeting :: String" "greeting :: Int" "-e-discovered-"
        , Latti ["build", "--locked"]
        , -- A file of the package that nothing reads is no input.
          Edit "NOTES.txt" "read by nothing" "still read by nothing"
        , UpToDate ["build", "--locked"]
        , -- A header CPP includes, which the module graph reports.
          Edit "include/greeting.h" "\"hello\"" "\"hello again\""
        , Latti ["build", "--locked"]
        , RunsAndPrints "discovered" "hello again\nmessage\n42\n"
        , UpToDate ["build", "--locked"]
        , -- A file a splice declares, which the interface dump reports.
          Edit "data/message.txt" "message" "another message"
        , Latti ["build", "--locked"]
        , RunsAndPrints "discovered" "hello again\nanother message\n42\n"
        , UpToDate ["build", "--locked"]
        , -- A header a C source includes, which the C compiler reports;
          -- only the library's objects change, and the executable
          -- relinks through the library's archive.
          Edit "include/answer.h" "42" "43"
        , Latti ["build", "--locked"]
        , RunsAndPrints "discovered" "hello again\nanother message\n43\n"
        , UpToDate ["build", "--locked"]
        , ColdLock
        ]
    , Project
        "preprocessed"
        [ Latti ["build"]
        , RunsAndPrints "preprocessed" "42\nTrue\n5\n"
        , UpToDate ["build", "--locked"]
        , PlanStable
        , BuildReadOnly
        , Export [("preprocessed", "42\nTrue\n5\n")]
        , ColdLock
        ]
    , Project
        "custom"
        [ Latti ["build"]
        , UpToDate ["build", "--locked"]
        , PlanningStands ["build", "--locked"]
        , Export []
        , ColdLock
        ]
    , Project
        "hooks"
        [ Latti ["build"]
        , UpToDate ["build", "--locked"]
        , PlanningStands ["build", "--locked"]
        , Export []
        , ColdLock
        ]
    , Project
        "custom-no-setup"
        [ Fails
            ["build"]
            [ "custom-no-setup-0.1 (build-type: Custom)"
            , "latti adds no setup dependencies of its own"
            , "setup-depends: base, Cabal"
            ]
            ["Building"]
        , Fails ["plan"] ["custom-no-setup-0.1 (build-type: Custom)"] ["\"install-plan\""]
        ]
    , Project "relax" relaxSteps
    ]

-- | @allow-newer:@ and @allow-older:@ (DESIGN.md §4), by locking alone.
--
-- The workspace package's own bound on @split@ admits no release: @^>=99@
-- is above every one and @^>=0.0.1@ below. Each form of the field must
-- give a resolution, solved afresh; the lock is then accepted by
-- @--locked@, and refused once the field is gone, naming the bound.
--
-- Then a dependency's bound. @split-0.2.3.4@ needs @base <4.17@, which
-- @allow-newer:@ drops. @boxes-0.1.3@ needs @base <4.8@ and @split >=0.2@,
-- and the package asks for @split-0.1.2.3@: with the first bound dropped
-- there is still no resolution, until @allow-older:@ drops the second.
relaxSteps :: [Step]
relaxSteps =
    Fails ["lock"] ["depends on split ^>=99"] ["latti.lock created"]
        : ownBound "allow-older" "split ^>=99"
        ++ [Edit "relax.cabal" "split ^>=99" "split ^>=0.0.1"]
        ++ ownBound "allow-newer" "split ^>=0.0.1"
        ++ [ Edit "relax.cabal" "split ^>=0.0.1" "split ==0.2.3.4"
           , Remove "latti.lock"
           , Fails ["lock"] ["depends on base <4.17"] ["latti.lock created"]
           , Write "cabal.project" "packages: .\nallow-newer: split:base\n"
           , Succeeds ["lock"] ["latti.lock created"] []
           , ColdLock
           , Edit "relax.cabal" "split ==0.2.3.4" "split ==0.1.2.3, boxes ==0.1.3"
           , Write "cabal.project" "packages: .\nallow-newer: boxes:base\n"
           , Remove "latti.lock"
           , Fails ["lock"] ["depends on split >=0.2 && <0.3"] ["latti.lock created"]
           , Write "cabal.project" "packages: .\nallow-newer: boxes:base\nallow-older: boxes:split\n"
           , Succeeds ["lock"] ["latti.lock created"] []
           , ColdLock
           ]
  where
    -- The package's own bound, under each form of the field.
    ownBound field bound =
        concat
            [ [ Write "cabal.project" ("packages: .\n" ++ field ++ ": " ++ form ++ "\n")
              , Remove "latti.lock"
              , Succeeds ["lock"] ["latti.lock created"] []
              ]
            | form <- ["all", "split", "relax:split", "*:split", "relax:^split"]
            ]
            ++ [ ColdLock
               , Write "cabal.project" "packages: .\n"
               , Fails
                    ["lock", "--locked"]
                    ["latti.lock does not fit the project:", "relax:lib needs " ++ bound]
                    ["Resolving dependencies"]
               ]

main :: IO ()
main = do
    latti <- lattiExecutable =<< getArgs
    fixtures <- fixturesDirectory
    tmp <- getTemporaryDirectory
    let work = tmp </> "latti-projects"
        cache = work </> "cache"
    createDirectoryIfMissing True cache
    removeAllBut work "cache"
    removeAllBut cache "packages"
    putStrLn ("latti: " ++ latti)
    putStrLn ("projects: " ++ fixtures)
    putStrLn ("scratch: " ++ work)
    updated <- runStep latti cache work (Latti ["update"])
    unless updated exitFailure
    results <- forM projects $ \project -> do
        let src = fixtures </> projectName project
            dir = work </> projectName project
        copyTree src dir
        ok <- runSteps latti cache dir (projectSteps project)
        putStrLn ((if ok then "ok   " else "FAIL ") ++ projectName project)
        hFlush stdout
        return ok
    if and results then exitSuccess else exitFailure

-- | Remove every entry of the directory except the one named.
removeAllBut :: FilePath -> FilePath -> IO ()
removeAllBut dir keep = do
    entries <- listDirectory dir
    mapM_ (removePathForcibly . (dir </>)) (filter (/= keep) entries)

-- | The @latti@ executable: the argument, or what @cabal list-bin@ says.
lattiExecutable :: [String] -> IO FilePath
lattiExecutable [path] = return path
lattiExecutable [] = trim <$> readProcess "cabal" ["list-bin", "latti:exe:latti"] ""
lattiExecutable _ = do
    hPutStrLn stderr "usage: latti-projects [LATTI]"
    exitFailure

-- | @test/projects@, from the repository root or from @latti/@.
fixturesDirectory :: IO FilePath
fixturesDirectory = do
    candidates <- filterM doesDirectoryExist ["latti/test/projects", "test/projects"]
    case candidates of
        dir : _ -> makeAbsolute dir
        [] -> do
            hPutStrLn stderr "latti-projects: test/projects not found; run from the repository root"
            exitFailure

runSteps :: FilePath -> FilePath -> FilePath -> [Step] -> IO Bool
runSteps _ _ _ [] = return True
runSteps latti cache dir (step : steps) = do
    ok <- runStep latti cache dir step
    if ok then runSteps latti cache dir steps else return False

runStep :: FilePath -> FilePath -> FilePath -> Step -> IO Bool
runStep latti cache dir step = case step of
    Latti args -> do
        (code, out) <- runLatti args
        report ("latti " ++ unwords args) (code == ExitSuccess) out
    UpToDate args -> do
        (code, out) <- runLatti args
        let lastLine = listToMaybe (reverse (filter (not . null) (lines out)))
            ok = code == ExitSuccess && lastLine == Just "Up to date"
        report ("latti " ++ unwords args ++ " (up to date)") ok out
    PlanningStands args -> do
        (code, out) <- runLatti (args ++ ["--verbose"])
        report
            ("latti " ++ unwords args ++ " (no planning task computed)")
            (code == ExitSuccess && "Planning stands: no planning task computed." `elem` lines out)
            (unlines (filter ("Planning" `isPrefixOf`) (lines out)))
    RunsAndPrints exe expected -> do
        found <- findBuilt dir exe
        case found of
            Nothing -> report ("run " ++ exe) False "executable not found under .latti"
            Just path -> do
                (code, out, err) <- readProcessWithExitCode path [] ""
                report ("run " ++ exe) (code == ExitSuccess && out == expected) (out ++ err)
    Runs args status expected -> do
        (code, out, err) <- runLattiApart ("run" : args)
        report ("latti run " ++ unwords args) (code == status && out == expected) (out ++ err)
    ColdLock -> do
        removePathForcibly (dir </> ".latti")
        (code, out) <- runLatti ["lock", "--locked"]
        let solved = "Resolving dependencies..." `elem` lines out
        report "latti lock --locked (cold, from the lock)" (code == ExitSuccess && not solved) out
    Edit file old new -> do
        let path = dir </> file
        text <- readFile path
        length text `seq` case breakOn old text of
            Just (before, after) -> do
                writeFile path (before ++ new ++ drop (length old) after)
                report ("edit " ++ file) True ""
            Nothing -> report ("edit " ++ file) False (show old ++ " not found")
    Write file text -> do
        createDirectoryIfMissing True (takeDirectory (dir </> file))
        writeFile (dir </> file) text
        report ("write " ++ file) True ""
    Remove file -> do
        removePathForcibly (dir </> file)
        report ("remove " ++ file) True ""
    SetIndexState ts -> do
        let path = dir </> "latti.lock"
            set line
                | "index-state:" `isPrefixOf` line = "index-state: " ++ ts
                | otherwise = line
        text <- readFile path
        let ls = lines text
        length text `seq` writeFile path (unlines (map set ls))
        report ("set index-state " ++ ts) (any ("index-state:" `isPrefixOf`) ls) "latti.lock has no index-state"
    Succeeds args has lacks -> expect True args has lacks
    Fails args has lacks -> expect False args has lacks
    PlanJson has -> do
        (code, out, err) <- runLattiApart ["plan"]
        let ok = code == ExitSuccess && take 1 out == "{" && all (`isInfixOf` out) has
        report "latti plan" ok (take 2000 out ++ err)
    PlanStable -> do
        removePathForcibly (dir </> ".latti" </> "build")
        (c1, before, e1) <- runLattiApart ["plan", "--locked"]
        (c2, built) <- runLatti ["build", "--locked"]
        (c3, after, e3) <- runLattiApart ["plan", "--locked"]
        report
            "latti plan, latti build, latti plan (the same plan)"
            (all (== ExitSuccess) [c1, c2, c3] && before == after)
            (e1 ++ built ++ e3 ++ firstDifference before after)
    GraphBeforeBuild file old new unit -> do
        removePathForcibly (dir </> ".latti" </> "build")
        let path = dir </> file
        text <- readFile path
        case length text `seq` breakOn old text of
            Nothing -> report ("break " ++ file) False (show old ++ " not found")
            Just (before, after) -> do
                writeFile path (before ++ new ++ drop (length old) after)
                (code, out) <- runLatti ["build", "--locked", "--keep-going"]
                writeFile path text
                let root = dir </> ".latti" </> "build"
                units <- filter (unit `isInfixOf`) <$> listDirectory root
                graphs <- filter ((== "modules.make") . takeFileName) . concat <$> mapM (walkFiles . (root </>)) units
                report
                    ("latti build --locked --keep-going, with " ++ file ++ " broken (must fail, with the module graph of " ++ unit ++ ")")
                    (code /= ExitSuccess && not (null graphs))
                    (out ++ "\nmodule graphs of " ++ unit ++ ": " ++ show graphs)
    BuildReadOnly -> do
        removePathForcibly (dir </> ".latti" </> "build")
        sources <- sourceTrees dir
        mapM_ (setWritable False) sources
        (code, out) <- runLatti ["build", "--locked"]
        mapM_ (setWritable True) sources
        report "latti build --locked, with read-only sources" (code == ExitSuccess) out
    PlanAfterEdit file old new -> planAfterEdit ["json", "ninja"] file old new
    PlanAfterCompilerPath after -> do
        found <- findExecutable "ghc"
        case found of
            Nothing -> report "find ghc on the PATH" False ""
            Just ghc ->
                let path = takeDirectory ghc </> "." </> takeFileName ghc
                 in -- The Ninja export names a program by its file name,
                    -- so only the JSON plan moves.
                    planAfterEdit ["json"] "cabal.project" after (after ++ "with-compiler: " ++ path ++ "\n")
    Export exes -> do
        ninja <- findExecutable "ninja"
        case ninja of
            Nothing -> do
                hPutStrLn stderr ("--- " ++ takeFileName dir ++ ": export skipped, ninja is not on the PATH")
                return True
            Just _ -> do
                -- A fresh copy: the export fetches and unpacks what it needs.
                let fresh = dir ++ "-ninja"
                removePathForcibly fresh
                copyFixture fresh
                (code, out) <- runLattiIn fresh ["plan", "--format", "ninja"]
                okPlan <- report "latti plan --format ninja" (code == ExitSuccess) out
                if not okPlan
                    then return False
                    else do
                        let ninjaIn args = readCreateProcessWithExitCode (proc "ninja" ("-f" : ".latti/ninja/build.ninja" : args)){cwd = Just fresh} ""
                        (c1, o1, e1) <- ninjaIn []
                        ok1 <- report "ninja" (c1 == ExitSuccess) (o1 ++ e1)
                        (c2, o2, e2) <- ninjaIn ["-n"]
                        ok2 <- report "ninja again (nothing to do)" (c2 == ExitSuccess && "no work to do" `isInfixOf` o2) (o2 ++ e2)
                        (c3, o3, e3) <- ninjaIn ["test"]
                        ok3 <- report "ninja test" (c3 == ExitSuccess) (o3 ++ e3)
                        oks <- forM exes $ \(exe, expected) -> do
                            found <- findBuilt fresh exe
                            case found of
                                Nothing -> report ("ninja: run " ++ exe) False "executable not found under .latti"
                                Just path -> do
                                    (c, o, e) <- readProcessWithExitCode path [] ""
                                    report ("ninja: run " ++ exe) (c == ExitSuccess && o == expected) (o ++ e)
                        return (and (ok1 : ok2 : ok3 : oks))
  where
    -- The oracle of planning, for an edit ('PlanAfterEdit'), where the
    -- plan in each of the formats named must move.
    planAfterEdit moving file old new = do
        let path = dir </> file
            planning = dir </> ".latti" </> "cache" </> "planning"
            -- Beside the project, so that no listing of it changes.
            scratch = dir ++ "-plan"
            saved = scratch </> "planning"
            -- The plan in one form, after an action that sets what
            -- planning kept: whether latti succeeded, and the plan as
            -- text, which is what latti said and every file it wrote.
            -- Each run writes to the same place, which a plan may name.
            export prepare format = do
                let out = scratch </> format
                removePathForcibly out
                () <- prepare
                (code, said) <- runLatti ["plan", "--format", format, "-o", out]
                written <- filesUnder out
                return (code == ExitSuccess, (format, said ++ concat ["== " ++ name ++ "\n" ++ contents ++ "\n" | (name, contents) <- written]))
            exports prepare = do
                (oks, plans) <- unzip <$> mapM (export prepare) ["json", "ninja"]
                return (and oks, plans)
            what = "latti plan after an edit to " ++ file ++ " (brought up to date, it must be the plan made with nothing kept)"
        removePathForcibly scratch
        createDirectoryIfMissing True scratch
        (okBefore, before) <- exports (return ())
        kept <- doesFileExist planning
        text <- readFile path
        case length text `seq` breakOn old text of
            _ | not okBefore -> report ("latti plan before an edit to " ++ file) False (concatMap snd before)
            _ | not kept -> report what False ("planning kept nothing: there is no " ++ planning)
            Nothing -> report ("edit " ++ file) False (show old ++ " not found")
            Just (pre, post) -> do
                copyFile planning saved
                writeFile path (pre ++ new ++ drop (length old) post)
                (okKept, upToDate) <- exports (copyFile saved planning)
                (okNothing, fromNothing) <- exports (removePathForcibly planning)
                writeFile path text
                removePathForcibly scratch
                let differences =
                        [ "The " ++ format ++ " plan brought up to date after the edit to " ++ file ++ " is not the one made with nothing kept (<, then >):\n" ++ firstDifference a b
                        | ((format, a), (_, b)) <- zip upToDate fromNothing
                        , a /= b
                        ]
                    unmoved =
                        [ "The " ++ format ++ " plan is the same before and after the edit to " ++ file ++ ", so the comparison shows nothing.\n"
                        | ((format, a), (_, b)) <- zip before upToDate
                        , format `elem` moving
                        , a == b
                        ]
                    failed = [concatMap snd plans | (False, plans) <- [(okKept, upToDate), (okNothing, fromNothing)]]
                report what (okKept && okNothing && null differences && null unmoved) (concat (take 1 failed ++ differences ++ unmoved))

    expect success args has lacks = do
        (code, out) <- runLatti args
        let ok =
                (code == ExitSuccess) == success
                    && all (`isInfixOf` out) has
                    && not (any (`isInfixOf` out) lacks)
        report ("latti " ++ unwords args ++ (if success then "" else " (must fail)")) ok out

    breakOn needle = go []
      where
        go acc rest
            | needle `isPrefixOf` rest = Just (reverse acc, rest)
            | otherwise = case rest of
                c : cs -> go (c : acc) cs
                [] -> Nothing

    runLatti args = do
        (code, out, err) <- runLattiApart args
        return (code, out ++ err)

    runLattiIn where' args = do
        (code, out, err) <- runLattiApartIn where' args
        return (code, out ++ err)

    -- Standard output and standard error apart.
    runLattiApart = runLattiApartIn dir
    runLattiApartIn where' args = do
        env <- getEnvironment
        readCreateProcessWithExitCode
            (proc latti args)
                { cwd = Just where'
                , env = Just (("LATTI_CACHE_DIR", cache) : filter ((/= "LATTI_CACHE_DIR") . fst) env)
                }
            ""

    -- The project's fixture, copied afresh.
    copyFixture to = do
        fixtures <- fixturesDirectory
        copyTree (fixtures </> takeFileName dir) to

    report what ok out = do
        unless ok $ do
            hPutStrLn stderr ("--- " ++ takeFileName dir ++ ": " ++ what ++ " failed")
            hPutStrLn stderr out
        return ok

-- | The first line where two outputs differ, numbered from 1.
firstDifference :: String -> String -> String
firstDifference a b = go (1 :: Int) (lines a) (lines b)
  where
    go n (x : xs) (y : ys)
        | x == y = go (n + 1) xs ys
        | otherwise = shown n x y
    go n (x : _) [] = shown n x ""
    go n [] (y : _) = shown n "" y
    go _ [] [] = ""
    shown n x y = "first difference, line " ++ show n ++ ":\n< " ++ take 2000 x ++ "\n> " ++ take 2000 y ++ "\n"

-- | Every file and directory of the project's sources, and of the
-- dependencies' unpacked sources under @.latti/src@: the project's own,
-- less @.latti@, and everything under @.latti/src@.
sourceTrees :: FilePath -> IO [FilePath]
sourceTrees dir = do
    entries <- listDirectory dir
    own <- concat <$> mapM (walk . (dir </>)) (filter (/= ".latti") entries)
    let unpacked = dir </> ".latti" </> "src"
    deps <- doesDirectoryExist unpacked
    (dir :) . (own ++) <$> (if deps then walk unpacked else return [])
  where
    walk path = do
        isDir <- doesDirectoryExist path
        if isDir
            then (path :) . concat <$> (mapM (walk . (path </>)) =<< listDirectory path)
            else return [path]

-- | Every file at or under a path, by its name below it and in the order
-- of the names, with its contents, byte for character. None when there
-- is nothing at the path.
filesUnder :: FilePath -> IO [(FilePath, String)]
filesUnder top = do
    exists <- doesPathExist top
    files <- if exists then sort <$> walkFiles top else return []
    forM files $ \file -> do
        contents <- withBinaryFile file ReadMode (\h -> hGetContents h >>= \s -> length s `seq` return s)
        return (makeRelative top file, contents)

-- | Every file under a directory.
walkFiles :: FilePath -> IO [FilePath]
walkFiles path = do
    isDir <- doesDirectoryExist path
    if isDir
        then concat <$> (mapM (walkFiles . (path </>)) =<< listDirectory path)
        else return [path]

setWritable :: Bool -> FilePath -> IO ()
setWritable w path = do
    p <- getPermissions path
    setPermissions path (setOwnerWritable w p)

-- | The executable of this name that a build left under @.latti@: in
-- the @bin/@ of a unit's directory, @.latti/build/<unit>/bin@, and
-- nowhere else.
findBuilt :: FilePath -> String -> IO (Maybe FilePath)
findBuilt dir exe = do
    let root = dir </> ".latti" </> "build"
    units <- listDirectory root
    found <-
        filterM
            doesFileExist
            [root </> unit </> "bin" </> name | unit <- units, name <- [exe, exe <.> "exe"]]
    return (listToMaybe found)

copyTree :: FilePath -> FilePath -> IO ()
copyTree src dst = do
    createDirectoryIfMissing True dst
    entries <- listDirectory src
    mapM_ copyEntry entries
  where
    copyEntry entry = do
        let from = src </> entry
            to = dst </> entry
        isDir <- doesDirectoryExist from
        if isDir then copyTree from to else copyFile from to

trim :: String -> String
trim = dropWhileEnd isSpace . dropWhile isSpace
