-----------------------------------------------------------------------------

-- |
-- Module      :  Distribution.Fields.LexerMonad
-- License     :  BSD3
--
-- Maintainer  :  cabal-devel@haskell.org
-- Portability :  portable
--
-- Lexer warnings and their conversion to public 'PWarning's.
--
-- In the original @Cabal-fields@ package this module also held a hand-written
-- state monad (@Lex@) that threaded the Alex lexer's position, input and start
-- code. This @flatparse@ implementation has no separate lexer pass — the
-- warnings are accumulated in an 'Control.Monad.ST.ST' reference threaded
-- through the parser's reader environment (see
-- "Distribution.Fields.Lexer") — so only the warning types survive here.
-- They are kept in this module, with the same names, so that code written
-- against @Cabal-fields@ (notably @Cabal-syntax@ and @cabal-install@) keeps
-- compiling unchanged.
module Distribution.Fields.LexerMonad
  ( InputStream
  , LexWarning (..)
  , LexWarningType (..)
  , toPWarnings
  ) where

import qualified Data.ByteString as B
import Data.List (intercalate)
import qualified Data.List.NonEmpty as NE
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe)
import Distribution.Fields.Position (Position (..), positionRow, showPos)
import Distribution.Fields.Warning (PWarnType (..), PWarning (..))

-- | The lexer input: a strict 'B.ByteString' (raw bytes; see the encoding notes
-- in @GRAMMAR.md@).
type InputStream = B.ByteString

data LexWarningType
  = -- | Encountered non breaking space
    LexWarningNBSP
  | -- | BOM at the start of the cabal file
    LexWarningBOM
  | -- | Leading tags
    LexWarningTab
  | -- | indentation decreases
    LexInconsistentIndentation
  | -- | Brace syntax used
    LexBraces
  deriving (Eq, Ord, Show)

-- | A raw lexer warning: its kind and the position it occurred at. Converted to
-- a public 'PWarning' by 'toPWarnings'.
data LexWarning
  = LexWarning
      !LexWarningType
      {-# UNPACK #-} !Position
  deriving (Eq, Ord, Show)

-- | Convert raw lexer warnings into public 'PWarning's. Warnings of the same
-- type are coalesced into a single 'PWarning' listing all positions, and
-- 'LexBraces' is dropped entirely (it is informational only). Note that
-- 'Distribution.Fields.Parser.readFields'' returns the raw 'LexWarning's, /not/
-- the result of this conversion.
toPWarnings :: [LexWarning] -> [PWarning]
toPWarnings =
  mapMaybe (uncurry toWarning)
    . Map.toList
    . Map.fromListWith (flip (<>)) -- fromListWith gives existing element first.
    . map (\(LexWarning t p) -> (t, pure p))
  where
    toWarning LexWarningBOM poss =
      Just $ PWarning PWTLexBOM (NE.head poss) "Byte-order mark found at the beginning of the file"
    toWarning LexWarningNBSP poss =
      Just $ PWarning PWTLexNBSP (NE.head poss) $ "Non breaking spaces at " ++ intercalate ", " (NE.toList $ fmap showPos poss)
    toWarning LexWarningTab poss =
      Just $ PWarning PWTLexTab (NE.head poss) $ "Tabs used as indentation at " ++ intercalate ", " (NE.toList $ fmap showPos poss)
    toWarning LexInconsistentIndentation poss =
      Just $ PWarning PWTInconsistentIndentation (NE.head poss) $ "Inconsistent indentation. Indentation jumps at lines " ++ intercalate ", " (NE.toList $ fmap (show . positionRow) poss)
    -- LexBraces warning about using { } delimiters is not reported as parser warning.
    toWarning LexBraces _ =
      Nothing
