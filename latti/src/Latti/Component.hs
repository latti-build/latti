-- | How latti spells a component to a person: the target syntax of
-- "Latti.Targets", used also wherever a message names a component.
module Latti.Component (
    renderComponent,
) where

import Distribution.Package (PackageName)
import Distribution.Pretty (prettyShow)
import Distribution.Types.ComponentName (ComponentName (..))
import Distribution.Types.LibraryName (LibraryName (..))

-- | The canonical spelling of a component: @PKG:lib@ for the main library,
-- @PKG:KIND:NAME@ for everything else.
renderComponent :: PackageName -> ComponentName -> String
renderComponent pn c = prettyShow pn ++ ":" ++ suffix
  where
    suffix = case c of
        CLibName LMainLibName -> "lib"
        CLibName (LSubLibName n) -> "lib:" ++ prettyShow n
        CFLibName n -> "flib:" ++ prettyShow n
        CExeName n -> "exe:" ++ prettyShow n
        CTestName n -> "test:" ++ prettyShow n
        CBenchName n -> "bench:" ++ prettyShow n
