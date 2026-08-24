{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

-- | Parsing the condition of an @if@ \/ @elif@ section.
--
-- The section arguments the field parser hands back are already tokens
-- (@if os(windows) && !flag(debug)@ arrives as eight of them), so all that is
-- left is a grammar over that list:
--
-- > condition ::= disjunct ('||' disjunct)*
-- > disjunct  ::= atom ('&&' atom)*
-- > atom      ::= 'true' | 'false' | '(' condition ')' | '!' atom
-- >             | 'os' '(' name ')' | 'arch' '(' name ')' | 'flag' '(' name ')'
-- >             | 'impl' '(' name range? ')'
-- > range     ::= conj ('||' conj)*
-- > conj      ::= factor ('&&' factor)*
-- > factor    ::= '(' range ')' | '-any' | '-none' | '==' version '.' '*'
-- >             | ('<'|'<='|'>'|'>='|'^>='|'==') version
--
-- @Cabal-syntax@ implements this by making @[SectionArg Position]@ an instance
-- of Parsec's @Stream@ and running a second Parsec pass over it. A list of
-- tokens with no state to thread does not need that machinery, so this is a
-- plain recursive-descent parser over the list.
--
-- Leaf values (operating system names, flag names, version numbers) are still
-- parsed with @Cabal-syntax@'s 'Parsec' instances. Those are value-layer
-- grammars, in the same family as the field grammars, and reimplementing them
-- is neither wanted nor wise.
module Distribution.PackageDescription.Flat.Condition
  ( parseCondition
  ) where

import Control.Applicative (Alternative (..))
import qualified Data.ByteString.Char8 as B8
import Data.List.NonEmpty (NonEmpty (..))

import Distribution.CabalSpecVersion (CabalSpecVersion)
import Distribution.Compat.CharParsing (char, integral)
import Distribution.Fields (SectionArg (..))
import Distribution.Fields.ParseResult (ParseResult, parseFailure)
import Distribution.Parsec (Parsec (..), ParsecParser, Position (..), runParsecParser')
import Distribution.Parsec.FieldLineStream (fieldLineStreamFromBS)
import Distribution.Types.Condition (Condition (..))
import Distribution.Types.ConfVar (ConfVar (..))
import Distribution.Version
  ( VersionRange
  , anyVersion
  , earlierVersion
  , intersectVersionRanges
  , laterVersion
  , majorBoundVersion
  , mkVersion
  , noVersion
  , orEarlierVersion
  , orLaterVersion
  , thisVersion
  , unionVersionRanges
  , withinVersion
  )

-- | Parse the arguments of an @if@ section.
--
-- A malformed condition is reported and recovered from as @True@, exactly as
-- @Cabal-syntax@ does: one broken condition should not stop the rest of the
-- file from being checked.
parseCondition
  :: CabalSpecVersion
  -> Position
  -- ^ where the condition starts, so that a condition with no arguments at all
  -- still has somewhere to point
  -> [SectionArg Position]
  -> ParseResult src (Condition ConfVar)
parseCondition specVer start args = case run (condition specVer <* end) args of
  Right c -> pure c
  Left (Failure pos msg) -> do
    parseFailure (maybe start id pos) msg
    pure (Lit True)

-------------------------------------------------------------------------------
-- A parser over a list of section arguments
-------------------------------------------------------------------------------

newtype P a = P {unP :: [SectionArg Position] -> Either Failure (a, [SectionArg Position])}

-- | A failure and where it happened. 'Nothing' means \"after the last
-- argument\", where there is no token to take a position from.
data Failure = Failure (Maybe Position) String

run :: P a -> [SectionArg Position] -> Either Failure a
run p args = fst <$> unP p args

instance Functor P where
  fmap f (P p) = P $ \ts -> fmap (\(a, ts') -> (f a, ts')) (p ts)

instance Applicative P where
  pure a = P $ \ts -> Right (a, ts)
  P pf <*> P pa = P $ \ts -> do
    (f, ts1) <- pf ts
    (a, ts2) <- pa ts1
    pure (f a, ts2)

instance Monad P where
  P p >>= k = P $ \ts -> do
    (a, ts1) <- p ts
    unP (k a) ts1

-- | Choice, with full backtracking. Whichever branch got furthest describes the
-- failure, which is usually the one worth reading.
instance Alternative P where
  empty = P $ \ts -> Left (failureAt ts "a condition")
  P p <|> P q = P $ \ts -> case p ts of
    Right r -> Right r
    Left e1 -> case q ts of
      Right r -> Right r
      Left e2 -> Left (further e1 e2)

further :: Failure -> Failure -> Failure
further a@(Failure pa _) b@(Failure pb _) = case (pa, pb) of
  (Nothing, _) -> a -- running out of arguments is as far as it gets
  (_, Nothing) -> b
  (Just x, Just y) -> if y > x then b else a

failureAt :: [SectionArg Position] -> String -> Failure
failureAt [] what = Failure Nothing ("unexpected end of condition, expecting " ++ what)
failureAt (t : _) what =
  Failure (Just (argPosition t)) ("unexpected " ++ describeArg t ++ ", expecting " ++ what)

argPosition :: SectionArg Position -> Position
argPosition (SecArgName p _) = p
argPosition (SecArgStr p _) = p
argPosition (SecArgOther p _) = p

describeArg :: SectionArg Position -> String
describeArg (SecArgName _ bs) = show (B8.unpack bs)
describeArg (SecArgStr _ bs) = show (B8.unpack bs)
describeArg (SecArgOther _ bs) = show (B8.unpack bs)

-- | Fail here, saying what was wanted.
expecting :: String -> P a
expecting what = P $ \ts -> Left (failureAt ts what)

end :: P ()
end = P $ \case
  [] -> Right ((), [])
  ts -> Left (failureAt ts "end of condition")

-- | An identifier-like argument with exactly these bytes.
keyword :: B8.ByteString -> P ()
keyword w = P $ \case
  SecArgName _ w' : ts | w == w' -> Right ((), ts)
  ts -> Left (failureAt ts (show (B8.unpack w)))

-- | An operator argument with exactly these bytes.
operator :: B8.ByteString -> P ()
operator o = P $ \case
  SecArgOther _ o' : ts | o == o' -> Right ((), ts)
  ts -> Left (failureAt ts (show (B8.unpack o)))

-- | Any identifier-like argument.
identifier :: P B8.ByteString
identifier = P $ \case
  SecArgName _ bs : ts -> Right (bs, ts)
  ts -> Left (failureAt ts "a name")

parens :: P a -> P a
parens p = operator "(" *> p <* operator ")"

-- | Run one of @Cabal-syntax@'s value parsers over the bytes of one argument.
--
-- The spec version matters: the condition grammar itself is version-independent
-- but the leaf parsers are not.
valueOf :: CabalSpecVersion -> ParsecParser a -> P a
valueOf specVer p = do
  bs <- identifier
  case runParsecParser' specVer p "<condition>" (fieldLineStreamFromBS bs) of
    Right a -> pure a
    Left _ -> expecting ("a well-formed " ++ show (B8.unpack bs))

value :: Parsec a => CabalSpecVersion -> P a
value specVer = valueOf specVer parsec

-- | @p@ separated by @sep@, folded left.
foldSepBy :: (a -> a -> a) -> P a -> P () -> P a
foldSepBy f p sep = fold <$> ((:|) <$> p <*> many (sep *> p))
  where
    fold (x :| xs) = foldl f x xs

-------------------------------------------------------------------------------
-- The grammar
-------------------------------------------------------------------------------

condition :: CabalSpecVersion -> P (Condition ConfVar)
condition specVer = disjunction
  where
    disjunction = foldSepBy COr conjunction (operator "||")
    conjunction = foldSepBy CAnd atom (operator "&&")

    atom =
      boolLiteral
        <|> parens disjunction
        <|> (CNot <$ operator "!" <*> atom)
        <|> (Var . OS <$ keyword "os" <*> parens (value specVer))
        <|> (Var . Arch <$ keyword "arch" <*> parens (value specVer))
        <|> (Var . PackageFlag <$ keyword "flag" <*> parens (value specVer))
        <|> (Var <$ keyword "impl" <*> parens implementation)

    -- Both spellings: the capitalised ones draw a warning at the value layer
    -- but have always been accepted here.
    boolLiteral =
      (Lit True <$ keyword "True")
        <|> (Lit True <$ keyword "true")
        <|> (Lit False <$ keyword "False")
        <|> (Lit False <$ keyword "false")

    implementation = Impl <$> value specVer <*> (versionRange specVer <|> pure anyVersion)

versionRange :: CabalSpecVersion -> P VersionRange
versionRange specVer = union
  where
    union = foldSepBy unionVersionRanges intersection (operator "||")
    intersection = foldSepBy intersectVersionRanges factor (operator "&&")

    factor =
      parens union
        <|> (anyVersion <$ keyword "-any")
        <|> (noVersion <$ keyword "-none")
        <|> wildcard
        <|> comparison

    -- @==1.2.*@ arrives as three arguments: the operator, the name @1.2.@ (a
    -- dot is a name character), and the operator @*@.
    wildcard = withinVersion <$ operator "==" <*> versionStar
    versionStar =
      mkVersion <$> valueOf specVer (some (integral <* char '.')) <* operator "*"

    comparison = foldr (<|>) (expecting "a version range") (map op operators)
      where
        op (sym, f) = f <$ operator sym <*> value specVer

    -- Longest-match lexing means @<=@ never arrives as @<@ followed by @=@, so
    -- the order here does not matter.
    operators =
      [ ("<", earlierVersion)
      , ("<=", orEarlierVersion)
      , (">", laterVersion)
      , (">=", orLaterVersion)
      , ("^>=", majorBoundVersion)
      , ("==", thisVersion)
      ]
