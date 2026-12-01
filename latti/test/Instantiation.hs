-- | Tests for "Latti.Instantiation": the instances a set of units
-- reaches, over components given by what their instances need.
--
-- The properties: an instance needs the instances its dependencies
-- become under its instantiation, through a hole passed on to another
-- component's; an instance reached twice is one; a definite unit is no
-- instance; a component nothing says anything about needs nothing; and a
-- requirement left unfilled is reported.
module Main (main) where

import Control.Monad (unless)
import qualified Data.Map as Map
import Distribution.Backpack
import Distribution.ModuleName (ModuleName, fromString)
import Distribution.Package
import Latti.Instantiation
import System.Exit (exitFailure)

main :: IO ()
main = do
    let results = map snd cases
        failed = [label | (label, False) <- cases]
    mapM_ (putStrLn . ("FAIL: " ++)) failed
    unless (null failed) $ do
        putStrLn (show (length failed) ++ " of " ++ show (length results) ++ " cases failed")
        exitFailure
    putStrLn (show (length results) ++ " cases passed")

mn :: String -> ModuleName
mn = fromString

cid :: String -> ComponentId
cid = mkComponentId

-- | A module of an installed, definite unit.
installed :: String -> String -> Module
installed u m = Module (unsafeMkDefUnitId (mkUnitId u)) (mn m)

open :: Module -> OpenModule
open (Module u m) = OpenModule (DefiniteUnitId u) m

unit :: String -> [(String, OpenModule)] -> OpenUnitId
unit c holes = IndefFullUnitId (cid c) (Map.fromList [(mn h, m) | (h, m) <- holes])

-- | @g@ includes @f@ with its hole @H@ filled by @containers@'s
-- @Data.Map@; @f@ includes @h@ with @h@'s hole @K@ filled by @f@'s
-- hole @H@; @h@ includes nothing.
needs :: ComponentId -> [OpenUnitId]
needs c
    | c == cid "g" = [unit "f" [("H", open dataMap)], unit "f" [("H", open dataMap)]]
    | c == cid "f" = [unit "h" [("K", OpenModuleVar (mn "H"))], DefiniteUnitId (unsafeMkDefUnitId (mkUnitId "base"))]
    | c == cid "bad" = [unit "h" [("K", OpenModuleVar (mn "Missing"))]]
    | otherwise = []

dataMap :: Module
dataMap = installed "containers" "Data.Map"

instanceOf :: String -> [(String, Module)] -> (UnitId, Instance)
instanceOf c with = (unDefUnitId (instanceUnitId i), i)
  where
    i = Instance (cid c) (Map.fromList [(mn h, m) | (h, m) <- with])

cases :: [(String, Bool)]
cases =
    [
        ( "an instance needs the instances of its dependencies, through a hole passed on"
        , instances needs [unit "g" []]
            == Right
                ( Map.fromList
                    [ instanceOf "g" []
                    , instanceOf "f" [("H", dataMap)]
                    , instanceOf "h" [("K", dataMap)]
                    ]
                )
        )
    ,
        ( "an instance's unit id is the component's id and a hash of what fills its holes"
        , unDefUnitId (instanceUnitId (Instance (cid "g") Map.empty)) == mkUnitId "g"
            && unDefUnitId (instanceUnitId (Instance (cid "f") (Map.singleton (mn "H") dataMap))) /= mkUnitId "f"
        )
    ,
        ( "a definite unit is no instance"
        , instances needs [DefiniteUnitId (unsafeMkDefUnitId (mkUnitId "base"))] == Right Map.empty
        )
    ,
        ( "a component nothing is known of needs nothing"
        , instances needs [unit "x" []] == Right (Map.fromList [instanceOf "x" []])
        )
    ,
        ( "a requirement left unfilled is reported"
        , instances needs [unit "bad" []] == Left (Unfilled (mn "Missing"))
        )
    ,
        ( "substitution fills a hole and leaves a definite unit as it is"
        , substUnitId (Map.singleton (mn "H") dataMap) (unit "f" [("H", OpenModuleVar (mn "H"))])
            == Right (instanceUnitId (Instance (cid "f") (Map.singleton (mn "H") dataMap)))
            && substModule Map.empty (open dataMap) == Right dataMap
        )
    ]
