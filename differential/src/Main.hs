{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE PackageImports #-}

-- | Run both the reference parser (@Cabal-syntax@'s) and its reimplementation,
-- @latti-parsing@, over a corpus of files and report every disagreement.
--
-- Every input is also checked against the laws of exact printing
-- (@latti-parsing/EXACT.md@ §12) that hold for any file; see "Exact".
--
-- The two packages define structurally identical types in different modules,
-- so the comparison goes through 'show': the @Show@ instances are derived and
-- identical on both sides, which makes a string comparison exact.
module Main (main) where

import Control.Exception (SomeException, evaluate, try)
import Control.Monad (forM, unless, when)
import Data.Bits (shiftL, shiftR, xor, (.&.))
import Data.Word (Word64, Word8)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as BL
import Data.List (isSuffixOf, sort)
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs)
import GHC.Clock (getMonotonicTime)
import System.Exit (exitFailure)
import System.IO (BufferMode (..), hSetBuffering, stdout)
import Text.Printf (printf)
import System.FilePath ((</>))

import qualified "Cabal-syntax" Distribution.Fields.Parser as Ref
import Edits (EditStats (..), addStats, editViolations, noStats)
import Exact (exactViolations)
import qualified "latti-parsing" Latti.Fields.Parser as New

data Outcome = Outcome
  { outFields :: Maybe String -- ^ Nothing on a parse error
  , outWarnings :: Maybe String
  }
  deriving (Eq)

runRef :: B.ByteString -> IO (Either String Outcome)
runRef bs = guarded $ case Ref.readFields' bs of
  Left _ -> Outcome Nothing Nothing
  Right (fs, ws) -> Outcome (Just (show fs)) (Just (show (sort' ws)))
  where
    sort' = map show

runNew :: B.ByteString -> IO (Either String Outcome)
runNew bs = guarded $ case New.readFields' bs of
  Left _ -> Outcome Nothing Nothing
  Right (fs, ws) -> Outcome (Just (show fs)) (Just (show (map show ws)))

guarded :: Outcome -> IO (Either String Outcome)
guarded o =
  try (evaluate (length (show (outFields o)) + length (show (outWarnings o))) >> pure o) >>= \case
    Left e -> pure (Left (show (e :: SomeException)))
    Right v -> pure (Right v)

data Verdict = Same | DiffFields | DiffWarnings | DiffAccept | Crash String | ExactBroken [String]

check :: B.ByteString -> IO Verdict
check bs = do
  r <- runRef bs
  n <- runNew bs
  pure $ case (r, n) of
    (Left e, _) -> Crash ("reference: " ++ e)
    (_, Left e) -> Crash ("flatparse: " ++ e)
    (Right ro, Right no)
      | (outFields ro == Nothing) /= (outFields no == Nothing) -> DiffAccept
      | outFields ro /= outFields no -> DiffFields
      | outWarnings ro /= outWarnings no -> DiffWarnings
      | violations@(_ : _) <- exactViolations bs -> ExactBroken violations
      | otherwise -> Same

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--tar", f] -> tarball f
    ["--fuzz", n] -> fuzz randomInput (read n)
    ["--fuzz-lines", n] -> fuzz randomLines (read n)
    "--edits" : rest -> edits rest
    roots -> corpus roots

corpus :: [FilePath] -> IO ()
corpus roots = do
  when (null roots) $ putStrLn "usage: differential (DIR-OR-FILE... | --tar FILE | --fuzz N | --fuzz-lines N | --edits (DIR-OR-FILE... | --tar FILE))" >> exitFailure
  files <- concat <$> mapM collect roots
  putStrLn ("checking " ++ show (length files) ++ " files")
  results <- forM files $ \f -> do
    bs <- B.readFile f
    v <- check bs
    case v of
      Same -> pure ()
      DiffFields -> report "FIELDS DIFFER" f bs
      DiffWarnings -> report "WARNINGS DIFFER" f bs
      DiffAccept -> report "ACCEPT/REJECT DIFFERS" f bs
      Crash e -> putStrLn ("CRASH " ++ f ++ ": " ++ e)
      ExactBroken vs -> reportExact f bs vs
    pure (tag v)
  let bad = length (filter (/= "same") results)
  putStrLn ""
  mapM_ (\k -> putStrLn (k ++ ": " ++ show (length (filter (== k) results)))) (uniq (sort results))
  unless (bad == 0) exitFailure
  where
    uniq = foldr (\x acc -> if take 1 acc == [x] then acc else x : acc) []

tag :: Verdict -> String
tag = \case
  Same -> "same"
  DiffFields -> "fields differ"
  DiffWarnings -> "warnings differ"
  DiffAccept -> "accept/reject differs"
  Crash _ -> "crash"
  ExactBroken _ -> "exact-printing law broken"

-- | Compare over every @.cabal@ entry of a tar archive — in particular
-- @~/.cache/cabal/packages/hackage.haskell.org/01-index.tar@, which holds every
-- version of every package ever published to Hackage.
tarball :: FilePath -> IO ()
tarball path = do
  entries <- tarEntries <$> BL.readFile path
  (n, bad) <- go 0 (0 :: Int) [e | e <- entries, ".cabal" `isSuffixOf` fst e]
  putStrLn ""
  putStrLn ("checked " ++ show n ++ " entries, " ++ show bad ++ " disagreements")
  unless (bad == 0) exitFailure
  where
    go !n !bad [] = pure (n :: Int, bad)
    go !n !bad ((name, bs) : rest) = do
      v <- check bs
      bad' <- case v of
        Same -> pure bad
        ExactBroken vs -> do
          reportExact name bs vs
          pure (bad + 1)
        _ -> do
          report (tag v) name bs
          pure (bad + 1)
      when (n `mod` 20000 == 0 && n > 0) $
        putStrLn ("  ... " ++ show n ++ " entries, " ++ show bad' ++ " disagreements")
      go (n + 1) bad' rest

-- | Run the editing laws ("Edits") over a tar archive or over files.
edits :: [String] -> IO ()
edits args = do
  hSetBuffering stdout LineBuffering
  start <- getMonotonicTime
  inputs <- case args of
    ["--tar", f] -> filter ((".cabal" `isSuffixOf`) . fst) . tarEntries <$> BL.readFile f
    roots -> do
      files <- concat <$> mapM collect roots
      mapM (\f -> (,) f <$> B.readFile f) files
  (n, bad, stats) <- go start 0 (0 :: Int) noStats inputs
  putStrLn ""
  putStrLn
    ( "checked "
        ++ show (statChecked stats)
        ++ " edits on "
        ++ show n
        ++ " files ("
        ++ show (statNoLayout stats)
        ++ " not expressible in the layout), "
        ++ show bad
        ++ " files breaking a law"
    )
  unless (bad == 0) exitFailure
  where
    go _ !n !bad !stats [] = pure (n :: Int, bad, stats)
    go start !n !bad !stats ((name, bs) : rest) = do
      t0 <- getMonotonicTime
      let (vs, s) = editViolations bs
      _ <- evaluate (length (concat vs) + statChecked s + statNoLayout s)
      t1 <- getMonotonicTime
      -- A slow file is reported, so that a slow case and a hang can be told
      -- apart.
      when (t1 - t0 > 5) $
        printf "  slow: %s (%d bytes, %d edits) took %.1fs\n" name (B.length bs) (statChecked s) (t1 - t0)
      bad' <-
        if null vs
          then pure bad
          else do
            putStrLn ("EDITING LAW BROKEN: " ++ name)
            mapM_ (putStrLn . ("  " ++)) (take 3 vs)
            pure (bad + 1)
      when (n `mod` 5000 == 0 && n > 0) $ do
        now <- getMonotonicTime
        printf "  ... %d files, %d breaking a law, %.0fs\n" n bad' (now - start)
      go start (n + 1) bad' (addStats stats s) rest

-- | A minimal streaming tar reader: enough of the format for the Hackage index
-- (ustar, with the @prefix@ field for long paths). Avoids a dependency, and
-- avoids unpacking a gigabyte to disk.
tarEntries :: BL.ByteString -> [(FilePath, B.ByteString)]
tarEntries = go
  where
    go bl
      | BL.length header < 512 = []
      | B.all (== 0) hdr = []
      | otherwise = (name, BL.toStrict body) : go rest
      where
        (header, afterHeader) = BL.splitAt 512 bl
        hdr = BL.toStrict header
        field off len = B8.unpack (B8.takeWhile (/= '\0') (B.take len (B.drop off hdr)))
        name = case field 345 155 of
          "" -> field 0 100
          prefix -> prefix ++ "/" ++ field 0 100
        size = foldl (\acc c -> acc * 8 + fromEnum c - fromEnum '0') 0 (takeWhile (`elem` ['0' .. '7']) (field 124 12))
        padded = fromIntegral ((size + 511) `div` 512 * 512)
        (body, _) = BL.splitAt (fromIntegral size) afterHeader
        rest = BL.drop padded afterHeader

-- | Random byte strings over an alphabet chosen to hit every interesting
-- lexical corner: layout, braces, comments, quoted strings and their escapes,
-- both halves of a UTF-8 non-breaking space, tabs, all three line terminators,
-- and a control byte no rule accepts.
--
-- The alphabet is a sample, not a cover: it exists to find bad /combinations/
-- of characters, and widening it dilutes the structural ones. Whether a single
-- byte is classified correctly at all is pinned exhaustively, byte by byte, by
-- the golden suite instead — see @byteCases@ in @gen/Gen.hs@.
fuzzAlphabet :: [Word8]
fuzzAlphabet =
  map (fromIntegral . fromEnum) " \t\n\r{}:-\"\\a.(),>=1+*!|"
    ++ [0xC2, 0xA0, 0x7F]

fuzz :: (Word64 -> (B.ByteString, Word64)) -> Int -> IO ()
fuzz gen rounds = do
  results <- go 1 0x2545F4914F6CDD1D []
  let bad = filter ((/= "same") . snd) results
      covs = map fst results
  putStrLn ""
  mapM_ (\k -> putStrLn ("  " ++ k ++ ": " ++ show (length (filter (== k) covs)))) (uniq (sort covs))
  putStrLn ("fuzzed " ++ show rounds ++ " inputs, " ++ show (length bad) ++ " disagreements")
  unless (null bad) exitFailure
  where
    uniq = foldr (\x a -> if take 1 a == [x] then a else x : a) []
    go i seed acc
      | i > rounds = pure acc
      | otherwise = do
          let (bs, seed') = gen seed
          v <- check bs
          case v of
            Same -> pure ()
            ExactBroken vs -> reportExact ("<fuzz #" ++ show i ++ ">") bs vs
            _ -> do
              putStrLn (tag v ++ " on input " ++ show (B.unpack bs))
              report (tag v) ("<fuzz #" ++ show i ++ ">") bs
          o <- runNew bs
          let cov = case o of
                Right no | outFields no == Nothing -> "rejected"
                         | outWarnings no /= Just "[]" -> "accepted+warnings"
                         | otherwise -> "accepted"
                Left _ -> "crash"
          go (i + 1) seed' ((cov, tag v) : acc)

randomInput :: Word64 -> (B.ByteString, Word64)
randomInput seed0 =
  let (n, seed1) = next seed0
      len = fromIntegral (n `mod` 121)
      (ws, seed2) = pick len seed1 []
   in (B.pack ws, seed2)
  where
    pick 0 s acc = (acc, s)
    pick k s acc =
      let (w, s') = next s
       in pick (k - 1 :: Int) s' (fuzzAlphabet !! fromIntegral (w `mod` fromIntegral (length fuzzAlphabet)) : acc)

-- | Line-oriented inputs, to reach the parts of the /grammar/ that a soup of
-- random bytes almost never does: sections with arguments, nested layout,
-- brace bodies, continuation lines, and the interaction between them.
lineTemplates :: [String]
lineTemplates =
  [ ""
  , "  "
  , "\t"
  , "\xc2\xa0 "
  , "-- comment"
  , "  -- comment"
  , "name: value"
  , "  name: value"
  , "    name: value"
  , "name:"
  , "  continuation"
  , "    continuation"
  , "library"
  , "  library"
  , "executable foo"
  , "if os(windows)"
  , "else"
  , "{"
  , "}"
  , "  {"
  , "  }"
  , "library { exposed-modules: Foo }"
  , "name: { braced }"
  , "flag \"quoted arg\" {"
  , "build-depends: base >= 4.7 && < 5,"
  , "  , containers"
  , "x: a { b } c"
  , "s \"q\\\"q\" arg"
  , "{\xc2\xa0 x: y"
  , "}\xc2\xa0 name: value"
  , "\xc2\xa0{ a: b }"
  , "  }\xc2\xa0\t s"
  , "\xc2\xa0\xc2\xa0deep: \xc2\xa0value"
  ]

randomLines :: Word64 -> (B.ByteString, Word64)
randomLines seed0 =
  let (n, seed1) = next seed0
      count = fromIntegral (n `mod` 25) :: Int
   in go count seed1 []
  where
    go 0 s acc = (B8.pack (concat (reverse acc)), s)
    go k s acc =
      let (i, s1) = next s
          (j, s2) = next s1
          line = lineTemplates !! fromIntegral (i `mod` fromIntegral (length lineTemplates))
          term = ["\n", "\r\n", "\r", ""] !! fromIntegral (j `mod` 4)
       in go (k - 1) s2 ((line ++ term) : acc)

-- xorshift64*
next :: Word64 -> (Word64, Word64)
next s0 =
  let s1 = s0 `xor` (s0 `shiftR` 12)
      s2 = s1 `xor` (s1 `shiftL` 25)
      s3 = s2 `xor` (s2 `shiftR` 27)
   in (s3 * 0x2545F4914F6CDD1D .&. maxBound, s3)

report :: String -> FilePath -> B.ByteString -> IO ()
report what f bs = do
  putStrLn (what ++ ": " ++ f)
  Right r <- runRef bs
  Right n <- runNew bs
  putStrLn ("  ref fields: " ++ trunc (show (outFields r)))
  putStrLn ("  new fields: " ++ trunc (show (outFields n)))
  when (outWarnings r /= outWarnings n) $ do
    putStrLn ("  ref warns : " ++ trunc (show (outWarnings r)))
    putStrLn ("  new warns : " ++ trunc (show (outWarnings n)))
  where
    trunc s = if length s > 400 then take 400 s ++ "..." else s

reportExact :: FilePath -> B.ByteString -> [String] -> IO ()
reportExact f bs vs = do
  putStrLn ("EXACT-PRINTING LAW BROKEN: " ++ f)
  putStrLn ("  input: " ++ trunc (show bs))
  mapM_ (putStrLn . ("  " ++) . trunc) (take 5 vs)
  where
    trunc s = if length s > 400 then take 400 s ++ "..." else s

collect :: FilePath -> IO [FilePath]
collect p = do
  isDir <- doesDirectoryExist p
  if not isDir
    then pure [p | wanted p]
    else do
      entries <- listDirectory p
      concat <$> mapM (collect . (p </>)) (filter (not . skip) entries)
  where
    skip e = e `elem` ["dist-newstyle", ".git", ".jj", "dist"]
    wanted f = any (`isSuffixOf` f) [".cabal", ".project", ".cabal.in", ".project.local"]
