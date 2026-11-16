{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | The action graph as a Ninja build (DESIGN.md §13): a directory
-- holding @build.ninja@, @vars.ninja@, @ghc.ninja@ and the inputs the
-- plan generates.
--
-- The build runs from the project root, @ninja -f EXPORT/build.ninja@,
-- and every path in it is relative to the root, so the export can be
-- committed and run elsewhere. Each command runs in its unit's source
-- directory through @cd@, as the build runs it, with the paths in its
-- arguments that lie under the root rewritten relative to that
-- directory. The programs of the machine are variables, set in
-- @vars.ninja@ to the names latti found them by, for the user to
-- override. A generated input is stored under the export directory and
-- copied into place by its edge. The compiler's library directory, which
-- the boot packages' records point into, is the variable @ghc_libdir@
-- in @ghc.ninja@, a file per machine: the export writes it with the
-- library directory latti found, @bootstrap.sh@ rewrites it from
-- @ghc --print-libdir@, and it is not committed. The shell is @sh@ on Unix
-- and @cmd@ on Windows, which is where the two renderings differ: the
-- copy, the stamp, the hash check of a download, the environment of a
-- command, and how the project's directory is named where a program
-- wants a path absolute.
--
-- What @cmd@ imposes, each found by running an export on Windows:
--
-- * Ninja starts a command there with @CreateProcess@, with no shell,
--   so the rule names @cmd@ itself.
-- * @cmd@ replaces every @%NAME%@ in a line before it runs any of it. A
--   variable set in the line is therefore not seen by the rest of it,
--   and one that is not set stays in the text as it is written. So the
--   project's directory is @%CD%@, which is the root when the line is
--   read, whatever @cd@ follows; and a variable is added to only where
--   @if defined@ says it is set.
-- * A POSIX shell that @cmd@ starts is an MSYS program, which makes its
--   arguments out of the command line by rules of its own, and a script
--   it runs takes paths apart at forward slashes. Its arguments are
--   given forward slashes, inside one pair of quotes. A configure
--   script must also be named without a drive's colon
--   ('configureScriptArgument'), which @cmd@ cannot make of @%CD%@, so
--   the script is named from the directory it runs in.
module Latti.Export.Ninja (
    writeNinjaExport,
) where

import Latti.Cmd (Arg, renderArg, textArg)
import qualified Latti.Cmd as Cmd
import Latti.Export
import Latti.Invocation (EnvValue (..))
import Latti.Path (Rooted (..), pathText, renderRelPath, resolve, segments)

import Distribution.Package (UnitId, installedUnitId)
import Distribution.Simple.Compiler (CompilerId (..))
import Distribution.Simple.ConfigureScript (configureScriptArgument)
import Distribution.Pretty (prettyShow)
import Latti.ResponseFile (escapeResponseFileArg)
import Distribution.Simple.Utils (toUTF8LBS, writeFileAtomic)
import Distribution.System (OS (..), Platform (..))

import qualified Data.ByteString.Lazy as LBS
import Data.Char (isAlphaNum)
import Data.List (intercalate, isInfixOf, isPrefixOf, isSuffixOf)
import Data.Map (Map)
import qualified Data.Map as Map
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.FilePath (takeDirectory, takeFileName, (<.>), (</>))
import System.OsPath (OsPath)
import qualified System.FilePath as FilePath

-- | Write the export into the directory: @build.ninja@, @vars.ninja@,
-- @ghc.ninja@ and the generated inputs.
writeNinjaExport :: FilePath -> Graph (Rooted Root) -> IO ()
writeNinjaExport export graph@Graph{graphRoot, graphDistDirectory, graphPlatform = Platform _ os, graphCompilerId, graphCompilerLibDir} = do
    let r0 =
            Renderer
                { rRoot = graphRoot
                , rOS = os
                , rExport = export
                , rLayout = graphLayout graph
                , rPrefixes = Map.empty
                , rTools = tools graph
                , rLibDir = graphCompilerLibDir
                , rDist = graphDistDirectory
                }
        -- Each root once: its directory from the project root.
        r = r0{rPrefixes = Map.fromList [(root, relativeToRoot r0 dir) | (root, dir) <- rootDirectories (graphRoots graph)]}
        (statements, generated) = unzip (map (statement r) (graphSources graph ++ graphHelpers graph ++ concatMap unitGraphEdges (graphUnits graph)))
        body = unlines (concat statements ++ [""] ++ phonies)
        header =
            [ "# The build of the project as latti plans it, for " ++ prettyShow (graphPlatform graph) ++ " and " ++ prettyShow graphCompilerId ++ "."
            , "# Written by `latti plan --format ninja`. Run it from the project root:"
            , "#     ninja -f " ++ npathFile r (export </> "build.ninja")
            , "ninja_required_version = 1.10"
            , "builddir = " ++ npathFile r graphDistDirectory
            , -- First: a program of the compiler's own toolchain is named
              -- from the library directory, and Ninja expands a variable
              -- where it is assigned.
              "include " ++ npathFile r (export </> "ghc.ninja")
            , "include " ++ npathFile r (export </> "vars.ninja")
            , ""
            , "pool fetch"
            , "  depth = 4"
            , ""
            , "# restat: an output a command left as it was, as ghc --make leaves an"
            , "# object it had no reason to write, does not make its readers stale."
            , "rule run"
            , "  command = " ++ shell
            , "  description = $desc"
            , "  restat = 1"
            , ""
            , "rule run_rsp"
            , "  command = " ++ shell
            , "  description = $desc"
            , "  rspfile = $rsp"
            , "  rspfile_content = $rspc"
            , "  restat = 1"
            , ""
            ]
        phonies =
            concat
                [ [ "build " ++ unitTarget g ++ ": phony" ++ concatMap ((' ' :) . npath r) (unitGraphOutputs g)
                  | g <- graphUnits graph
                  ]
                , ["build all: phony" ++ concatMap ((' ' :) . unitTarget) (graphUnits graph)]
                , ["build test: phony" ++ concatMap ((' ' :) . npath r) (concatMap unitGraphTests (graphUnits graph))]
                , ["default all"]
                ]
        -- Ninja gives a command to @sh -c@ on Unix and to @CreateProcess@
        -- on Windows. With @/s@, @cmd@ takes what is between the first
        -- quote and the last as it is, the quotes inside it included.
        shell
            | os == Windows = "cmd /s /c \"$cmd\""
            | otherwise = "$cmd"
        unitTarget g = escapePath (prettyShow (installedUnitId (unitGraphUnit g)))
        -- The variables the build refers to, and nothing else.
        vars =
            [ "# The programs the build runs, as latti found them by name, and those"
            , "# of the compiler's own toolchain, by where the compiler keeps them."
            , "# Set a path here to use another; the export is for " ++ prettyShow graphCompilerId ++ "."
            ]
                ++ [name ++ " = " ++ value | (name, (value, _)) <- Map.toList (rTools r), ("${" ++ name ++ "}") `isInfixOf` body]
        ghcVars =
            [ "# The compiler's library directory, where its boot packages are:"
            , "# this machine's, from ghc --print-libdir. Not committed; the"
            , "# bootstrap writes it."
            , "ghc_libdir = " ++ escapeDollar (map forward graphCompilerLibDir)
            ]
        -- With forward slashes, which Windows takes too: the directory
        -- is also named in response files, where a backslash escapes
        -- the character after it.
        forward c = if c == '\\' then '/' else c
    createDirectoryIfMissing True export
    writeIfChanged (export </> "vars.ninja") (toUTF8LBS (unlines vars))
    writeIfChanged (export </> "ghc.ninja") (toUTF8LBS (unlines ghcVars))
    writeIfChanged (export </> "build.ninja") (toUTF8LBS (unlines header ++ body))
    sequence_
        [ do
            createDirectoryIfMissing True (takeDirectory path)
            writeIfChanged path contents
        | (path, contents) <- concat generated
        ]
  where
    -- A file that is as it was keeps its time: an export written again
    -- over itself does not make the build stale.
    writeIfChanged path contents = do
        present <- doesFileExist path
        same <-
            if present
                then (== contents) <$> (LBS.readFile path >>= \old -> LBS.length old `seq` return old)
                else return False
        if same then return () else writeFileAtomic path contents

data Renderer = Renderer
    { rRoot :: FilePath
    , rOS :: OS
    , rExport :: FilePath
    , rLayout :: Root -> OsPath
    -- ^ Where each root is, for a command's paths, which are relative to
    -- the directory it runs in.
    , rPrefixes :: Map Root FilePath
    -- ^ Each root's directory from the project root, for a build
    -- statement's paths.
    , rTools :: Map String (String, FilePath)
    -- ^ The variable of each tool, its default and its path here.
    , rLibDir :: FilePath
    -- ^ The compiler's library directory, @${ghc_libdir}@ in a command.
    , rDist :: FilePath
    -- ^ The project's build directory.
    }

-- | The tools the graph may run, by variable, each with its default and
-- the path latti found it at: the programs the build was configured
-- with, the ones a command names, and the ones the renderer's own
-- commands need. The default is the program's name, which is what a
-- PATH has: latti may have found @ghc-pkg@ as @ghc-pkg-9.12.2@ beside
-- its @ghc@, or @haddock@ inside the compiler's own directory. A
-- program of the toolchain the compiler ships with (on Windows, its C
-- compiler and archiver, under @mingw@ beside the library directory) is
-- on no PATH, and its default is its place from @${ghc_libdir}@. The
-- path, where a command's argument names it, becomes the variable.
tools :: Graph (Rooted Root) -> Map String (String, FilePath)
tools graph =
    Map.fromList $
        [(variable name, (defaultName path, path)) | (name, path) <- graphPrograms graph]
            ++ concat
                [ toolOf c
                | e <- graphSources graph ++ graphHelpers graph ++ concatMap unitGraphEdges (graphUnits graph)
                , c <- edgeCommands e
                ]
  where
    toolOf c = case c of
        Exec Run{runProgram = Tool name path} -> [(variable name, (defaultName path, path))]
        Fetch{} -> [("curl", ("curl", "curl"))]
        Unpack{} -> [("tar", ("tar", "tar"))]
        MakefileDyndep{} -> [("sh", ("sh", "sh"))]
        _ -> []

    -- The file name, less a compiler version latti found it with:
    -- @ghc-pkg-9.12.2@, @haddock-ghc-9.12.2@.
    defaultName path
        | Just below <- shipped path = "${ghc_libdir}" </> ".." </> "mingw" </> below
        | otherwise = nameOf path

    -- The path below the compiler's own toolchain, for a program in it.
    shipped path
        | null libdir = Nothing
        | below == path || take 1 (FilePath.splitDirectories below) == [".."] = Nothing
        | otherwise = Just below
      where
        libdir = graphCompilerLibDir graph
        below = relativePath (libdir </> ".." </> "mingw") path

    nameOf path =
        let name = takeFileName path
            CompilerId _ version = graphCompilerId graph
            suffixes = ["-ghc-" ++ prettyShow version, "-" ++ prettyShow version]
         in case [take (length name - length suffix) name | suffix <- suffixes, suffix `isSuffixOf` name] of
                stripped : _ -> stripped
                [] -> name

-- | The Ninja variable that stands for a program.
variable :: String -> String
variable name = case name of
    "gcc" -> "cc"
    "g++" -> "cxx"
    "gpp" -> "cxx"
    _ -> map (\c -> if isAlphaNum c then c else '_') name

-- | One build statement, and the generated files its commands need.
statement :: Renderer -> Edge (Rooted Root) -> ([String], [(FilePath, LBS.ByteString)])
statement r Edge{..} =
    ( [ "build "
            ++ unwords (map (npath r) edgeOutputs)
            ++ implicit (map (npath r) edgeImplicitOutputs)
            ++ ": "
            ++ rule
            ++ concatMap (' ' :) (map (npath r) edgeInputs ++ map (npathFile r) extraInputs)
            ++ implicit (map (npath r) edgeImplicitInputs)
            ++ orderOnly (map (npath r) edgeOrderOnly)
      , "  desc = " ++ escapeValue edgeDescription
      , "  cmd = " ++ intercalate " && " (map fst rendered)
      ]
        ++ [ "  rsp = " ++ npathFile r rspFile
           | Just _ <- [responseFile]
           ]
        ++ [ "  rspc = " ++ content
           | Just content <- [responseFile]
           ]
        ++ ["  pool = " ++ pool | Just pool <- [fmap poolName edgePool]]
        ++ ["  dyndep = " ++ npath r file | Just file <- [edgeDyndep]]
        -- Ninja reads a depfile's paths from its root: one written
        -- relative to another directory, as the C compiler writes them
        -- relative to the package, cannot be named (DESIGN.md §11). It
        -- is kept on disk, without @deps = gcc@, for latti build to read
        -- too.
        ++ ["  depfile = " ++ npath r file | Depfile file dir <- take 1 edgeDiscovered, absolute r dir `sameDirectory` rRoot r]
        ++ [""]
    , concatMap snd rendered
    )
  where
    -- The commands run in one shell: a @cd@ of one is the directory of
    -- the next.
    rendered = go (rRoot r) edgeCommands
      where
        go _ [] = []
        go cwd (c : cs) = let (text, files, cwd') = command r cwd rspFile c in (text, files) : go cwd' cs
    rule = if responseFile == Nothing then "run" else "run_rsp"
    rspFile = case edgeOutputs of
        out : _ -> absolute r out <.> "rsp"
        [] -> error "statement: an edge without outputs"
    responseFile = case [(runDirectory, args) | Exec Run{runDirectory, runResponseFile = Just args} <- edgeCommands] of
        (dir, args) : _ -> Just (unwords (map (responseArg r (absolute r dir) . fmap (absolute r)) args))
        [] -> Nothing
    extraInputs = concat [generatedInputs r c | c <- edgeCommands]
    implicit [] = ""
    implicit xs = " | " ++ unwords xs
    orderOnly [] = ""
    orderOnly xs = " || " ++ unwords xs
    poolName ConsolePool = "console"
    poolName FetchPool = "fetch"

-- | The files a command reads that the renderer writes: a generated
-- input, a dyndep script.
generatedInputs :: Renderer -> Command (Rooted Root) -> [FilePath]
generatedInputs r c = case c of
    Write path _ -> [stored r path]
    ResponseFile{responseFileTo} -> [stored r responseFileTo]
    MakefileDyndep{dyndepTo} -> [stored r dyndepTo <.> "sh"]
    _ -> []

-- | Where a generated input is kept in the export, by its root: under
-- the directory named after its unit, at its path under the unit's
-- directory; at its path under the build directory, for a helper's
-- (the dependency plugin's) or another root below it (a package's
-- unpacked sources); or under @gen/@ at its path under the root. No path
-- in the export names the build directory, which projects keep out of
-- version control by its name (@.latti/@), at any depth.
stored :: Renderer -> Rooted Root -> FilePath
stored r@Renderer{rRoot, rExport, rDist} rooted@(Rooted root rel) = case root of
    UnitDir unit -> rExport </> unitName unit </> pathText (renderRelPath rel)
    BuildDir -> rExport </> pathText (renderRelPath rel)
    _
        | path `isUnder` rDist -> rExport </> relativePath rDist path
        | otherwise -> rExport </> "gen" </> relativePath rRoot path
  where
    path = absolute r rooted
    unitName :: UnitId -> FilePath
    unitName = prettyShow

-- | One command as the shell runs it, given the shell's directory: the
-- text, the files written for it, and the shell's directory after it.
command :: Renderer -> FilePath -> FilePath -> Command (Rooted Root) -> (String, [(FilePath, LBS.ByteString)], FilePath)
command r@Renderer{rOS, rRoot} cwd rspFile c = case c of
    -- The file is stored in the export, and copied into place.
    Write path contents ->
        let (text, _, cwd') = commandAt r cwd rspFile (Copy (stored r path) (absolute r path))
         in (text, [(stored r path, contents)], cwd')
    -- A response file is stored too, with its paths spelled from the
    -- directory of the programs that read it. Ninja keeps no response
    -- file of its own after the command that reads it.
    ResponseFile{..} ->
        let (text, _, cwd') = commandAt r cwd rspFile (Copy (stored r responseFileTo) (absolute r responseFileTo))
            spelled = escapeResponseFileArg . spellArg r (absolute r responseFileDirectory) . fmap (absolute r)
         in (text, [(stored r responseFileTo, toUTF8LBS (unlines (map spelled responseFileArguments)))], cwd')
    MakefileDyndep{..} ->
        ( (if cwd `sameDirectory` rRoot then "" else cd (spath r cwd rRoot) ++ " && ")
            ++ tool "sh"
            ++ " "
            ++ spath r rRoot script
        , [(script, toUTF8LBS (makefileDyndepScript r (absolute r dyndepMakefile) (absolute r dyndepDirectory) (map (absolute r) dyndepTargets) (absolute r dyndepTo) (absolute r dyndepDepfile)))]
        , rRoot
        )
      where
        script = stored r dyndepTo <.> "sh"
    _ -> commandAt r cwd rspFile (fmap (absolute r) c)
  where
    tool name = "${" ++ name ++ "}"
    cd dir
        | rOS == Windows = "cd /d " ++ dir
        | otherwise = "cd " ++ dir

-- | A command whose paths are absolute, as the shell runs it.
commandAt :: Renderer -> FilePath -> FilePath -> Command FilePath -> (String, [(FilePath, LBS.ByteString)], FilePath)
commandAt r@Renderer{rOS, rRoot} cwd rspFile c = case c of
    Exec Run{..} ->
        ( concat
            [ if not windows && (runAbsolute || any (needsRoot . snd) runEnvironment) then captureRoot cwd ++ " && " else ""
            , if runDirectory `sameDirectory` cwd then "" else cd (spath r cwd runDirectory) ++ " && "
            , environment runEnvironment
            , program runDirectory runProgram
            , let argument
                    | runAbsolute && windows && posixShell runProgram = posixArg r runDirectory
                    | runAbsolute = absoluteArg r
                    | otherwise = arg r runDirectory
               in concatMap ((' ' :) . argument) runArguments
            , maybe "" (const (" @" ++ quote (relativePath runDirectory rspFile))) runResponseFile
            ]
        , []
        , runDirectory
        )
    Copy from to -> (copy from to, [], cwd)
    CopyTree from to -> (copyTree from to, [], cwd)
    Move from to -> (move from to, [], cwd)
    RemoveFile path -> (removeFile path, [], cwd)
    RemoveTree path -> (removeTree path, [], cwd)
    Touch path -> (touch path, [], cwd)
    Stamp path -> (touch path, [], cwd)
    Fetch{..} -> (fetch fetchUrl fetchSha256 fetchTo, [], cwd)
    Unpack{..} ->
        ( -- -m: the files get the time of the extraction, not the one
          -- in the archive, which would be older than the tarball and
          -- make the edge stale forever.
          tool "tar" ++ maybe "" (\m -> " --exclude " ++ quote m) unpackExclude ++ " -xzmf " ++ p unpackTarball ++ " -C " ++ p unpackInto
        , []
        , cwd
        )
    Write{} -> error "commandAt: a write is rendered from its root"
    ResponseFile{} -> error "commandAt: a response file is rendered from its root"
    MakefileDyndep{} -> error "commandAt: a dyndep script is rendered from its root"
  where
    windows = rOS == Windows
    -- A path in a command, from the shell's directory.
    p = spath r cwd
    quote = shellQuote rOS
    tool name = "${" ++ name ++ "}"

    cd dir
        | windows = "cd /d " ++ dir
        | otherwise = "cd " ++ dir

    -- The root, absolute, in a variable of the shell, for the arguments
    -- that need it so ('absoluteArg'). On Windows it is @%CD%@ and
    -- nothing is captured.
    captureRoot from = "root=\"$$PWD" ++ (if from `sameDirectory` rRoot then "" else "/" ++ relativePath from rRoot) ++ "\""

    posixShell prog = case prog of
        Tool "sh" _ -> True
        _ -> False

    program dir prog = case prog of
        Tool name _ -> "${" ++ variable name ++ "}"
        Path path ->
            let rel = spath r dir path
             in if any FilePath.isPathSeparator rel || windows then rel else "./" ++ rel

    -- A path under the root in a variable is absolute, through the root
    -- the shell captured: the program may run anywhere.
    needsRoot value = case value of
        EnvSet v -> v `isUnder` rRoot
        EnvPrependPath dirs -> any (`isUnder` rRoot) dirs
        EnvAppendWords _ -> False
    environment vars
        | windows = concat [cmdSet name value ++ " && " | (name, value) <- vars]
        | otherwise = concat [name ++ "=" ++ shValue name value ++ " " | (name, value) <- vars]
    shValue name value = case value of
        EnvSet v -> rooted v
        EnvPrependPath dirs -> intercalate "':'" (map rooted dirs) ++ "':'\"$$" ++ name ++ "\""
        EnvAppendWords ws -> "\"$$" ++ name ++ " \"" ++ named (quote ws)
    -- A variable that is added to is read only where it is set: cmd
    -- leaves @%NAME%@ in the text when it is not.
    cmdSet name value = case value of
        EnvSet v -> set (cmdRooted v)
        EnvPrependPath dirs ->
            let added = intercalate ";" (map cmdRooted dirs)
             in ifDefined (set (added ++ ";%" ++ name ++ "%")) (set added)
        EnvAppendWords ws -> ifDefined (set ("%" ++ name ++ "% " ++ named ws)) (set (named ws))
      where
        set v = "set \"" ++ name ++ "=" ++ v ++ "\""
        ifDefined yes no = "(if defined " ++ name ++ " (" ++ yes ++ ") else (" ++ no ++ "))"
    rooted v
        | v `isUnder` rRoot = "\"$$root\"" ++ named (quote (drop (length rRoot) v))
        | otherwise = named (quote v)
    cmdRooted v
        | v `isUnder` rRoot = "%CD%" ++ named (drop (length rRoot) v)
        | otherwise = named v
    -- A value's text for Ninja, the programs and the compiler's library
    -- directory in it by their variables.
    named = substituteTools r . escapeDollar

    copy from to
        | windows = "copy /y " ++ p from ++ " " ++ p to ++ " > nul"
        | otherwise = "cp " ++ p from ++ " " ++ p to
    copyTree from to
        | windows = "xcopy /e /i /y /q " ++ p from ++ " " ++ p to ++ " > nul"
        | otherwise = "rm -rf " ++ p to ++ " && cp -R " ++ p from ++ " " ++ p to
    move from to
        | windows = "move /y " ++ p from ++ " " ++ p to ++ " > nul"
        | otherwise = "mv " ++ p from ++ " " ++ p to
    removeFile path
        | windows = "(if exist " ++ p path ++ " del /q " ++ p path ++ ")"
        | otherwise = "rm -f " ++ p path
    removeTree path
        | windows = "(if exist " ++ p path ++ " rmdir /s /q " ++ p path ++ ")"
        | otherwise = "rm -rf " ++ p path
    -- Create it empty if missing, else only update its time: never
    -- truncate, since it may be a file a tool wrote (c2hs's C file).
    touch path
        | windows = "(if exist " ++ p path ++ " (copy /b " ++ p path ++ " +,, " ++ p path ++ " >nul) else (type nul > " ++ p path ++ "))"
        | otherwise = "touch " ++ p path

    -- Download to a temporary name, check, and rename, so that the file
    -- exists only if it matched; delete the temporary on failure.
    fetch url sha to =
        let tmp = p to ++ ".part"
            download = tool "curl" ++ " -fsSL -o " ++ tmp ++ " " ++ quote (escapeDollar url)
            check = case sha of
                Nothing -> []
                Just hash -> case rOS of
                    Windows -> ["certutil -hashfile " ++ tmp ++ " SHA256 | findstr /i " ++ hash ++ " > nul"]
                    OSX -> ["echo " ++ quote (hash ++ "  " ++ tmp) ++ " | shasum -a 256 -c - > /dev/null"]
                    _ -> ["echo " ++ quote (hash ++ "  " ++ tmp) ++ " | sha256sum -c - > /dev/null"]
            rename
                | windows = "move /y " ++ tmp ++ " " ++ p to ++ " > nul"
                | otherwise = "mv " ++ tmp ++ " " ++ p to
            cleanup
                | windows = "(del /q " ++ tmp ++ " & exit /b 1)"
                | otherwise = "(rm -f " ++ tmp ++ "; exit 1)"
         in "(" ++ intercalate " && " (download : check ++ [rename]) ++ " || " ++ cleanup ++ ")"

-- | The script that turns the makefile @ghc -M@ wrote into the dyndep
-- file of a component's compiles and the discovery edge's own depfile,
-- as 'Latti.Build' does in-process: the files the modules read, their
-- sources and CPP includes, once each, the interfaces of home modules
-- left out, the paths made absolute from the package directory, where
-- GHC ran. Run from the root.
makefileDyndepScript :: Renderer -> FilePath -> FilePath -> [FilePath] -> FilePath -> FilePath -> String
makefileDyndepScript r makefile dir targets to depfile =
    unlines $
        [ "#!/bin/sh"
        , "# The files the modules of a component read, from the makefile of"
        , "# ghc -M, as the dyndep file of its compiles (DESIGN.md §11)."
        , "set -e"
        , "dir=\"$PWD\"/" ++ q (relativePath (rRoot r) dir)
        , "sed -e '/^#/d' -e 's/^.* : //' -e 's/\\\\ / /g' " ++ q makefile ++ " |"
        , "  grep -v -E '\\.([A-Za-z0-9]*_)?hi(-boot)?$' |"
        , "  while IFS= read -r f; do"
        , "    case $f in"
        , "      /* | [A-Za-z]:[/\\\\]*) printf '%s\\n' \"$f\" ;;"
        , "      *) printf '%s\\n' \"$dir/$f\" ;;"
        , "    esac"
        , "  done | awk '!seen[$0]++' > " ++ list
        , "deps=$(sed -e 's/\\$/$$/g' -e 's/ /$ /g' -e 's/:/$:/g' " ++ list ++ " | tr '\\n' ' ')"
        , "{"
        , "  echo 'ninja_dyndep_version = 1'"
        ]
            ++ [ "  printf '%s\\n' " ++ q ("build " ++ escapePath (relativeToRoot r target) ++ ": dyndep") ++ "\"${deps:+ | $deps}\""
               | target <- targets
               ]
            ++ [ "} > " ++ q to
               , "{"
               , "  printf '%s:' " ++ q (escapeDepfile (relativeToRoot r to))
               , "  sed -e 's/\\$/$$/g' -e 's/ /\\\\ /g' -e 's/^/ /' " ++ list ++ " | tr -d '\\n'"
               , "  echo"
               , "} > " ++ q depfile
               , "rm -f " ++ list
               ]
  where
    q = shellQuote (rOS r) . relativeToRoot r
    list = q (to <.> "list")
    escapeDepfile = concatMap (\c -> case c of ' ' -> "\\ "; '$' -> "$$"; _ -> [c])

-- | An argument of a program run in a directory, spelled: its paths as
-- the build spells them ('spellPath'), the paths under the root in its
-- text made relative to that directory too, then quoted for the shell,
-- escaped for Ninja, and the tools' paths replaced by their variables.
arg :: Renderer -> FilePath -> Arg FilePath -> String
arg r dir = substituteTools r . escapeDollar . shellQuote (rOS r) . spellArg r dir

-- | The argument's text, its paths spelled from the directory, and the
-- paths a piece of text still holds found by the root and made relative
-- (a preprocessor's arguments, as Cabal's code builds them).
spellArg :: Renderer -> FilePath -> Arg FilePath -> String
spellArg r dir = concatMap piece . Cmd.pieces
  where
    piece (Cmd.Text s) = rewriteRoot r dir s
    piece (Cmd.Input p) = spellPath (rRoot r) dir p
    piece (Cmd.Output p) = spellPath (rRoot r) dir p
    piece (Cmd.Path p) = spellPath (rRoot r) dir p

-- | An argument whose paths under the root the program wants absolute:
-- the root becomes the shell's variable, set by the command.
absoluteArg :: Renderer -> Arg FilePath -> String
absoluteArg r = absoluteText r . renderArg id

absoluteText :: Renderer -> String -> String
absoluteText r@Renderer{rRoot, rOS} s = case breakOnRoot rRoot s of
    Just (before, path)
        -- One pair of quotes around the whole, the root within: its
        -- directory may have a space in it.
        | rOS == Windows -> substituteTools r (escapeDollar (cmdQuoted (before ++ "%CD%" ++ drop (length rRoot) path)))
        | otherwise ->
            let rest = drop (length rRoot) path
             in substituteTools r (escapeDollar (shellQuote rOS before)) ++ "\"$$root\"" ++ substituteTools r (escapeDollar (shellQuote rOS rest))
    Nothing -> arg r rRoot (textArg s)

-- | An argument of a POSIX shell that @cmd@ starts, run in a directory,
-- whose paths under the root the script wants absolute. A path the
-- platform spells has the root as @%CD%@ with its backslashes made
-- forward slashes, and the path below it likewise. A path spelled for
-- the shell already, with no drive's colon
-- ('configureScriptArgument': the script itself), cannot be made from
-- @%CD%@ in @cmd@, and is given from the directory instead, which a
-- configure script takes as well.
posixArg :: Renderer -> FilePath -> Arg FilePath -> String
posixArg r@Renderer{rRoot} dir a
    | Just ("", path) <- breakOnRoot shellRoot s =
        tidy (map forward (relativePath dir (rRoot ++ map backward (drop (length shellRoot) path))))
    | Just (before, path) <- breakOnRoot rRoot s =
        tidy (before ++ "%CD:\\=/%" ++ map forward (drop (length rRoot) path))
    | otherwise = arg r rRoot (textArg s)
  where
    s = renderArg id a
    shellRoot = configureScriptArgument rRoot
    tidy = substituteTools r . escapeDollar . cmdQuoted
    forward c = if c == '\\' then '/' else c
    backward c = if c == '/' then '\\' else c

-- | In double quotes, for @cmd@ and for the program that reads the
-- command line after it.
cmdQuoted :: String -> String
cmdQuoted s = '"' : concatMap (\c -> if c == '"' then "\\\"" else [c]) s ++ "\""

-- | An argument in a response file: the same, escaped for the response
-- file instead of the shell.
responseArg :: Renderer -> FilePath -> Arg FilePath -> String
responseArg r dir = substituteToolsAs escapeResponseFileArg r . escapeDollar . escapeResponseFileArg . spellArg r dir

-- | A tool's path in an argument becomes its variable, and the
-- compiler's library directory @${ghc_libdir}@.
substituteTools :: Renderer -> String -> String
substituteTools = substituteToolsAs id

-- | 'substituteTools' in text that was escaped by the function, which is
-- how the paths are spelled in it: a response file doubles the
-- backslashes of a Windows path.
substituteToolsAs :: (String -> String) -> Renderer -> String -> String
substituteToolsAs spelled Renderer{rTools, rLibDir} s0 =
    foldr substitute (libdir s0) (Map.toList rTools)
  where
    substitute (name, (_, path)) s
        | not (any FilePath.isPathSeparator path) = s
        | otherwise = replace (spelled path) ("${" ++ name ++ "}") s
    libdir s
        | null rLibDir = s
        | otherwise = replace (spelled rLibDir) "${ghc_libdir}" s
    replace needle with s
        | needle `isInfixOf` s = go s
        | otherwise = s
      where
        go [] = []
        go t@(c : cs)
            | needle `isPrefixOf` t = with ++ go (drop (length needle) t)
            | otherwise = c : go cs

-- | A path under the root in the argument, relative to the directory the
-- command runs in. The path is taken to run to the end of the argument.
rewriteRoot :: Renderer -> FilePath -> String -> String
rewriteRoot Renderer{rRoot} dir s = case breakOnRoot rRoot s of
    Just (before, path) -> before ++ relativePath dir path
    Nothing -> s

-- | The text before the root in an argument, and the path from the root
-- on, when the argument names a path under the root.
breakOnRoot :: FilePath -> String -> Maybe (String, String)
breakOnRoot root s = case breakOn root s of
    Just (before, path)
        | path == root || isSeparatorAfter path -> Just (before, path)
    _ -> Nothing
  where
    isSeparatorAfter path = case drop (length root) path of
        c : _ -> FilePath.isPathSeparator c
        [] -> False
    breakOn needle = go []
      where
        go acc rest
            | needle `isPrefixOf` rest = Just (reverse acc, rest)
            | otherwise = case rest of
                c : cs -> go (c : acc) cs
                [] -> Nothing

-- | A path in a build statement, from its root's directory, escaped.
npath :: Renderer -> Rooted Root -> String
npath r@Renderer{rPrefixes} (Rooted root rel) = escapePath $ case root of
    Unrooted path -> relativeToRoot r path
    _ -> case (Map.lookup root rPrefixes, segments rel) of
        (Just prefix, []) -> prefix
        (Just ".", _) -> pathText (renderRelPath rel)
        (Just prefix, _) -> prefix </> pathText (renderRelPath rel)
        (Nothing, _) -> error ("npath: no directory for " ++ show root)

-- | A file of the export in a build statement: relative to the root,
-- escaped.
npathFile :: Renderer -> FilePath -> String
npathFile r = escapePath . relativeToRoot r

-- | Where a path is.
absolute :: Renderer -> Rooted Root -> FilePath
absolute Renderer{rLayout} = pathText . resolve rLayout

-- | A path in a command run in a directory, relative to it and quoted.
spath :: Renderer -> FilePath -> FilePath -> String
spath r dir path = shellQuote (rOS r) (relativePath dir path)

relativeToRoot :: Renderer -> FilePath -> FilePath
relativeToRoot Renderer{rRoot} path
    | path `isUnder` rRoot = relativePath rRoot path
    | otherwise = path

sameDirectory :: FilePath -> FilePath -> Bool
sameDirectory a b = relativePath a b == "."

-- | Ninja's escapes in a path: a space, a colon and a dollar.
escapePath :: String -> String
escapePath = concatMap escape
  where
    escape c = case c of
        ' ' -> "$ "
        ':' -> "$:"
        '$' -> "$$"
        _ -> [c]

-- | Ninja's escape in a variable value: a dollar.
escapeDollar :: String -> String
escapeDollar = concatMap (\c -> if c == '$' then "$$" else [c])

escapeValue :: String -> String
escapeValue = escapeDollar . filter (/= '\n')

-- | Quoted for the shell of the platform, when it needs quoting.
shellQuote :: OS -> String -> String
shellQuote os s
    | null s = quotes
    | all safe s = s
    | os == Windows = '"' : concatMap cmdEscape s ++ "\""
    | otherwise = '\'' : concatMap shEscape s ++ "'"
  where
    quotes = if os == Windows then "\"\"" else "''"
    safe c = isAlphaNum c || c `elem` "-_./=+:,@%^"
    shEscape '\'' = "'\\''"
    shEscape c = [c]
    cmdEscape '"' = "\\\""
    cmdEscape c = [c]
