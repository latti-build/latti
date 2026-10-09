-- | The laws of @latti-parsing/EXACT.md@ that hold for any input, and the
-- token invariants of its §5. None of them needs the reference: they compare
-- 'parseDocument' with this package's own 'readFields'.
module Exact (exactViolations) where

import qualified Data.ByteString as B
import Data.Foldable (toList)
import Data.Functor (void)
import Latti.Fields.Exact.Edit (normalise)
import Latti.Fields.Exact.Parse (parseDocument)
import Latti.Fields.Exact.Syntax
import Latti.Fields.Exact.Trivia (breakNewline, hasNewline, lastLine, spanHorizontal, splitLines)
import qualified Latti.Fields.Parser as New

-- | Every law the input breaks, described; empty if it breaks none.
--
-- * Law 1, round trip: rendering the parsed document gives the input back.
-- * Law 2, same parser: 'parseDocument' fails exactly when 'readFields' does,
--   with the same error, and otherwise projects to the same fields.
-- * Law 4: 'normalise' is the identity on what 'parseDocument' returns.
-- * The token invariants.
exactViolations :: B.ByteString -> [String]
exactViolations bs = case (New.readFields bs, parseDocument bs) of
  (Left e, Left e')
    | e == e' -> []
    | otherwise -> ["errors differ: " ++ show e ++ " / " ++ show e']
  (Left _, Right _) -> ["parseDocument accepts what readFields rejects"]
  (Right _, Left e) -> ["parseDocument rejects what readFields accepts: " ++ show e]
  (Right fs, Right d) ->
    concat
      [ ["round trip: " ++ show (render d) | render d /= bs]
      , ["fields differ: " ++ show (documentFields d) | documentFields d /= map void fs]
      , ["normalise changes a parsed document" | normalise d /= d]
      , tokenInvariants d
      ]

tokenInvariants :: Document Token -> [String]
tokenInvariants d =
  concat (zipWith check [0 :: Int ..] tokens)
  where
    tokens = toList d
    lastIx = length tokens - 1
    check i t@(Token l x r) =
      map (\m -> "token " ++ show i ++ " " ++ show t ++ ": " ++ m) $
        concat
          [ ["newline in text" | hasNewline x]
          , ["bad trailing trivia" | not (goodTrailing r)]
          , ["zero-width token with trailing trivia" | B.null x, not (B.null r)]
          , ["bad leading trivia" | not (goodLeading (i == lastIx) (B.null x) l)]
          ]

-- | Horizontal whitespace, then optionally a comment, then optionally one
-- newline, and nothing after.
goodTrailing :: B.ByteString -> Bool
goodTrailing r = case splitLines (snd (spanHorizontal r)) of
  [] -> True
  [l] -> commentOrEmpty (fst (breakNewline l))
  _ -> False

-- | Whole trivia lines, then horizontal whitespace. End of file may end in a
-- partial line instead, and other zero-width tokens have no partial line.
goodLeading :: Bool -> Bool -> B.ByteString -> Bool
goodLeading isEof isZero l = all triviaLine (splitLines whole) && partialOk
  where
    (whole, partial) = lastLine l
    partialOk
      | isEof = triviaLine partial
      | isZero = B.null partial
      | otherwise = B.null (snd (spanHorizontal partial))
    triviaLine line = commentOrEmpty (fst (breakNewline (snd (spanHorizontal line))))

commentOrEmpty :: B.ByteString -> Bool
commentOrEmpty b = B.null b || B.pack [0x2D, 0x2D] `B.isPrefixOf` b
