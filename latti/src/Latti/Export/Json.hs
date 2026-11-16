{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE RecordWildCards #-}

-- | The action graph as JSON (DESIGN.md §13): @plan.json@, the plan as
-- the prototype writes it, with each unit's edges, the fetch and unpack
-- edges of the packages taken from a repository, and the edges of the
-- helpers the build compiles (the dependency plugin). Paths are
-- absolute, programs are where latti found them: this is the plan on
-- this machine, for a tool or a person to read, not a build to run
-- elsewhere.
module Latti.Export.Json (
    encodeGraph,
) where

import Latti.Analysis (unitSteps)
import Latti.ConcretePlan
import Latti.Cmd (renderArg)
import Latti.Export
import Latti.Invocation (EnvValue (..))

import Distribution.Client.ProjectPlanOutput (encodePlanAsJson)
import Distribution.Client.ProjectPlanning.Types (ElaboratedSharedConfig)
import qualified Distribution.Client.Utils.Json as J
import Distribution.Package (UnitId, installedUnitId)
import Distribution.Simple.Utils (fromUTF8LBS)

import Data.Map (Map)
import qualified Data.Map as Map

-- | The plan, each unit with its record's steps and its edges.
encodeGraph :: ElaboratedSharedConfig -> ConcreteInstallPlan -> Graph FilePath -> J.Value
encodeGraph shared plan Graph{graphRoot, graphSources, graphHelpers, graphUnits} =
    case encodePlanAsJson shared plan unitFields of
        J.Object fields ->
            J.object $
                fields
                    ++ [ "root" J..= J.String graphRoot
                       , "sources" J..= map edgeToJ graphSources
                       , "helpers" J..= map edgeToJ graphHelpers
                       ]
        other -> other
  where
    byUnit :: Map UnitId (UnitGraph FilePath)
    byUnit = Map.fromList [(installedUnitId (unitGraphUnit g), g) | g <- graphUnits]

    unitFields :: ConcreteUnit -> [J.Pair]
    unitFields unit = case Map.lookup (installedUnitId unit) byUnit of
        Nothing -> []
        Just UnitGraph{unitGraphBuild, unitGraphEdges, unitGraphOutputs, unitGraphTests} ->
            [ "steps" J..= map J.String (unitSteps unitGraphBuild)
            , "edges" J..= map edgeToJ unitGraphEdges
            , "outputs" J..= map J.String unitGraphOutputs
            , "tests" J..= map J.String unitGraphTests
            ]

edgeToJ :: Edge FilePath -> J.Value
edgeToJ Edge{..} =
    J.object $
        [ "rule" J..= J.String edgeRule
        , "description" J..= J.String edgeDescription
        , "outputs" J..= map J.String edgeOutputs
        , "implicit-outputs" J..= map J.String edgeImplicitOutputs
        , "inputs" J..= map J.String edgeInputs
        , "implicit-inputs" J..= map J.String edgeImplicitInputs
        , "order-only" J..= map J.String edgeOrderOnly
        , "commands" J..= map commandToJ edgeCommands
        ]
            ++ ["pool" J..= J.String (case pool of ConsolePool -> "console"; FetchPool -> "fetch") | Just pool <- [edgePool]]
            ++ ["dyndep" J..= J.String file | Just file <- [edgeDyndep]]
            ++ ["discovered" J..= map discoveredToJ edgeDiscovered | not (null edgeDiscovered)]
            ++ ["reads-source-tree" J..= True | edgeReadsSourceTree]

discoveredToJ :: Discovered FilePath -> J.Value
discoveredToJ d = case d of
    Depfile file dir -> J.object ["depfile" J..= J.String file, "directory" J..= J.String dir]
    InterfaceDumps{..} ->
        J.object
            [ "interface-dumps" J..= J.String dumpsDirectory
            , "makefile" J..= J.String dumpsMakefile
            , "directory" J..= J.String dumpsRunDirectory
            ]

commandToJ :: Command FilePath -> J.Value
commandToJ c = case c of
    Exec Run{..} ->
        J.object
            [ "run"
                J..= J.object
                    [ "directory" J..= J.String runDirectory
                    , "program" J..= case runProgram of
                        Tool name path -> J.object ["tool" J..= J.String name, "path" J..= J.String path]
                        Path path -> J.object ["path" J..= J.String path]
                    , "arguments" J..= map (J.String . renderArg id) runArguments
                    , "response-file" J..= fmap (map (J.String . renderArg id)) runResponseFile
                    , "environment" J..= J.object [name J..= envToJ value | (name, value) <- runEnvironment]
                    ]
            ]
    Write path contents -> J.object ["write" J..= J.String path, "contents" J..= J.String (fromUTF8LBS contents)]
    Copy from to -> J.object ["copy" J..= J.String from, "to" J..= J.String to]
    CopyTree from to -> J.object ["copy-tree" J..= J.String from, "to" J..= J.String to]
    Move from to -> J.object ["move" J..= J.String from, "to" J..= J.String to]
    RemoveFile path -> J.object ["remove" J..= J.String path]
    RemoveTree path -> J.object ["remove-tree" J..= J.String path]
    Touch path -> J.object ["touch" J..= J.String path]
    Stamp path -> J.object ["stamp" J..= J.String path]
    ResponseFile{..} ->
        J.object
            [ "response-file" J..= J.String responseFileTo
            , "directory" J..= J.String responseFileDirectory
            , "arguments" J..= map (J.String . renderArg id) responseFileArguments
            ]
    Fetch{..} -> J.object ["fetch" J..= J.String fetchUrl, "sha256" J..= fmap J.String fetchSha256, "to" J..= J.String fetchTo]
    Unpack{..} -> J.object ["unpack" J..= J.String unpackTarball, "into" J..= J.String unpackInto, "exclude" J..= fmap J.String unpackExclude]
    MakefileDyndep{..} ->
        J.object
            [ "dyndep-from-makefile" J..= J.String dyndepMakefile
            , "directory" J..= J.String dyndepDirectory
            , "targets" J..= map J.String dyndepTargets
            , "to" J..= J.String dyndepTo
            , "depfile" J..= J.String dyndepDepfile
            ]
  where
    envToJ value = case value of
        EnvSet v -> J.object ["set" J..= J.String v]
        EnvPrependPath dirs -> J.object ["prepend-path" J..= map J.String dirs]
        EnvAppendWords ws -> J.object ["append-words" J..= J.String ws]
