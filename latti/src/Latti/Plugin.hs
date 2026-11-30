{-# LANGUAGE TemplateHaskell #-}

-- | The dependency plugin (DESIGN.md §10): its source, which
-- the @latti@ executable carries, and what a build calls it by. The
-- plugin is not a module of latti: a build compiles it against the
-- project's GHC, as a package of its own ("Latti.Export"), and runs it as
-- the frontend of each workspace component's discovery edge
-- ("Latti.Analysis.Component").
--
-- The source is @helpers/Latti/Plugin/MakeDeps.hs@ in this package,
-- read when this module is compiled. It depends on the compiler's boot
-- packages only, so nothing resolves it and the lock does not name it.
module Latti.Plugin (
    pluginSource,
    pluginModule,
    pluginPackage,
    pluginDependencies,
    pluginSupported,
    pluginRunsOn,
) where

import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.Lazy.Char8 as LBS8
import qualified Data.Map as Map
import Distribution.Package (PackageName, mkPackageName)
import Distribution.Simple.Compiler (Compiler (..), CompilerFlavor (GHC), compilerFlavor, compilerVersion)
import Distribution.Version (Version, mkVersion)
import Language.Haskell.TH.Syntax (addDependentFile, lift, runIO)

-- | The plugin's source. The file is ASCII, so its bytes are its
-- characters whatever the locale of the compile.
pluginSource :: LBS.ByteString
pluginSource =
    LBS8.pack
        $( do
            let file = "helpers/Latti/Plugin/MakeDeps.hs"
            addDependentFile file
            source <- runIO (BS.readFile file)
            lift (BS8.unpack source)
         )

-- | The plugin's module, which @--frontend@ names.
pluginModule :: String
pluginModule = "Latti.Plugin.MakeDeps"

-- | The package the build registers the plugin as, which
-- @-plugin-package@ names. It is also the unit id: the plugin is never a
-- dependency of a unit, so nothing needs its id to be unique.
pluginPackage :: String
pluginPackage = "latti-make-deps"

-- | The packages the plugin imports, all of them boot packages and
-- direct dependencies of @ghc@, whose ids the build takes from the
-- installed @ghc@'s record.
pluginDependencies :: [PackageName]
pluginDependencies = map mkPackageName ["base", "containers", "directory", "filepath", "os-string", "ghc"]

-- | Whether a build uses the plugin with this compiler, rather than
-- @ghc -M@: a GHC the plugin runs on.
pluginSupported :: Compiler -> Bool
pluginSupported comp = compilerFlavor comp == GHC && pluginRunsOn (compilerVersion comp) (compilerProperties comp)

-- | Whether the plugin runs on a GHC of this version, with what its
-- @--info@ says: the GHC API it is written against, GHC 9.12, and a
-- compiler that loads plugins as shared libraries. A static GHC, the
-- usual one on Windows, would need the plugin built static, which is
-- untested (latti/README.md).
pluginRunsOn :: Version -> Map.Map String String -> Bool
pluginRunsOn version properties =
    version >= mkVersion [9, 12]
        && version < mkVersion [9, 13]
        && Map.lookup "GHC Dynamic" properties == Just "YES"
