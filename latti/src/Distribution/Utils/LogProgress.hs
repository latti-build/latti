{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE Rank2Types #-}

-- | The 'Progress' monad with logging and error messages, for the
-- Backpack configure path. Messages are emitted unconditionally; whether
-- they are shown is the logger's business (DESIGN.md §13).
module Distribution.Utils.LogProgress
  ( LogProgress
  , runLogProgress
  , runLogProgressPure
  , LogMsg (..)
  , putLogMsg
  , warnProgress
  , infoProgress
  , dieProgress
  , addProgressCtx
  ) where

import Latti.Logger (Logger, logDebug, logWarn)
import Control.Monad (ap)

import Distribution.Simple.Utils
import Distribution.Utils.Progress
import Text.PrettyPrint

type CtxMsg = Doc
data LogMsg = WarnMsg Doc | InfoMsg Doc
type ErrMsg = Doc

newtype LogEnv = LogEnv
  { le_context :: [CtxMsg]
  }

-- | The 'Progress' monad with specialized logging and
-- error messages.
newtype LogProgress a = LogProgress {unLogProgress :: LogEnv -> Progress LogMsg ErrMsg a}

instance Functor LogProgress where
  fmap f (LogProgress m) = LogProgress (fmap (fmap f) m)

instance Applicative LogProgress where
  pure x = LogProgress (pure (pure x))
  LogProgress f <*> LogProgress x = LogProgress $ \r -> f r `ap` x r

instance Monad LogProgress where
  return = pure
  LogProgress m >>= f = LogProgress $ \r -> m r >>= \x -> unLogProgress (f x) r

-- | Run 'LogProgress', sending its messages to the logger, and 'die'' if
-- there is an error.
runLogProgress :: Logger -> LogProgress a -> IO a
runLogProgress logger (LogProgress m) =
  foldProgress step_fn fail_fn return (m env)
  where
    env = LogEnv{le_context = []}
    step_fn :: LogMsg -> IO a -> IO a
    step_fn msg go = putLogMsg logger msg >> go
    fail_fn :: ErrMsg -> IO a
    fail_fn doc = die' (render doc)

-- | Run 'LogProgress' without doing anything: the result or the error
-- message, together with the messages it would have logged, for the caller
-- to print with 'putLogMsg' when it sees fit. This is what makes a
-- computation in 'LogProgress' usable as a pure function, such as one that
-- is forced from inside a lazy map.
runLogProgressPure :: LogProgress a -> ([LogMsg], Either Doc a)
runLogProgressPure (LogProgress m) =
  foldProgress step_fn fail_fn done_fn (m env)
  where
    env = LogEnv{le_context = []}
    step_fn msg (msgs, r) = (msg : msgs, r)
    fail_fn doc = ([], Left doc)
    done_fn x = ([], Right x)

-- | Send one message to the logger the way 'runLogProgress' does.
putLogMsg :: Logger -> LogMsg -> IO ()
putLogMsg logger (WarnMsg doc) = logWarn logger (render doc)
-- Mostly Backpack internals.
putLogMsg logger (InfoMsg doc) = logDebug logger (render doc)

-- | Output a warning trace message in 'LogProgress'.
warnProgress :: Doc -> LogProgress ()
warnProgress s = LogProgress $ \env ->
  stepProgress $ WarnMsg $ formatMsg (le_context env) s

-- | Output an informational trace message in 'LogProgress'.
infoProgress :: Doc -> LogProgress ()
infoProgress s = LogProgress $ \_ ->
  stepProgress $ InfoMsg s

-- | Fail the computation with an error message.
dieProgress :: Doc -> LogProgress a
dieProgress s = LogProgress $ \env ->
  failProgress $ formatMsg (le_context env) s

-- | Format a message with context. (Something simple for now.)
formatMsg :: [CtxMsg] -> Doc -> Doc
formatMsg ctx doc = doc $$ vcat ctx

-- | Add a message to the error/warning context.
addProgressCtx :: CtxMsg -> LogProgress a -> LogProgress a
addProgressCtx s (LogProgress m) = LogProgress $ \env ->
  m env{le_context = s : le_context env}
