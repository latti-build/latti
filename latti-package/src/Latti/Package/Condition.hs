{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The condition of an @if@ or @elif@ section, from its arguments.
--
-- The field layer has already split the condition into names, strings and
-- operators, so this is a recursive-descent parser over that list.
--
-- @
-- condition ::= conjunction ("||" conjunction)*
-- conjunction ::= atom ("&&" atom)*
-- atom ::= "true" | "false" | "(" condition ")" | "!" atom
--        | "os" "(" name ")" | "arch" "(" name ")" | "flag" "(" name ")"
--        | "impl" "(" name [range] ")"
-- @
module Latti.Package.Condition
  ( parseCondition
  ) where

import Control.Applicative (Alternative (..))
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Short as SBS

import Latti.Fields.Field (SectionArg (..))
import Latti.Package
import Latti.Package.Value (versionValue)

-- | The condition, or what is wrong with it.
parseCondition :: [SectionArg ann] -> Either String Condition
parseCondition args = case unP (condition <* end) args of
  Just (c, _) -> Right c
  Nothing -> Left ("malformed condition: " ++ unwords (map (B8.unpack . bytes) args))
  where
    bytes (SecArgName _ b) = b
    bytes (SecArgStr _ b) = b
    bytes (SecArgOther _ b) = b

newtype P ann a = P {unP :: [SectionArg ann] -> Maybe (a, [SectionArg ann])}

instance Functor (P ann) where
  fmap f (P p) = P $ \ts -> fmap (\(a, ts') -> (f a, ts')) (p ts)

instance Applicative (P ann) where
  pure a = P $ \ts -> Just (a, ts)
  P pf <*> P pa = P $ \ts -> do
    (f, ts1) <- pf ts
    (a, ts2) <- pa ts1
    pure (f a, ts2)

-- | Choice, with full backtracking.
instance Alternative (P ann) where
  empty = P (const Nothing)
  P p <|> P q = P $ \ts -> maybe (q ts) Just (p ts)

end :: P ann ()
end = P $ \case
  [] -> Just ((), [])
  _ -> Nothing

keyword :: B.ByteString -> P ann ()
keyword w = P $ \case
  SecArgName _ w' : ts | w == w' -> Just ((), ts)
  _ -> Nothing

operator :: B.ByteString -> P ann ()
operator o = P $ \case
  SecArgOther _ o' : ts | o == o' -> Just ((), ts)
  _ -> Nothing

identifier :: P ann B.ByteString
identifier = P $ \case
  SecArgName _ bs : ts -> Just (bs, ts)
  _ -> Nothing

-- | A name that one of these parsers reads whole.
valueOf :: (B.ByteString -> Maybe a) -> P ann a
valueOf f = P $ \case
  SecArgName _ bs : ts | Just a <- f bs -> Just (a, ts)
  _ -> Nothing

parens :: P ann a -> P ann a
parens p = operator "(" *> p <* operator ")"

-- | @p@ separated by @sep@, folded to the left, as cabal folds them.
foldSepBy :: (a -> a -> a) -> P ann a -> P ann () -> P ann a
foldSepBy f p sep = foldl f <$> p <*> many (sep *> p)

condition :: P ann Condition
condition = disjunction
  where
    disjunction = foldSepBy Or conjunct (operator "||")
    conjunct = foldSepBy And atom (operator "&&")

    atom =
      (Lit True <$ (keyword "True" <|> keyword "true"))
        <|> (Lit False <$ (keyword "False" <|> keyword "false"))
        <|> parens disjunction
        <|> (Not <$ operator "!" <*> atom)
        <|> (OS . operatingSystem <$ keyword "os" <*> parens identifier)
        <|> (Arch . architecture <$ keyword "arch" <*> parens identifier)
        <|> (Flag . FlagName . SBS.toShort . lower <$ keyword "flag" <*> parens identifier)
        <|> (keyword "impl" *> parens (Impl . compiler <$> identifier <*> (versionRange <|> pure AnyVersion)))

-- | A version range as the field layer splits it: operators and
-- parentheses are arguments of their own, and @==1.2.*@ arrives as the
-- operator, the name @1.2.@ and the operator @*@.
versionRange :: P ann VersionRange
versionRange = union
  where
    union = foldSepBy UnionVersionRanges intersection (operator "||")
    intersection = foldSepBy IntersectVersionRanges factor (operator "&&")

    factor =
      parens union
        <|> (AnyVersion <$ keyword "-any")
        <|> (NoVersion <$ keyword "-none")
        <|> (WithinVersion <$ operator "==" <*> valueOf dotted <* operator "*")
        <|> foldr (\(sym, f) rest -> (f <$ operator sym <*> valueOf versionValue) <|> rest) empty comparisons

    -- @1.2.@, the version before the star.
    dotted bs = case B8.unsnoc bs of
      Just (v, '.') -> versionValue v
      _ -> Nothing

    comparisons =
      [ ("<", EarlierVersion)
      , ("<=", OrEarlierVersion)
      , (">", LaterVersion)
      , (">=", OrLaterVersion)
      , ("^>=", MajorBoundVersion)
      , ("==", ThisVersion)
      ]

lower :: B.ByteString -> B.ByteString
lower = B8.map (\c -> if c >= 'A' && c <= 'Z' then toEnum (fromEnum c + 32) else c)

-- | An operating system as cabal names it: its known names and their
-- aliases in lower case, and any other name as written.
operatingSystem :: B.ByteString -> SBS.ShortByteString
operatingSystem = known (aliases ++ [(n, n) | n <- names])
  where
    names = ["linux", "windows", "osx", "freebsd", "openbsd", "netbsd", "dragonfly", "solaris", "aix", "hpux", "irix", "halvm", "hurd", "ios", "android", "ghcjs", "wasi", "haiku"]
    aliases =
      [ ("mingw32", "windows")
      , ("win32", "windows")
      , ("darwin", "osx")
      , ("gnu", "hurd")
      , ("kfreebsdgnu", "freebsd")
      , ("solaris2", "solaris")
      , ("linux-android", "android")
      ]

-- | An architecture as cabal names it. It has no aliases in a condition.
architecture :: B.ByteString -> SBS.ShortByteString
architecture = known [(n, n) | n <- names]
  where
    names = ["i386", "x86_64", "ppc", "ppc64", "ppc64le", "sparc", "sparc64", "arm", "aarch64", "mips", "sh", "ia64", "s390", "s390x", "alpha", "hppa", "rs6000", "m68k", "vax", "riscv64", "loongarch64", "javascript", "wasm32"]

compiler :: B.ByteString -> SBS.ShortByteString
compiler = known [(n, n) | n <- names]
  where
    names = ["ghc", "ghcjs", "nhc98", "yhc", "hugs", "hbc", "helium", "jhc", "lhc", "uhc", "eta", "mhs"]

known :: [(B.ByteString, B.ByteString)] -> B.ByteString -> SBS.ShortByteString
known table name = SBS.toShort (maybe name id (lookup (lower name) table))
