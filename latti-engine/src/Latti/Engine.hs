-- | The build engine (DESIGN.md §11): a suspending scheduler and a
-- constructive-trace rebuilder over a first-order action graph (§8). The
-- engine knows nothing of Haskell, GHC or Cabal; the actions and how to
-- run them come from the caller through 'Rules'.
--
-- The modules, one step each:
--
-- * "Latti.Engine.Path": the engine's path, compact and quick to compare.
-- * "Latti.Engine.Rules": what the engine asks of an action, and the graph.
-- * "Latti.Engine.Digest": values hash; files on disk, with a cache.
-- * "Latti.Engine.Trace": the traces and the database kept between runs.
-- * "Latti.Engine.Rebuilder": does this action have to run?
-- * "Latti.Engine.Scheduler": bringing the targets up to date; the dry run.
module Latti.Engine (
    module Latti.Engine.Path,
    module Latti.Engine.Rules,
    module Latti.Engine.Digest,
    module Latti.Engine.Trace,
    module Latti.Engine.Rebuilder,
    module Latti.Engine.Scheduler,
) where

import Latti.Engine.Digest
import Latti.Engine.Path
import Latti.Engine.Rebuilder
import Latti.Engine.Rules
import Latti.Engine.Scheduler
import Latti.Engine.Trace
