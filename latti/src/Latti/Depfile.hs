{-# LANGUAGE LambdaCase #-}

-- | What a program says it read, in the formats GHC and the C compiler
-- write it (DESIGN.md §11): a dependency file in Make's
-- syntax, from @ghc -M@ or from the C compiler's @-MD@, and the
-- @addDependentFile@ usages in GHC's interface dumps (@-ddump-hi@). The
-- engine reads them for the files an edge read that it could not name
-- before it ran; the discovery edge turns @ghc -M@'s makefile into the
-- dyndep file of a component's compiles.
module Latti.Depfile (
    -- * Make's syntax
    Rule (..),
    parseMakefile,
    renderDepfile,
    isInterfaceFile,

    -- * @ghc -M@
    moduleDependencies,
    moduleSources,

    -- * Interface dumps
    dumpFiles,
    dependentFiles,

    -- * Paths
    resolvePath,
) where

import Data.Char (isSpace)
import Data.List (isSuffixOf, nub)
import System.FilePath (dropExtension, isAbsolute, joinPath, normalise, splitDirectories, takeExtension, (</>))

-- | One rule of a makefile: its targets and what they depend on.
data Rule = Rule
    { ruleTargets :: [FilePath]
    , ruleDependencies :: [FilePath]
    }
    deriving (Eq, Show)

-- | The rules of a dependency file in Make's syntax, as GCC, Clang and
-- @ghc -M@ write it: a line continued by a backslash at its end; a space
-- or @#@ in a path escaped by a backslash and a dollar doubled; a line
-- whose first non-blank character is @#@ a comment (a @#@ later in a line
-- is not); the targets ending at the first word that
-- ends in a colon, or a colon of its own, so that a drive letter
-- (@C:/x@) is not taken for the separator.
parseMakefile :: String -> [Rule]
parseMakefile = concatMap rule . logicalLines . lines
  where
    logicalLines ls = case ls of
        [] -> []
        l : rest
            | continued l ->
                let (more, rest') = splitAt 1 (logicalLines rest)
                 in (init l ++ " " ++ concat more) : rest'
            | otherwise -> l : logicalLines rest
    continued l = not (null l) && last l == '\\'
    rule l = case dropWhile isSpace l of
        '#' : _ -> []
        l' -> case break isSeparator (words' l') of
            (targets, sep : deps) -> [Rule (targets ++ [init sep | sep /= ":"]) deps]
            _ -> []
    isSeparator w = ":" `isSuffixOf` w

    -- Words, with Make's escapes taken off.
    words' s = case dropWhile isSpace s of
        "" -> []
        s' -> let (w, rest) = word s' in w : words' rest
    word s = case s of
        '\\' : ' ' : rest -> let (w, r) = word rest in (' ' : w, r)
        '\\' : '#' : rest -> let (w, r) = word rest in ('#' : w, r)
        '$' : '$' : rest -> let (w, r) = word rest in ('$' : w, r)
        c : rest
            | isSpace c -> ([], rest)
            | otherwise -> let (w, r) = word rest in (c : w, r)
        [] -> ([], [])

-- | A dependency file of one target, in Make's syntax, as Ninja's
-- @depfile@ reads it.
renderDepfile :: FilePath -> [FilePath] -> String
renderDepfile target deps =
    escape target ++ ":" ++ concatMap (\d -> " \\\n  " ++ escape d) deps ++ "\n"
  where
    escape = concatMap $ \case
        ' ' -> "\\ "
        '#' -> "\\#"
        '$' -> "$$"
        c -> [c]

-- | An interface file, of any way: @.hi@, @.dyn_hi@, @.p_hi@ and their
-- @-boot@ forms. @ghc -M@ names the interfaces of the home modules a
-- module imports, which are the compile's own outputs, not its inputs.
isInterfaceFile :: FilePath -> Bool
isInterfaceFile path = any (`isSuffixOf` ext) [".hi", "_hi", ".hi-boot", "_hi-boot"]
  where
    ext = takeExtension path

-- | What @ghc -M@ says the component's modules read: each module's source
-- and its CPP includes, once each, in the order first named; the
-- interfaces of home modules left out.
moduleDependencies :: [Rule] -> [FilePath]
moduleDependencies rules = nub [d | Rule _ deps <- rules, d <- deps, not (isInterfaceFile d)]

-- | Each module's source, by its object, as @ghc -M@ names them: the
-- first rule of an object is the one on its source. An @.hs-boot@
-- module's object ends in @-boot@ and is left out.
moduleSources :: [Rule] -> [(FilePath, FilePath)]
moduleSources rules = go [] rules
  where
    go _ [] = []
    go seen (Rule targets deps : rest) = case (targets, deps) of
        (obj : _, src : _)
            | obj `notElem` seen
            , not ("-boot" `isSuffixOf` obj)
            , not (isInterfaceFile src) ->
                (obj, src) : go (obj : seen) rest
        (obj : _, _) -> go (obj : seen) rest
        _ -> go seen rest

-- | Where GHC writes the interface dump of a module, given the directory
-- it runs in, its @-dumpdir@ and the module's source as GHC found it:
-- the dump directory, then the source path without its extension, then
-- the way's tag and @dump-hi@. A source path that is absolute replaces
-- the dump directory, so such a dump lands beside its source; one GHC
-- found under the directory it runs in may be named either way, so both
-- are given. Every way's name is listed: the static and dynamic pair of
-- @-dynamic-too@ writes two, a profiled compile its own.
dumpFiles :: FilePath -> FilePath -> FilePath -> [FilePath]
dumpFiles cwd dumpDir source =
    nub
        [ resolvePath cwd (prefix ++ "." ++ tag ++ "dump-hi")
        | prefix <- [dumpDir </> dropExtension source, dropExtension (resolvePath cwd source)]
        , tag <- ["", "dyn.", "p.", "p_dyn."]
        ]

-- | The files an interface dump says the module's splices depended on:
-- its @addDependentFile "PATH" HASH@ lines, the path as GHC printed it,
-- between the first and the last quote.
dependentFiles :: String -> [FilePath]
dependentFiles text =
    [ path
    | l <- lines text
    , Just rest <- [stripPrefix' "addDependentFile \"" (dropWhile isSpace l)]
    , let path = reverse (drop 1 (dropWhile (/= '"') (reverse rest)))
    , not (null path)
    ]
  where
    stripPrefix' p s = if take (length p) s == p then Just (drop (length p) s) else Nothing

-- | A path a program printed, made absolute against the directory it ran
-- in, with each @..@ taken back against the component before it, as
-- @cd@ does.
resolvePath :: FilePath -> FilePath -> FilePath
resolvePath dir path = joinPath (reverse (foldl step [] (splitDirectories (normalise full))))
  where
    full = if isAbsolute path then path else dir </> path
    step (prev : rest) ".."
        | prev /= "..", not (isAbsolute prev) = rest
    step acc "." = acc
    step acc part = part : acc
