{-# LANGUAGE GHC2021 #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE DerivingVia #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RecordWildCards #-}

-- | The dependency plugin (DESIGN.md, section 10): a GHC frontend
-- plugin that writes a component's module graph as a makefile, as
-- @ghc -M@ writes it, and as JSON, with each module's sources, imports,
-- the modules it imports from other units with their interfaces, CPP
-- includes, options, preprocessor, and whether it may run splices.
--
-- This is not a module of latti. latti embeds this file
-- ("Latti.Plugin"), and a build compiles it against the project's GHC
-- into a package of its own and runs it as
--
-- > ghc -plugin-package latti-make-deps --frontend Latti.Plugin.MakeDeps
-- >     -ffrontend-opt FILE.json -ffrontend-opt=@FILE.rsp
-- >     -include-cpp-deps -dep-makefile FILE MODULE...
--
-- with the component's own flags. It depends on the compiler's boot
-- packages only, and is for GHC 9.12.
--
-- The code is GHC's @GHC.Driver.MakeFile@ as GHC MR !11994 extends it
-- with @-dep-json@, packaged out of tree as @ghc-make-deps@, in one
-- module. What differs from that package:
--
-- * The session's mode is 'MkDepend', as @ghc -M@'s is. GHC runs a
--   frontend plugin in the one-shot mode, whose finder looks for a home
--   module's interface and never its source, so given module names the
--   plugin found none.
-- * The makefile is the one @-dep-makefile@ names, as for @ghc -M@, not
--   @deps.make@.
-- * The JSON goes to the file the frontend option names, and is not
--   written without one, rather than to @deps.json@.
-- * A frontend option @\@FILE@ names a response file of flags that the
--   plugin gives the session itself: the package dbs and the units the
--   component depends on. To load a plugin GHC loads the library of
--   every unit its command line exposes, and the module graph is wanted
--   before those are built (DESIGN.md, section 10).
-- * The JSON names what a module reads of other units (DESIGN.md,
--   section 10). Its @packages@ field is written whatever
--   @-include-pkg-deps@ says, which decides the makefile alone, and
--   gives each imported module with the interface it is read from. A
--   field @splices@ says whether @TemplateHaskell@ or @QuasiQuotes@ is
--   on for the module.
--
-- Copyright 2002, The University Court of the University of Glasgow.
-- All rights reserved.
--
-- Redistribution and use in source and binary forms, with or without
-- modification, are permitted provided that the following conditions are
-- met:
--
-- - Redistributions of source code must retain the above copyright
-- notice, this list of conditions and the following disclaimer.
--
-- - Redistributions in binary form must reproduce the above copyright
-- notice, this list of conditions and the following disclaimer in the
-- documentation and/or other materials provided with the distribution.
--
-- - Neither name of the University nor the names of its contributors may
-- be used to endorse or promote products derived from this software
-- without specific prior written permission.
--
-- THIS SOFTWARE IS PROVIDED BY THE UNIVERSITY COURT OF THE UNIVERSITY OF
-- GLASGOW AND THE CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED
-- WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF
-- MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN
-- NO EVENT SHALL THE UNIVERSITY COURT OF THE UNIVERSITY OF GLASGOW OR THE
-- CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
-- EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
-- PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
-- PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
-- LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
-- NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
-- SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
module Latti.Plugin.MakeDeps (frontendPlugin) where

import Control.Monad (unless, when)
import Data.Foldable (for_, traverse_)
import Data.IORef
import Data.List (partition)
import Data.Monoid (Any (..), (<>))
import GHC.Data.FastString (FastString, lexicalCompareFS, unpackFS)
import GHC.Data.Graph.Directed (SCC (..))
import GHC.Data.Maybe
import GHC.Data.OsPath (unsafeDecodeUtf)
import GHC.Driver.Config.Parser (initParserOpts)
import GHC.Driver.DynFlags
import GHC.Driver.Env
import GHC.Driver.Errors.Types
import GHC.Driver.Make
import GHC.Driver.Monad
import GHC.Driver.Phases (Phase (Unlit), StopPhase (StopPreprocess), startPhase)
import GHC.Driver.Pipeline (TPhase (T_FileArgs, T_Unlit), mkPipeEnv, runPipeline, use)
import GHC.Driver.Pipeline.Monad (PipelineOutput (NoOutputFile))
import GHC.Driver.Plugins (FrontendPlugin (..), defaultFrontendPlugin)
import GHC.Driver.Session (pgm_F)
import GHC.Generics (Generic, Generically (Generically))
import GHC.Iface.Errors.Types
import GHC.Iface.Load (cannotFindModule)
import GHC.Parser.Header (getOptions)
import GHC.Prelude
import GHC.ResponseFile (unescapeArgs)
import GHC.Types.PkgQual
import GHC.Types.SourceError
import GHC.Types.SrcLoc
import GHC.Unit (
    GenericUnitInfo,
    PackageName (..),
    UnitInfo,
 )
import GHC.Unit.Env (HomeUnitEnv (..), UnitEnv (..), unitEnv_map)
import GHC.Unit.Finder
import GHC.Unit.Module
import GHC.Unit.Module.Graph
import GHC.Unit.Module.ModSummary
import GHC.Unit.State (lookupUnitId)
import GHC.Utils.Error
import GHC.Utils.Exception
import GHC.Utils.Json (
    JsonDoc (..),
    ToJson (..),
    renderJSON,
 )
import GHC.Utils.Logger
import GHC.Utils.Misc
import GHC.Utils.Panic
import GHC.Utils.TmpFs
import System.Directory.OsPath
import System.IO
import System.IO.Error (isEOFError)
import System.OsPath
import Prelude ()

import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import GHC qualified
import GHC.SysTools qualified as SysTools
import GHC.Unit.Info qualified as GHC
import GHC.Utils.Outputable qualified as O
import System.OsString qualified as OsString

frontendPlugin :: FrontendPlugin
frontendPlugin =
    defaultFrontendPlugin
        { frontend = doMkDependHS
        }

-----------------------------------------------------------------
--
--              The main function
--
-----------------------------------------------------------------

-- | The frontend: the module graph of the sources, into the makefile
-- @-dep-makefile@ names and into the JSON file the last frontend option
-- names, if any. A frontend option @\@FILE@ is no such file: it names a
-- response file of flags for the session.
doMkDependHS :: GhcMonad m => [String] -> [(String, Maybe Phase)] -> m ()
doMkDependHS flags args = do
    let srcs = map fst args
        (held, files) = partition ((== "@") . take 1) flags
        json_path = if null files then Nothing else Just (last files)

    -- Initialisation
    dflags0 <- heldFlags (map (drop 1) held) =<< GHC.getSessionDynFlags

    -- We kludge things a bit for dependency generation. Rather than
    -- generating dependencies for each way separately, we generate
    -- them once and then duplicate them for each way's osuf/hisuf.
    -- We therefore do the initial dependency generation with an empty
    -- way and .o/.hi extensions, regardless of any flags that might
    -- be specified.
    --
    -- The mode is @ghc -M@'s. GHC runs a frontend plugin in the one-shot
    -- mode, whose finder looks for a home module's interface and never
    -- its source ('finder_lookupHomeInterfaces'), so that a module named
    -- on the command line is not found.
    let dflags1 =
            dflags0
                { ghcMode = MkDepend
                , targetWays_ = Set.empty
                , hiSuf_ = "hi"
                , objectSuf_ = "o"
                }
    GHC.setSessionDynFlags dflags1

    -- If no suffix is provided, use the default -- the empty one
    let dflags =
            if null (depSuffixes dflags1)
                then dflags1{depSuffixes = [""]}
                else dflags1

    -- Do the downsweep to find all the modules
    targets <- mapM (\s -> GHC.guessTarget s Nothing Nothing) srcs
    GHC.setTargets targets
    let excl_mods = depExcludeMods dflags
    module_graph <- GHC.depanal excl_mods True {- Allow dup roots -}
    mkDependModuleGraph json_path dflags module_graph

-- | The flags with those of the response files, which were kept off the
-- command line while the plugin was loaded. The package dbs the session
-- read by then are forgotten, so that setting the flags reads the ones
-- the files name.
heldFlags :: GhcMonad m => [FilePath] -> DynFlags -> m DynFlags
heldFlags [] dflags = return dflags
heldFlags files dflags = do
    held <- liftIO (concat <$> mapM (fmap unescapeArgs . readFile) files)
    logger <- getLogger
    (dflags', leftover, _warnings) <- GHC.parseDynamicFlags logger dflags (map noLoc held)
    unless (null leftover) $
        throwGhcException (UsageError ("not a flag, in " ++ unwords files ++ ": " ++ unwords (map unLoc leftover)))
    modifySession $ \hsc_env ->
        let unit_env = hsc_unit_env hsc_env
            forget home = home{homeUnitEnv_unit_dbs = Nothing}
         in hsc_env{hsc_unit_env = unit_env{ue_home_unit_graph = unitEnv_map forget (ue_home_unit_graph unit_env)}}
    return dflags'

mkDependModuleGraph :: GhcMonad m => Maybe FilePath -> DynFlags -> ModuleGraph -> m ()
mkDependModuleGraph json_path dflags module_graph = do
    logger <- getLogger

    hsc_env <- getSession

    -- Sort into dependency order
    -- There should be no cycles
    let sorted = GHC.topSortModuleGraph False module_graph Nothing
        excl_mods = depExcludeMods dflags

    liftIO $ do
        files <- beginMkDependHS logger (hsc_tmpfs hsc_env) json_path dflags

        -- Print out the dependencies if wanted
        debugTraceMsg logger 2 (O.text "Module dependencies" O.$$ O.ppr sorted)

        -- Process them one by one, dumping results into makefile
        -- and complaining about cycles
        root <- getCurrentDirectory

        for_ sorted $ processDeps dflags hsc_env excl_mods root (mkd_tmp_hdl files) (mkd_dep_json files)

        -- If -ddump-mod-cycles, show cycles in the module graph
        dumpModCycles logger module_graph

        -- Tidy up
        endMkDependHS logger files

-----------------------------------------------------------------
--
--              beginMkDependHs
--      Create a temporary file,
--      find the Makefile,
--      slurp through it, etc
--
-----------------------------------------------------------------

data MkDepFiles
    = MkDep
    { mkd_make_file :: OsPath -- Name of the makefile
    , mkd_make_hdl :: Maybe Handle -- Handle for the open makefile
    , mkd_dep_json :: !(Maybe (JsonOutput DepJSON))
    -- ^ The JSON output, when the last frontend option names its file
    , mkd_tmp_file :: OsPath -- Name of the temporary file
    , mkd_tmp_hdl :: Handle -- Handle of the open temporary file
    }

beginMkDependHS :: Logger -> TmpFs -> Maybe FilePath -> DynFlags -> IO MkDepFiles
beginMkDependHS logger tmpfs json_path dflags = do
    -- open a new temp file in which to stuff the dependency info
    -- as we go along.
    tmp_file <- newTempName logger tmpfs (tmpDir dflags) TFL_CurrentModule "dep" >>= encodeFS
    tmp_hdl <- decodeFS tmp_file >>= \f -> openFile f WriteMode

    -- open the makefile
    makefile <- encodeFS (depMakefile dflags)
    exists <- doesFileExist makefile
    mb_make_hdl <-
        if not exists
            then return Nothing
            else do
                makefile_hdl <- decodeFS makefile >>= \f -> openFile f ReadMode

                -- slurp through until we get the magic start string,
                -- copying the contents into dep_makefile
                let slurp = do
                        l <- hGetLine makefile_hdl
                        if l == depStartMarker
                            then return ()
                            else do hPutStrLn tmp_hdl l; slurp

                -- slurp through until we get the magic end marker,
                -- throwing away the contents
                let chuck = do
                        l <- hGetLine makefile_hdl
                        unless (l == depEndMarker) chuck

                catchIO
                    slurp
                    (\e -> if isEOFError e then return () else ioError e)
                catchIO
                    chuck
                    (\e -> if isEOFError e then return () else ioError e)

                return (Just makefile_hdl)

    dep_json_ref <- traverse (mkJsonOutput initDepJSON) json_path

    -- write the magic marker into the tmp file
    hPutStrLn tmp_hdl depStartMarker

    return
        ( MkDep
            { mkd_make_file = makefile
            , mkd_make_hdl = mb_make_hdl
            , mkd_dep_json = dep_json_ref
            , mkd_tmp_file = tmp_file
            , mkd_tmp_hdl = tmp_hdl
            }
        )

-----------------------------------------------------------------
--
--              processDeps
--
-----------------------------------------------------------------

processDeps ::
    DynFlags ->
    HscEnv ->
    [ModuleName] ->
    OsPath ->
    Handle -> -- Write dependencies to here
    Maybe (JsonOutput DepJSON) ->
    SCC ModuleGraphNode ->
    IO ()
-- Write suitable dependencies to handle
-- Always:
--                      this.o : this.hs
--
-- If the dependency is on something other than a .hi file:
--                      this.o this.p_o ... : dep
-- otherwise
--                      this.o ...   : dep.hi
--                      this.p_o ... : dep.p_hi
--                      ...
-- (where .o is $osuf, and the other suffixes come from
-- the cmdline -s options).
--
-- For {-# SOURCE #-} imports the "hi" will be "hi-boot".

processDeps _dflags _ _ _ _ _ (CyclicSCC nodes) =
    -- There shouldn't be any cycles; report them
    throwOneError
        $ cyclicModuleErr nodes
processDeps _dflags _ _ _ _ _ (AcyclicSCC (InstantiationNode _uid node)) =
    -- There shouldn't be any backpack instantiations; report them as well
    throwOneError
        $ mkPlainErrorMsgEnvelope noSrcSpan
        $ GhcDriverMessage
        $ DriverInstantiationNodeInDependencyGeneration node
processDeps _dflags_ _ _ _ _ _ (AcyclicSCC (LinkNode{})) =
    return ()
processDeps dflags hsc_env excl_mods root hdl m_dep_json (AcyclicSCC (ModuleNode _ node)) = do
    pp <- preprocessor
    deps <-
        fmap concat
            $ sequence
            $ [cpp_deps | depIncludeCppDeps dflags]
            ++ [ import_deps IsBoot (ms_srcimps node)
               , import_deps NotBoot (ms_imps node)
               ]
    updateJson m_dep_json (updateDepJSON pp dep_node deps)
    writeDependencies include_pkg_deps root hdl extra_suffixes dep_node deps
  where
    extra_suffixes = map unsafeEncodeUtf (depSuffixes dflags)
    include_pkg_deps = depIncludePkgDeps dflags
    src_file = msHsFileOsPath node

    popts = initParserOpts (ms_hspp_opts node)
    mopts = map unLoc $ snd $ getOptions popts (fromJust $ ms_hspp_buf node) (ms_hspp_file node)

    dep_node =
        DepNode
            { dn_mod = ms_mod node
            , dn_src = src_file
            , dn_obj = msObjFileOsPath node
            , dn_hi = msHiFileOsPath node
            , dn_boot = isBootSummary node
            , dn_options = Set.fromList mopts
            , dn_splices = isTemplateHaskellOrQQNonBoot node
            }

    preprocessor
        | Just src <- ml_hs_file_ospath (ms_location node) =
            runPipeline (hsc_hooks hsc_env) $ do
                let (_, suffix) = splitExtension src
                    src' = unsafeDecodeUtf src
                    suffix' = unsafeDecodeUtf suffix
                    lit
                        | Unlit _ <- startPhase suffix' = True
                        | otherwise = False
                    pipe_env = mkPipeEnv StopPreprocess src' Nothing NoOutputFile
                unlit_fn <- if lit then use (T_Unlit pipe_env hsc_env src') else pure src'
                (dflags1, _, _) <- use (T_FileArgs hsc_env unlit_fn)
                let pp = pgm_F dflags1
                pure (if null pp then global_preprocessor else Just pp)
        | otherwise =
            pure global_preprocessor

    global_preprocessor
        | let pp = pgm_F dflags
        , not (null pp) =
            Just pp
        | otherwise =
            Nothing

    -- Emit a dependency for each CPP import
    -- CPP deps are discovered in the module parsing phase by parsing
    -- comment lines left by the preprocessor.
    -- Note that GHC.parseModule may throw an exception if the module
    -- fails to parse, which may not be desirable (see #16616).
    cpp_deps = do
        session <- Session <$> newIORef hsc_env
        parsedMod <- reflectGhc (GHC.parseModule node) session
        traverse (fmap DepCpp . encodeFS) (GHC.pm_extra_src_files parsedMod)

    -- Emit a dependency for each import
    import_deps is_boot idecls =
        sequence
            [ findDependency hsc_env loc mb_pkg mn is_boot
            | (mb_pkg, L loc mn) <- idecls
            , mn `notElem` excl_mods
            ]

findDependency ::
    HscEnv ->
    SrcSpan ->
    PkgQual -> -- package qualifier, if any
    ModuleName -> -- Imported module
    IsBootInterface -> -- Source import
    IO Dep
findDependency hsc_env srcloc pkg imp dep_boot = do
    -- Find the module; this will be fast because
    -- we've done it once during downsweep
    findImportedModule hsc_env imp pkg >>= \case
        Found loc dep_mod ->
            pure
                DepHi
                    { dep_mod
                    , dep_path = ml_hi_file_ospath loc
                    , dep_unit = lookupUnitId (hsc_units hsc_env) (moduleUnitId dep_mod)
                    , dep_local
                    , dep_boot
                    }
          where
            dep_local = isJust (ml_hs_file loc)
        failure ->
            throwOneError
                $ mkPlainErrorMsgEnvelope srcloc
                $ GhcDriverMessage
                $ DriverInterfaceError
                $ Can'tFindInterface (cannotFindModule hsc_env imp failure)
                $ LookingForModule imp dep_boot

writeDependencies ::
    Bool ->
    OsPath ->
    Handle ->
    [OsString] ->
    DepNode ->
    [Dep] ->
    IO ()
writeDependencies include_pkgs root hdl suffixes node deps =
    traverse_ write tasks
  where
    tasks = source_dep : boot_dep ++ concatMap import_dep deps

    -- Emit std dependency of the object(s) on the source file
    -- Something like       A.o : A.hs
    source_dep = (obj_files, dn_src)

    -- add dependency between objects and their corresponding .hi-boot
    -- files if the module has a corresponding .hs-boot file (#14482)
    boot_dep
        | IsBoot <- dn_boot =
            [([obj], hi) | (obj, hi) <- zip (suffixed (removeBootSuffix dn_obj)) (suffixed dn_hi)]
        | otherwise =
            []

    -- Add one dependency for each suffix;
    -- e.g.         A.o   : B.hi
    --              A.x_o : B.x_hi
    import_dep = \case
        DepHi{dep_path, dep_boot, dep_unit}
            | isNothing dep_unit || include_pkgs
            , let path = addBootSuffix_maybe dep_boot dep_path ->
                [([obj], hi) | (obj, hi) <- zip obj_files (suffixed path)]
            | otherwise ->
                []
        DepCpp{dep_path_cpp} -> [(obj_files, dep_path_cpp)]

    write (from, to) = writeDependency root hdl from to

    obj_files = suffixed dn_obj

    suffixed f = insertSuffixes_ospath f suffixes

    DepNode{dn_src, dn_obj, dn_hi, dn_boot} = node

-----------------------------
writeDependency :: OsPath -> Handle -> [OsPath] -> OsPath -> IO ()
-- (writeDependency r h [t1,t2] dep) writes to handle h the dependency
--      t1 t2 : dep
writeDependency root hdl targets dep = do
    a <- traverse (decodeFS . normalise) targets
    b <- decodeFS (normalise (makeRelative root dep))
    hPutStrLn hdl $ unwords (map forOutput a) ++ " : " ++ forOutput b
  where
    forOutput = escapeSpaces . reslash Forwards

-----------------------------
insertSuffixes_ospath ::
    OsPath -> -- Original filename;   e.g. "foo.o"
    [OsString] -> -- Suffix prefixes      e.g. ["x_", "y_"]
    [OsPath] -- Zapped filenames     e.g. ["foo.x_o", "foo.y_o"]
    -- Note that the extra bit gets inserted *before* the old suffix
    -- We assume the old suffix contains no dots, so we know where to
    -- split it
insertSuffixes_ospath file_name extras =
    [basename <.> (extra <> suffix) | extra <- extras]
  where
    (basename, suffix) = case splitExtension file_name of
        -- Drop the "." from the extension
        (b, s) -> (b, OsString.drop 1 s)

-----------------------------------------------------------------
--
--              endMkDependHs
--      Complete the makefile, close the tmp file etc
--
-----------------------------------------------------------------

endMkDependHS :: Logger -> MkDepFiles -> IO ()
endMkDependHS
    logger
    ( MkDep
            { mkd_make_file = makefile
            , mkd_make_hdl = makefile_hdl
            , mkd_dep_json
            , mkd_tmp_file = tmp_file
            , mkd_tmp_hdl = tmp_hdl
            }
        ) =
        do
            -- write the magic marker into the tmp file
            hPutStrLn tmp_hdl depEndMarker

            case makefile_hdl of
                Nothing -> return ()
                Just hdl -> do
                    -- slurp the rest of the original makefile and copy it into the output
                    SysTools.copyHandle hdl tmp_hdl
                    hClose hdl

            hClose tmp_hdl -- make sure it's flushed

            -- Create a backup of the original makefile
            when (isJust makefile_hdl) $ do
                showPass logger ("Backing up " <> show makefile)
                copyFile makefile (makefile <.> unsafeEncodeUtf "bak")

            -- Copy the new makefile in place
            showPass logger "Installing new makefile"
            copyFile tmp_file makefile

            -- Write the JSON, if a frontend option named its file.
            writeJsonOutput mkd_dep_json

-----------------------------------------------------------------
--              Module cycles
-----------------------------------------------------------------

dumpModCycles :: Logger -> ModuleGraph -> IO ()
dumpModCycles logger module_graph
    | not (logHasDumpFlag logger Opt_D_dump_mod_cycles) =
        return ()
    | null cycles =
        putMsg logger (O.text "No module cycles")
    | otherwise =
        putMsg logger (O.hang (O.text "Module cycles found:") 2 pp_cycles)
  where
    topoSort = GHC.topSortModuleGraph True module_graph Nothing

    cycles :: [[ModuleGraphNode]]
    cycles =
        [c | CyclicSCC c <- topoSort]

    pp_cycles =
        O.vcat
            [ (O.text "---------- Cycle" O.<+> O.int n O.<+> O.text "----------")
                O.$$ pprCycle c
                O.$$ O.blankLine
            | (n, c) <- [1 ..] `zip` cycles
            ]

pprCycle :: [ModuleGraphNode] -> O.SDoc
-- Print a cycle, but show only the imports within the cycle
pprCycle summaries = pp_group (CyclicSCC summaries)
  where
    cycle_mods :: [ModuleName] -- The modules in this cycle
    cycle_mods = [(moduleName . ms_mod) ms | ModuleNode _ ms <- summaries]

    pp_group :: SCC ModuleGraphNode -> O.SDoc
    pp_group (AcyclicSCC (ModuleNode _ ms)) = pp_ms ms
    pp_group (AcyclicSCC _) = O.empty
    pp_group (CyclicSCC mss) =
        assert (not (null boot_only))
            $
            -- The boot-only list must be non-empty, else there would
            -- be an infinite chain of non-boot imports, and we've
            -- already checked for that in processModDeps
            pp_ms loop_breaker
            O.$$ O.vcat (map pp_group groups)
      where
        (boot_only, others) = partition is_boot_only mss
        is_boot_only (ModuleNode _ ms) = not (any (in_group . snd) (ms_imps ms))
        is_boot_only _ = False
        in_group (L _ m) = m `elem` group_mods
        group_mods = [moduleName (ms_mod ms) | ModuleNode _ ms <- mss]

        loop_breaker = head ([ms | ModuleNode _ ms <- boot_only])
        all_others = tail boot_only ++ others
        groups =
            GHC.topSortModuleGraph True (mkModuleGraph all_others) Nothing

    pp_ms summary =
        O.text mod_str
            O.<> O.text (replicate (20 - length mod_str) ' ')
            O.<+> ( pp_imps O.empty (map snd (ms_imps summary))
                        O.$$ pp_imps (O.text "{-# SOURCE #-}") (map snd (ms_srcimps summary))
                  )
      where
        mod_str = moduleNameString (moduleName (ms_mod summary))

    pp_imps :: O.SDoc -> [Located ModuleName] -> O.SDoc
    pp_imps _ [] = O.empty
    pp_imps what lms =
        case [m | L _ m <- lms, m `elem` cycle_mods] of
            [] -> O.empty
            ms ->
                what
                    O.<+> O.text "imports"
                    O.<+> O.pprWithCommas O.ppr ms

-----------------------------------------------------------------
--
--              Flags
--
-----------------------------------------------------------------

depStartMarker, depEndMarker :: String
depStartMarker = "# DO NOT DELETE: Beginning of Haskell dependencies"
depEndMarker = "# DO NOT DELETE: End of Haskell dependencies"


newtype PackageId = PackageIdX GHC.PackageId
    deriving newtype Eq

{-# COMPLETE PackageId #-}
pattern PackageId :: FastString -> PackageId
pattern PackageId pkg = PackageIdX (GHC.PackageId pkg)

unitPackageId :: GenericUnitInfo GHC.PackageId srcpkgname uid modulename mod -> PackageId
unitPackageId = PackageIdX . GHC.unitPackageId

instance Ord PackageId where
    compare :: PackageId -> PackageId -> Ordering
    compare (PackageId a) (PackageId b) = lexicalCompareFS a b

--------------------------------------------------------------------------------
-- Output helpers
--------------------------------------------------------------------------------

writeJSONFile :: ToJson a => a -> FilePath -> IO ()
writeJSONFile doc p = do
    withAtomicRename p $
        \tmp -> writeFile tmp $ O.showSDocUnsafe $ renderJSON $ json doc

--------------------------------------------------------------------------------
-- Output interface for json dumps
--------------------------------------------------------------------------------

-- | The JSON output: the file the last frontend option names, and what is
-- written to it.
data JsonOutput a
    = JsonOutput
    { json_ref :: IORef a
    -- ^ What is written, built up by @processDeps@.
    , json_path :: FilePath
    -- ^ The file the frontend option names.
    }

-- | Allocate an 'IORef' with the given function, for the output to this
-- file.
mkJsonOutput ::
    IO (IORef a) ->
    FilePath ->
    IO (JsonOutput a)
mkJsonOutput mk_ref json_path = do
    json_ref <- mk_ref
    pure JsonOutput{json_ref, json_path}

-- | Update the dump data in 'json_ref' if the output target is present.
updateJson :: Maybe (JsonOutput a) -> (a -> a) -> IO ()
updateJson out f = traverse_ (\JsonOutput{json_ref} -> modifyIORef' json_ref f) out

-- | Write the JSON to its file, if there is an output.
writeJsonOutput ::
    ToJson a =>
    Maybe (JsonOutput a) ->
    IO ()
writeJsonOutput =
    traverse_ $ \JsonOutput{json_ref, json_path} -> do
        payload <- readIORef json_ref
        writeJSONFile payload json_path

--------------------------------------------------------------------------------
-- Types abstracting over json and Makefile
--------------------------------------------------------------------------------

data DepNode
    = DepNode
    { dn_mod :: Module
    , dn_src :: OsPath
    , dn_obj :: OsPath
    , dn_hi :: OsPath
    , dn_boot :: IsBootInterface
    , dn_options :: Set.Set String
    , dn_splices :: Bool
    -- ^ Whether @TemplateHaskell@ or @QuasiQuotes@ is on for the module,
    -- by the command line or by its own pragmas, so that it may run
    -- splices: GHC's own test for a module whose compile needs code. An
    -- @.hs-boot@ file runs none.
    }

data Dep
    = DepHi
        { dep_mod :: Module
        , dep_path :: OsPath
        , dep_unit :: Maybe UnitInfo
        , dep_local :: Bool
        , dep_boot :: IsBootInterface
        }
    | DepCpp
        { dep_path_cpp :: OsPath
        }

--------------------------------------------------------------------------------
-- Payload for -dep-json
--------------------------------------------------------------------------------

-- | The modules a module imports from other units, by unit, each with
-- the interface GHC's finder reads it from. The session has no way, so
-- the interface is the plain one, @.hi@, as in the makefile: a compile
-- in another way reads the file with its way's suffix (@dyn_hi@,
-- @p_hi@), which @-dep-suffix@ gives the makefile's rules. The finder
-- takes the path from the unit's record without looking for the file,
-- which need not exist yet (DESIGN.md, section 8).
newtype PackageDeps
    = PackageDeps (Map.Map (String, UnitId, PackageId) (Map.Map ModuleName OsPath))
    deriving newtype Monoid

instance Semigroup PackageDeps where
    PackageDeps l <> PackageDeps r = PackageDeps (Map.unionWith (<>) l r)

data Deps
    = Deps
    { sources :: Set.Set OsPath
    , modules :: (Set.Set ModuleName, Set.Set ModuleName)
    , packages :: PackageDeps
    , cpp :: Set.Set OsPath
    , options :: Set.Set String
    , preprocessor :: Maybe FilePath
    , splices :: Any
    }
    deriving stock Generic
    deriving (Monoid, Semigroup) via (Generically Deps)

data ModuleDeps
    = ModuleDeps
    { source :: Deps
    , boot :: Maybe Deps
    }
    deriving stock Generic
    deriving (Monoid, Semigroup) via (Generically ModuleDeps)

newtype DepJSON = DepJSON (Map.Map ModuleName ModuleDeps)

instance ToJson DepJSON where
    json (DepJSON m) =
        JSObject
            [ (moduleNameString target, module_deps md)
            | (target, md) <- Map.toList m
            ]
      where
        module_deps ModuleDeps{source, boot} =
            JSObject (("boot", maybe JSNull (JSObject . deps) boot) : deps source)

        deps Deps{packages = PackageDeps packages, ..} =
            [ ("sources", array sources (unsafeDecodeUtf . normalise))
            , ("modules", array (fst modules) moduleNameString)
            , ("modules-boot", array (snd modules) moduleNameString)
            ,
                ( "packages"
                , JSArray
                    [ package name unit_id package_id mods
                    | ((name, unit_id, package_id), mods) <- Map.toList packages
                    ]
                )
            , ("cpp", array cpp (unsafeDecodeUtf . normalise))
            , ("options", array options id)
            , ("preprocessor", maybe JSNull JSString preprocessor)
            , ("splices", JSBool (getAny splices))
            ]

        package name unit_id (PackageId package_id) mods =
            JSObject
                [ ("id", JSString (unitIdString unit_id))
                , ("name", JSString name)
                , ("package-id", JSString (unpackFS package_id))
                ,
                    ( "modules"
                    , JSArray
                        [ JSObject
                            [ ("name", JSString (moduleNameString name'))
                            , ("interface", JSString (unsafeDecodeUtf (normalise interface)))
                            ]
                        | (name', interface) <- Map.toList mods
                        ]
                    )
                ]

        array values render = JSArray (fmap (JSString . render) (Set.toList values))

initDepJSON :: IO (IORef DepJSON)
initDepJSON = newIORef $ DepJSON Map.empty

insertDepJSON :: ModuleName -> IsBootInterface -> Deps -> DepJSON -> DepJSON
insertDepJSON target is_boot dep (DepJSON m0) =
    DepJSON $ Map.insertWith (<>) target new m0
  where
    new
        | IsBoot <- is_boot = mempty{boot = Just dep}
        | otherwise = mempty{source = dep}

updateDepJSON :: Maybe FilePath -> DepNode -> [Dep] -> DepJSON -> DepJSON
updateDepJSON preprocessor DepNode{..} deps =
    insertDepJSON (moduleName dn_mod) dn_boot payload
  where
    payload = node_data <> foldMap dep deps

    node_data =
        mempty
            { sources = Set.singleton dn_src
            , preprocessor
            , options = dn_options
            , splices = Any dn_splices
            }

    -- A module of another unit is named whatever @-include-pkg-deps@
    -- says: the flag decides what the makefile names, and a build that
    -- keeps the interfaces of other units out of the makefile still
    -- reads them here.
    dep = \case
        DepHi{dep_mod, dep_path, dep_local, dep_unit, dep_boot}
            | dep_local
            , let set = Set.singleton (moduleName dep_mod)
                  value
                    | IsBoot <- dep_boot = (Set.empty, set)
                    | otherwise = (set, Set.empty) ->
                mempty{modules = value}
            | Just unit <- dep_unit
            , let PackageName nameFS = GHC.unitPackageName unit
                  name = unpackFS nameFS
                  withLibName (PackageName c) = name ++ ":" ++ unpackFS c
                  lname = maybe name withLibName (GHC.unitComponentName unit)
                  key = (lname, GHC.unitId unit, unitPackageId unit)
                  interface = addBootSuffix_maybe dep_boot dep_path ->
                mempty{packages = PackageDeps (Map.singleton key (Map.singleton (moduleName dep_mod) interface))}
            | otherwise ->
                mempty
        DepCpp{dep_path_cpp} ->
            mempty{cpp = Set.singleton dep_path_cpp}
