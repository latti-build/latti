{-# LANGUAGE NamedFieldPuns #-}

-- | The live area at the bottom of the terminal during a build
-- (@DESIGN.md@ §13, "Terminal output").
--
-- While a build runs on a terminal, the console owns the bottom of
-- stderr: one window per running edge, its title and the last lines its
-- process wrote to stdout, which for GHC is its progress. Everything else
-- that is said, latti's messages and a workspace unit's diagnostics, is
-- printed above the area with 'printAbove' and stays. A window is erased
-- when its edge ends, and the whole area when the build does, so nothing
-- of it is left on screen.
--
-- Lines of the area are cropped to the terminal's width, never wrapped:
-- redrawing moves the cursor up by the number of lines drawn, which a
-- wrapped line would break. The area is redrawn at most five times a
-- second, by a thread of its own, and at once after a print.
module Latti.Console (
    Console,
    withConsole,
    printAbove,
    consoleEnv,

    -- * Windows
    Window,
    openWindow,
    windowLine,
    closeWindow,

    -- * Handing the terminal over
    suspended,
) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (withAsync)
import Control.Concurrent.MVar
import Control.Exception (finally, mask_)
import Control.Monad (forever, unless, when)
import Data.Foldable (toList)
import qualified Data.Map.Strict as Map
import Data.Sequence (Seq, (|>))
import qualified Data.Sequence as Seq
import qualified Data.Text as T
import Data.Time.Clock (UTCTime, diffUTCTime, getCurrentTime)
import Lipstick (RenderEnv, bold, faint, fromAnsi, maxWidth, render, toAnsiLines)
import qualified Lipstick
import qualified System.Console.Terminal.Size as Size
import System.IO (Handle, hFlush, hPutStr)

data Console = Console
    { conHandle :: Handle
    , conEnv :: RenderEnv
    , conState :: MVar State
    }

data State = State
    { stWindows :: Map.Map Int Win
    , stNext :: Int
    , stDrawn :: Int
    -- ^ How many lines of the area are on screen, below the cursor's line.
    , stDirty :: Bool
    , stSuspended :: Bool
    }

data Win = Win
    { winTitle :: String
    , winStart :: UTCTime
    , winTail :: Seq String
    }

-- | A running edge's window.
data Window = Window Console Int

-- | How many of a window's last lines it shows, with room for them.
tailLines :: Int
tailLines = 3

-- | Run the body with a console on the handle, which must be a terminal,
-- rendered for the environment. The area is erased when the body ends,
-- however it ends.
withConsole :: Handle -> RenderEnv -> (Console -> IO a) -> IO a
withConsole h env body = do
    state <- newMVar State{stWindows = Map.empty, stNext = 0, stDrawn = 0, stDirty = False, stSuspended = False}
    let con = Console{conHandle = h, conEnv = env, conState = state}
    withAsync (ticker con) (\_ -> body con) `finally` modifyMVar_ state (\s -> erase con s >> pure s{stDrawn = 0})
  where
    ticker con = forever $ do
        threadDelay 200000
        modifyMVar_ (conState con) $ \s ->
            -- A window's elapsed time changes even when nothing else does.
            if not (stSuspended s) && (stDirty s || not (Map.null (stWindows s)))
                then redraw con s
                else pure s

-- | The environment the console renders for.
consoleEnv :: Console -> RenderEnv
consoleEnv = conEnv

-- | Print text above the area, where it stays: erase the area, write the
-- text and a newline, draw the area again.
printAbove :: Console -> String -> IO ()
printAbove con@Console{conHandle} text = modifyMVar_ (conState con) $ \s -> do
    erase con s
    hPutStr conHandle (text ++ "\n")
    if stSuspended s
        then hFlush conHandle >> pure s{stDrawn = 0}
        else draw con s{stDrawn = 0}

-- | A window titled with the edge's description, until 'closeWindow'.
openWindow :: Console -> String -> IO Window
openWindow con title = do
    now <- getCurrentTime
    modifyMVar (conState con) $ \s@State{stNext, stWindows} ->
        pure
            ( s{stNext = stNext + 1, stWindows = Map.insert stNext (Win title now Seq.empty) stWindows, stDirty = True}
            , Window con stNext
            )

-- | A line the window's process wrote; the window keeps the last few.
windowLine :: Window -> String -> IO ()
windowLine (Window con i) line =
    modifyMVar_ (conState con) $ \s ->
        pure s{stWindows = Map.adjust (\w -> w{winTail = keepLast (winTail w |> line)}) i (stWindows s), stDirty = True}
  where
    keepLast q = Seq.drop (Seq.length q - tailLines) q

closeWindow :: Window -> IO ()
closeWindow (Window con i) =
    modifyMVar_ (conState con) $ \s -> pure s{stWindows = Map.delete i (stWindows s), stDirty = True}

-- | Run the body with the area erased and not drawn, for a process that
-- writes to the terminal itself, such as a test suite.
suspended :: Console -> IO a -> IO a
suspended con body = do
    mask_ $ modifyMVar_ (conState con) $ \s -> do
        erase con s
        hFlush (conHandle con)
        pure s{stDrawn = 0, stSuspended = True}
    body `finally` modifyMVar_ (conState con) (\s -> pure s{stSuspended = False, stDirty = True})

------------------------------------------------------------------------------
-- Drawing

-- | Move to the area's first line and clear to the end of the screen.
erase :: Console -> State -> IO ()
erase Console{conHandle} State{stDrawn} =
    when (stDrawn > 0) $ hPutStr conHandle ("\ESC[" ++ show stDrawn ++ "F\ESC[J")

redraw :: Console -> State -> IO State
redraw con s = erase con s >> draw con s{stDrawn = 0}

-- | Draw the area below the cursor, which is at the start of a line.
draw :: Console -> State -> IO State
draw con@Console{conHandle} s = do
    now <- getCurrentTime
    (width, height) <- size con
    let ls = area now height (Map.elems (stWindows s))
    unless (null ls) $
        hPutStr conHandle (concatMap ((++ "\n") . shown width) ls)
    hFlush conHandle
    pure s{stDrawn = length ls, stDirty = False}
  where
    shown width l = T.unpack (T.concat (toAnsiLines (conEnv con) (render (maxWidth (width - 1)) l)))

-- | The lines of the area: each window's title and the last lines of its
-- process, fewer of them when there is no room, and no more than half the
-- terminal's height.
area :: UTCTime -> Int -> [Win] -> [Lipstick.Inline]
area now height wins
    | null wins = []
    | length wins > budget = concatMap (window 0) (take (budget - 1) wins) ++ [more (length wins - budget + 1)]
    | otherwise = concatMap (window shown) wins
  where
    budget = max 2 (height `div` 2)
    shown = last (0 : [k | k <- [1 .. tailLines], length wins * (1 + k) <= budget])
    window k Win{winTitle, winStart, winTail} =
        (Lipstick.styled bold (T.pack winTitle) <> Lipstick.styled faint (T.pack (" " ++ elapsed winStart)))
            : [Lipstick.styled faint (T.pack "  ") <> fromAnsi (T.pack l) | l <- lastOf k (toList winTail)]
    lastOf k xs = drop (length xs - k) xs
    elapsed start = show (floor (realToFrac (diffUTCTime now start) :: Double) :: Int) ++ "s"
    more n = Lipstick.styled faint (T.pack ("  … and " ++ show n ++ " more"))

size :: Console -> IO (Int, Int)
size Console{conHandle} = do
    win <- Size.hSize conHandle
    pure $ case win of
        Just Size.Window{Size.width, Size.height} | width > 0, height > 0 -> (width, height)
        _ -> (80, 24)
