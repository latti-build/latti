{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}

-- | Tests of exact printing (@EXACT.md@): the laws on every golden input,
-- golden tests of where each trivia token is placed, one or more per
-- placement rule, golden tests of edits, starting with the worked examples
-- of §11, and golden tests of cursors and paths (§15).
module ExactSpec (exactFailures) where

import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.Functor (void)
import Data.List (intercalate)
import Latti.Fields.Cursor
import Latti.Fields.Edit
import qualified Latti.Fields.Optics as L
import Latti.Fields.Parser (parseDocument, readFields)
import Latti.Fields.Style
import Latti.Fields.Syntax

-- | Run everything; print and return the failures.
exactFailures :: [B.ByteString] -> IO [String]
exactFailures inputs = do
  let lawFailures = concatMap laws inputs
      goldenFailures = concatMap golden placement
      editFailures = concatMap editGolden edits
      cursorFailures = concatMap (pathGolden sample) paths ++ concatMap (atGolden sample) ats ++ concatMap cursorEditGolden cursorEdits
      bad = lawFailures ++ goldenFailures ++ editFailures ++ cursorFailures
  mapM_ putStrLn bad
  unless (null lawFailures) $
    putStrLn (show (length lawFailures) ++ " exact-printing laws broken")
  putStrLn
    ( show (length placement - length goldenFailures)
        ++ " of "
        ++ show (length placement)
        ++ " placement cases passed; "
        ++ show (length edits - length editFailures)
        ++ " of "
        ++ show (length edits)
        ++ " edit cases passed; "
        ++ show (length paths + length ats + length cursorEdits - length cursorFailures)
        ++ " of "
        ++ show (length paths + length ats + length cursorEdits)
        ++ " cursor cases passed; laws checked on "
        ++ show (length inputs)
        ++ " inputs"
    )
  pure bad

-------------------------------------------------------------------------------
-- Laws
-------------------------------------------------------------------------------

-- | Laws 1, 2 and 4 of @EXACT.md@ §12 on one input, and laws 7, 8 and 9
-- of §15 on every item of it.
laws :: B.ByteString -> [String]
laws input = map (\m -> "LAW " ++ m ++ " on " ++ show input) $ case (readFields input, parseDocument input) of
  (Left e, Left e') -> ["2 (same error)" | e /= e']
  (Left _, Right _) -> ["2 (parseDocument accepts what readFields rejects)"]
  (Right _, Left _) -> ["2 (parseDocument rejects what readFields accepts)"]
  (Right fs, Right d) ->
    concat
      [ ["1 (round trip)" | render d /= input]
      , ["2 (same fields)" | documentFields d /= map void fs]
      , ["4 (normalise is the identity on a parse)" | normalise d /= d]
      , ["7 (zipping is the identity)" | any ((/= d) . fromCursor) (allCursors d)]
      , ["7 (a move keeps the document)" | any ((/= d) . fromCursor) (concatMap moves (allCursors d))]
      , ["8 (paths agree with traversals)" | not (all (agrees d) (lawfulPaths d))]
      , ["9 (offsets round-trip)" | any (\c -> cursorAt (offset c) d /= Just c) (allCursors d)]
      , ["9 (the extent slices the focus)" | any (\c -> let (a, b) = extent c in B.take (b - a) (B.drop a input) /= renderTokens (focus c)) (allCursors d)]
      ]

-- | Every item of a document, as cursors.
allCursors :: Document Token -> [Cursor]
allCursors = select (Path [Step Descendant AnyItem []])

-- | Everything one step along any axis reaches.
moves :: Cursor -> [Cursor]
moves c = concatMap ($ c) [parent, child, followingSibling, precedingSibling, ancestor, descendant]

-- | Child-axis paths over a document: the shapes, and every name in it.
lawfulPaths :: Document Token -> [Path]
lawfulPaths d =
  [ Path [Step Child AnyItem []]
  , Path [Step Child AnySection [], Step Child AnyField []]
  , Path [Step Child AnySection [At 0], Step Child AnyItem [AtLast]]
  ]
    ++ [Path [Step Child AnySection [Has (Path [Step Child (Named n) []])], Step Child (Named n) []] | n <- names]
    ++ [Path [Step Child (Named n) [At 1]] | n <- names]
  where
    names = dedupe (map itemName (L.universe d))
    dedupe (x : xs) = x : dedupe (filter (/= x) xs)
    dedupe [] = []

-- | Law 8 on one path.
agrees :: Document Token -> Path -> Bool
agrees d p = case traversal p of
  Just t -> map focus (select p d) == L.toListOf t d
  Nothing -> False

-------------------------------------------------------------------------------
-- Placement
-------------------------------------------------------------------------------

-- | A document as one line of nested brackets: each node in parentheses,
-- each token as its kind and text. The shape says which node holds which
-- token, which is what the placement rules decide.
shape :: Document Token -> String
shape (Document cs) = "(doc" ++ concatMap kid cs ++ ")"
  where
    kid (Trivia t) = " " ++ tok t
    kid (Node i) = " " ++ item i
    item (ItemField (FieldItem ind name bc colon value)) =
      "(field" ++ toks ind ++ " " ++ tok name ++ toks bc ++ " " ++ tok colon ++ " " ++ val value ++ ")"
    item (ItemSection (SectionItem ind name header body)) =
      "(section" ++ toks ind ++ " " ++ tok name ++ toks header ++ " " ++ bod body ++ ")"
    val (LayoutValue ts) = "(layout" ++ toks ts ++ ")"
    val (BracedValue ts (Braced open inside close after)) = "(braced" ++ toks ts ++ " " ++ tok open ++ toks inside ++ " " ++ tok close ++ toks after ++ ")"
    val (InlineValue ts) = "(inline" ++ toks ts ++ ")"
    bod (LayoutBody cs') = "(layout" ++ concatMap kid cs' ++ ")"
    bod (BracedBody (Braced open cs' close after)) = "(braced " ++ tok open ++ concatMap kid cs' ++ " " ++ tok close ++ toks after ++ ")"
    toks = concatMap ((" " ++) . tok)
    tok (Token k t) = case k of
      Space -> "sp" ++ show (B8.unpack t)
      Newline -> if t == "\n" then "nl" else "nl" ++ show (B8.unpack t)
      Comment -> "c" ++ show (B8.unpack t)
      Bom -> "bom"
      Colon -> ":"
      OpenBrace -> "{"
      CloseBrace -> "}"
      Line -> "l" ++ show (B8.unpack t)
      Name -> show (B8.unpack t)
      ArgName -> show (B8.unpack t)
      ArgString -> show (B8.unpack t)
      ArgOther -> show (B8.unpack t)

-- | A label, an input, and the shape of its document.
data Placed = Placed String B.ByteString String

golden :: Placed -> [String]
golden (Placed label input expected) = case parseDocument input of
  Left e -> ["PLACEMENT " ++ label ++ ": does not parse: " ++ show e]
  Right d
    | actual == expected -> []
    | otherwise ->
        [ "PLACEMENT " ++ label
            ++ "\n  expected: " ++ expected
            ++ "\n  actual:   " ++ actual
        ]
    where
      actual = shape d

placement :: [Placed]
placement =
  [ Placed
      "rule 1: trivia between siblings is the parent's; an item holds its indentation"
      "library -- main\n  a: b\n"
      "(doc (section \"library\" sp\" \" c\"-- main\" (layout nl (field sp\"  \" \"a\" : (layout sp\" \" l\"b\")))) nl)"
  , Placed
      "rule 1: alignment padding is in the value"
      "name:    foo\nversion: 1\n"
      "(doc (field \"name\" : (layout sp\"    \" l\"foo\")) nl (field \"version\" : (layout sp\" \" l\"1\")) nl)"
  , Placed
      "rule 1: a braced section on one line"
      "library { a: b }\n"
      "(doc (section \"library\" sp\" \" (braced { (field sp\" \" \"a\" : (inline sp\" \" l\"b \")) })) nl)"
  , Placed
      "rule 1: a braced item runs to the end of its closing brace's line"
      "library { a: b }  -- c\nname: x\n"
      "(doc (section \"library\" sp\" \" (braced { (field sp\" \" \"a\" : (inline sp\" \" l\"b \")) } sp\"  \" c\"-- c\")) nl (field \"name\" : (layout sp\" \" l\"x\")) nl)"
  , Placed
      "rule 1: comments above an item are the block's, not the item's"
      "-- header\n\nname: foo\n-- about version\nversion: 1\n"
      "(doc c\"-- header\" nl nl (field \"name\" : (layout sp\" \" l\"foo\")) nl c\"-- about version\" nl (field \"version\" : (layout sp\" \" l\"1\")) nl)"
  , Placed
      "rule 1: the whitespace after an empty value is the value's"
      "Extensions:     \nVersion: 1\n"
      "(doc (field \"Extensions\" : (layout sp\"     \")) nl (field \"Version\" : (layout sp\" \" l\"1\")) nl)"
  , Placed
      "rule 1: a header comment on an empty section is the header's"
      "library -- c\nname: foo\n"
      "(doc (section \"library\" sp\" \" c\"-- c\" (layout)) nl (field \"name\" : (layout sp\" \" l\"foo\")) nl)"
  , Placed
      "rule 2: a commented-out value line stays with its field"
      "build-depends:\n    base,\n    text\n    -- , containers\nexposed-modules: Foo\n"
      "(doc (field \"build-depends\" : (layout nl sp\"    \" l\"base,\" nl sp\"    \" l\"text\" nl sp\"    \" c\"-- , containers\")) nl (field \"exposed-modules\" : (layout sp\" \" l\"Foo\")) nl)"
  , Placed
      "rule 2: the innermost block claims first; each takes what is indented past its name"
      "library\n  a:\n    x\n\n    -- c1\n\n  -- c2\n\n-- c3\nb: y"
      "(doc (section \"library\" (layout nl (field sp\"  \" \"a\" : (layout nl sp\"    \" l\"x\" nl nl sp\"    \" c\"-- c1\")) nl nl sp\"  \" c\"-- c2\")) nl nl c\"-- c3\" nl (field \"b\" : (layout sp\" \" l\"y\")))"
  , Placed
      "rule 2: blank lines are claimed only before a claimed comment"
      "a:\n  x\n\nb: y\n"
      "(doc (field \"a\" : (layout nl sp\"  \" l\"x\")) nl nl (field \"b\" : (layout sp\" \" l\"y\")) nl)"
  , Placed
      "rule 2: a comment at the name's own indentation goes to the enclosing block"
      "library\n{\n  a: b\n  -- c\n}\n"
      "(doc (section \"library\" nl (braced { nl (field sp\"  \" \"a\" : (layout sp\" \" l\"b\")) nl sp\"  \" c\"-- c\" nl })) nl)"
  , Placed
      "rule 2: an empty layout section claims the comments under it"
      "library\n  -- nothing yet\nname: foo\n"
      "(doc (section \"library\" (layout nl sp\"  \" c\"-- nothing yet\")) nl (field \"name\" : (layout sp\" \" l\"foo\")) nl)"
  , Placed
      "rule 2: indentation counts a tab as one character: two tabs are not past a's two spaces, but past library's none"
      "library\n  a: x\n\t\t-- c\nb: y\n"
      "(doc (section \"library\" (layout nl (field sp\"  \" \"a\" : (layout sp\" \" l\"x\")) nl sp\"\\t\\t\" c\"-- c\")) nl (field \"b\" : (layout sp\" \" l\"y\")) nl)"
  , Placed
      "rule 2: a final comment line is claimed without a newline after it"
      "a:\n  b\n  -- end"
      "(doc (field \"a\" : (layout nl sp\"  \" l\"b\" nl sp\"  \" c\"-- end\")))"
  , Placed
      "a final comment at column 0 is the document's"
      "a: b\n\n-- end"
      "(doc (field \"a\" : (layout sp\" \" l\"b\")) nl nl c\"-- end\")"
  , Placed
      "an empty file is an empty document"
      ""
      "(doc)"
  , Placed
      "a file of trivia is all the document's"
      "-- only\n\n  "
      "(doc c\"-- only\" nl nl sp\"  \")"
  , Placed
      "the BOM is the first token"
      "\xef\xbb\xbf-- h\nname: x\r\n"
      "(doc bom c\"-- h\" nl (field \"name\" : (layout sp\" \" l\"x\")) nl\"\\r\\n\")"
  , Placed
      "a quoted argument keeps its quotes"
      "flag \"x y\"\n  a: b\r"
      "(doc (section \"flag\" sp\" \" \"\\\"x y\\\"\" (layout nl (field sp\"  \" \"a\" : (layout sp\" \" l\"b\")))) nl\"\\r\")"
  ]

-------------------------------------------------------------------------------
-- Edits
-------------------------------------------------------------------------------

-- | A label, an input, an edit, and what 'editDocument' should return.
data EditCase = EditCase String B.ByteString (Document Token -> Either EditError (Document Token)) (Either EditError B.ByteString)

editGolden :: EditCase -> [String]
editGolden (EditCase label input edit expected)
  | actual == expected = []
  | otherwise =
      [ "EDIT " ++ label
          ++ "\n  expected:\n" ++ showResult expected
          ++ "\n  actual:\n" ++ showResult actual
      ]
  where
    actual = editDocument edit input
    showResult = either show (intercalate "\n" . map ("    | " ++) . lines . B8.unpack)

-- | Infer the document's style, and apply an edit that needs it.
styled :: (Style -> Document Token -> Either EditError (Document Token)) -> Document Token -> Either EditError (Document Token)
styled f doc = f (inferStyle doc) doc

-- | §11: add a line to a field, creating the field if there is none.
addLine :: Style -> B.ByteString -> B.ByteString -> SectionItem Token -> Either EditError (SectionItem Token)
addLine s name line sec
  | null (L.toListOf (L.fieldsNamed name) sec) = insertItem s AfterFields (NewField name [line]) sec
  | otherwise = L.fieldsNamed name (insertValueLine s maxBound line) sec

edits :: [EditCase]
edits =
  [ EditCase
      "§11: inserting a field, aligned, after the fields"
      "test-suite spec\n    type:             exitcode-stdio-1.0\n    main-is:          Spec.hs\n    hs-source-dirs:   test\n\n    if os(windows)\n        ghc-options: -threaded\n"
      (styled $ \s -> L.sectionsNamed "test-suite" ["spec"] (insertItem s AfterFields (NewField "build-depends" ["base"])))
      (Right "test-suite spec\n    type:             exitcode-stdio-1.0\n    main-is:          Spec.hs\n    hs-source-dirs:   test\n    build-depends:    base\n\n    if os(windows)\n        ghc-options: -threaded\n")
  , EditCase
      "§11: deleting a field takes its comment and leaves the next group's"
      "library\n  exposed-modules: Foo\n  -- needed for the JSON instances\n  build-depends: aeson\n\n  -- TODO: drop once we require GHC 9.8\n  other-extensions: TypeAbstractions\n"
      (Right . L.over (L.sectionsNamed "library" []) (deleteItems ((== "build-depends") . itemName)))
      (Right "library\n  exposed-modules: Foo\n\n  -- TODO: drop once we require GHC 9.8\n  other-extensions: TypeAbstractions\n")
  , EditCase
      "§11: deleting the first item keeps a header separated by a blank line"
      "-- Copyright header\n\ncabal-version: 3.0\nname: foo\n"
      (Right . deleteItems ((== "cabal-version") . itemName))
      (Right "-- Copyright header\n\nname: foo\n")
  , EditCase
      "§11: inserting a value line copies its neighbours' indentation"
      "library\n  exposed-modules:\n      Foo\n      Foo.Bar\n"
      (styled $ \s -> (L.sectionsNamed "library" [] . L.fieldsNamed "exposed-modules") (insertValueLine s 2 "Foo.Baz"))
      (Right "library\n  exposed-modules:\n      Foo\n      Foo.Bar\n      Foo.Baz\n")
  , EditCase
      "§11: add a line to an existing field"
      "library\n  exposed-modules:\n      Foo\n  build-depends: base\n"
      (styled $ \s -> L.sectionsNamed "library" [] (addLine s "exposed-modules" "Foo.Baz"))
      (Right "library\n  exposed-modules:\n      Foo\n      Foo.Baz\n  build-depends: base\n")
  , EditCase
      "§11: add a line, creating the field"
      "library\n  exposed-modules:\n      Foo\n  build-depends: base\n"
      (styled $ \s -> L.sectionsNamed "library" [] (addLine s "other-modules" "Foo.Baz"))
      (Right "library\n  exposed-modules:\n      Foo\n  build-depends: base\n  other-modules: Foo.Baz\n")
  , EditCase
      "a new item copies spacing from the nearest item of its kind, never more than the item it goes before"
      "a: 1\n\nb: 2\nif x\n  c: 3\n"
      (styled $ \s -> insertItem s AfterFields (NewField "n" ["4"]))
      (Right "a: 1\n\nb: 2\nn: 4\nif x\n  c: 3\n")
  , EditCase
      "a new last section is separated by a blank line"
      "name: foo\n"
      (styled $ \s -> insertItem s Last (NewSection "library" [] [NewField "exposed-modules" ["Foo", "Bar"]]))
      (Right "name: foo\n\nlibrary\n    exposed-modules:\n        Foo\n        Bar\n")
  , EditCase
      "the last item goes in front of comments that end the block"
      "library\n  build-depends: base\n  -- ghc-options: -Wall\nname: foo\n"
      (styled $ \s -> L.sectionsNamed "library" [] (insertItem s Last (NewField "default-language" ["GHC2021"])))
      (Right "library\n  build-depends: base\n  default-language: GHC2021\n  -- ghc-options: -Wall\nname: foo\n")
  , EditCase
      "inserting at the end of a file without a final newline moves the newline"
      "name: foo"
      (styled $ \s -> insertItem s Last (NewField "version" ["1"]))
      (Right "name: foo\nversion: 1")
  , EditCase
      "deleting the end of a file without a final newline moves it back"
      "name: foo\nversion: 1"
      (Right . deleteItems ((== "version") . itemName))
      (Right "name: foo")
  , EditCase
      "a CRLF file stays CRLF"
      "library\r\n  build-depends: base\r\n"
      (styled $ \s -> L.sectionsNamed "library" [] (insertItem s Last (NewField "ghc-options" ["-Wall", "-O2"])))
      (Right "library\r\n  build-depends: base\r\n  ghc-options:\r\n    -Wall\r\n    -O2\r\n")
  , EditCase
      "a tab-indented file stays tab-indented"
      "library\n\tbuild-depends: base\n"
      (styled $ \s -> L.sectionsNamed "library" [] (insertItem s First (NewField "exposed-modules" ["Foo"])))
      (Right "library\n\texposed-modules: Foo\n\tbuild-depends: base\n")
  , EditCase
      "an empty layout section: its indentation plus the step"
      "library\nname: foo\n"
      (styled $ \s -> L.sectionsNamed "library" [] (insertItem s Last (NewField "exposed-modules" ["Foo"])))
      (Right "library\n    exposed-modules: Foo\nname: foo\n")
  , EditCase
      "inserting after a braced item with trailing spaces on its closing line"
      "library\n  if x {\n    a: b\n  }   \n\nexecutable foo\n  main-is: X\n"
      (styled $ \s -> L.sectionsNamed "library" [] (insertItem s Last (NewField "c" ["d"])))
      (Right "library\n  if x {\n    a: b\n  }   \n  c: d\n\nexecutable foo\n  main-is: X\n")
  , EditCase
      "a braced block written on one line has no layout"
      "library { exposed-modules: Foo }\n"
      (styled $ \s -> L.sectionsNamed "library" [] (insertItem s Last (NewField "build-depends" ["base"])))
      (Left (NoLayout "a braced block written on one line has no layout to copy"))
  , EditCase
      "a braced block with its items on their own lines"
      "library {\n  exposed-modules: Foo\n}\n"
      (styled $ \s -> L.sectionsNamed "library" [] (insertItem s Last (NewField "build-depends" ["base"])))
      (Right "library {\n  exposed-modules: Foo\n  build-depends: base\n}\n")
  , EditCase
      "names are title-cased in a title-cased file"
      "Name: foo\nVersion: 1\n"
      (styled $ \s -> insertItem s Last (NewField "build-type" ["Simple"]))
      (Right "Name: foo\nVersion: 1\nBuild-Type: Simple\n")
  , EditCase
      "setValueLines keeps an inline first line inline"
      "library\n  exposed-modules: Foo\n                   Bar\n  -- end\n"
      (styled $ \s -> (L.sectionsNamed "library" [] . L.fieldsNamed "exposed-modules") (setValueLines s ["A", "B", "C"]))
      (Right "library\n  exposed-modules: A\n                   B\n                   C\n  -- end\n")
  , EditCase
      "filling an empty value keeps the whitespace after the colon as padding"
      "Name:           foo\nExtensions:     \nVersion:        1\n"
      (styled $ \s -> L.fieldsNamed "extensions" (insertValueLine s 0 "CPP"))
      (Right "Name:           foo\nExtensions:     CPP\nVersion:        1\n")
  , EditCase
      "setValueLines to nothing leaves the name and colon"
      "library\n  exposed-modules: Foo\n  build-depends: base\n"
      (styled $ \s -> (L.sectionsNamed "library" [] . L.fieldsNamed "exposed-modules") (setValueLines s []))
      (Right "library\n  exposed-modules:\n  build-depends: base\n")
  , EditCase
      "insertValueLine under a lone inline line aligns with spaces"
      "build-depends: base\n"
      (styled $ \s -> L.fieldsNamed "build-depends" (insertValueLine s 1 ", text"))
      (Right "build-depends: base\n               , text\n")
  , EditCase
      "an inline value takes at most one line"
      "library { exposed-modules: Foo }\n"
      (styled $ \s -> (L.sectionsNamed "library" [] . L.fieldsNamed "exposed-modules") (insertValueLine s 1 "Bar"))
      (Left (NoLayout "an inline value takes at most one line"))
  , EditCase
      "deleteValueLines takes the comment directly above and keeps a separated one"
      "build-depends:\n    base\n\n    -- group\n\n    -- why text\n    , text\n    , containers\n"
      (Right . L.over (L.fieldsNamed "build-depends") (deleteValueLines (== ", text")))
      (Right "build-depends:\n    base\n\n    -- group\n\n    , containers\n")
  , EditCase
      "deleting an inline first line moves the newline to the colon"
      "build-depends: base\n             , text\n"
      (Right . L.over (L.fieldsNamed "build-depends") (deleteValueLines (== "base")))
      (Right "build-depends:\n             , text\n")
  , EditCase
      "setSectionArgs keeps what ends the header line"
      "flag dev -- the flag\n  default: False\n"
      (Right . L.over (L.sectionsNamed "flag" ["dev"]) (setSectionArgs [NewArg ArgName "development"]))
      (Right "flag development -- the flag\n  default: False\n")
  , EditCase
      "setSectionArgs on a section without arguments"
      "library\n  default-language: Haskell2010\n"
      (Right . L.over (L.sectionsNamed "library" []) (setSectionArgs [NewArg ArgString "my lib"]))
      (Right "library \"my lib\"\n  default-language: Haskell2010\n")
  , EditCase
      "deleting an item takes over its line for the item that shared it"
      "library\n  if flag(a) {\n    x: 1\n  } else {\n    x: 2\n  }\n"
      (Right . L.over (L.sectionsNamed "library" []) (deleteItems ((== "if") . itemName)))
      (Right "library\n  else {\n    x: 2\n  }\n")
  , EditCase
      "deleting an item that shares its first line keeps that line's newline, and takes the space before its name"
      "library\n  if flag(a) {\n    x: 1\n  } else {\n    x: 2\n  }\n  y: 3\n"
      (Right . L.over (L.sectionsNamed "library" []) (deleteItems ((== "else") . itemName)))
      (Right "library\n  if flag(a) {\n    x: 1\n  }\n  y: 3\n")
  , EditCase
      "a next item indented further takes the deleted item's indentation"
      "library\n  build-depends:\n    base\n  if flag(a) { x: 1 }\n   else { x: 2 }\n"
      (Right . L.over (L.sectionsNamed "library" []) (deleteItems ((== "if") . itemName)))
      (Right "library\n  build-depends:\n    base\n  else { x: 2 }\n")
  , EditCase
      "a value line that starts with -- is a comment, so the result differs"
      "build-depends: base\n"
      (styled $ \s -> L.fieldsNamed "build-depends" (insertValueLine s 1 "-- text"))
      (Left ResultDiffers)
  , EditCase
      "an argument that does not lex as one token: the result differs"
      ""
      (const . Right $ newDocument defaultStyle [NewSection "if" [NewArg ArgName "os(windows)"] []])
      (Left ResultDiffers)
  , EditCase
      "newDocument"
      ""
      ( const . Right $
          newDocument
            defaultStyle
            [ NewField "cabal-version" ["3.0"]
            , NewField "name" ["foo"]
            , NewSection "library" [] [NewField "exposed-modules" ["Foo", "Bar"], NewSection "if" [NewArg ArgName "true"] [NewField "ghc-options" ["-threaded"]]]
            , Commented ["the tests"] (NewSection "test-suite" [NewArg ArgName "spec"] [NewField "type" ["exitcode-stdio-1.0"]])
            ]
      )
      (Right "cabal-version: 3.0\nname: foo\n\nlibrary\n    exposed-modules:\n        Foo\n        Bar\n\n    if true\n        ghc-options: -threaded\n\n-- the tests\ntest-suite spec\n    type: exitcode-stdio-1.0\n")
  ]

-------------------------------------------------------------------------------
-- Cursors and paths
-------------------------------------------------------------------------------

-- | The document the path and offset cases run on.
sample :: B.ByteString
sample =
  B.concat
    [ "name: foo\n"
    , "-- about the library\n"
    , "library\n"
    , "  exposed-modules: Foo\n"
    , "  build-depends: base\n"
    , "  build-depends: text\n"
    , "  if os(windows)\n"
    , "    build-depends: Win32\n"
    , "\n"
    , "test-suite spec\n"
    , "  type: exitcode-stdio-1.0\n"
    , "  build-depends: base\n"
    ]

-- | What a path prints as, the path, and what it selects: each item's index
-- path and name.
data PathCase = PathCase String Path [([Int], String)]

selection :: [Cursor] -> [([Int], String)]
selection = map (\c -> (indexPath c, B8.unpack (itemName (focus c))))

pathGolden :: B.ByteString -> PathCase -> [String]
pathGolden input (PathCase shown path expected) = case parseDocument input of
  Left e -> ["PATH " ++ shown ++ ": does not parse: " ++ show e]
  Right d ->
    concat
      [ ["PATH " ++ shown ++ " prints as " ++ showPath path | showPath path /= shown]
      , [ "PATH " ++ shown
            ++ "\n  expected: " ++ show expected
            ++ "\n  actual:   " ++ show actual
        | actual /= expected
        ]
      ]
    where
      actual = selection (select path d)

paths :: [PathCase]
paths =
  [ PathCase "/*" (Path [Step Child AnyItem []]) [([0], "name"), ([1], "library"), ([2], "test-suite")]
  , PathCase "/library/build-depends" (Path [Step Child (Named "library") [], Step Child (Named "build-depends") []]) [([1, 1], "build-depends"), ([1, 2], "build-depends")]
  , PathCase "/library/build-depends[1]" (Path [Step Child (Named "library") [], Step Child (Named "build-depends") [At 1]]) [([1, 2], "build-depends")]
  , PathCase "/library/build-depends[last()]" (Path [Step Child (Named "library") [], Step Child (Named "build-depends") [AtLast]]) [([1, 2], "build-depends")]
  , PathCase "/library/build-depends[2]" (Path [Step Child (Named "library") [], Step Child (Named "build-depends") [At 2]]) []
  , PathCase "/descendant::build-depends" (Path [Step Descendant (Named "build-depends") []]) [([1, 1], "build-depends"), ([1, 2], "build-depends"), ([1, 3, 0], "build-depends"), ([2, 1], "build-depends")]
  , PathCase "/descendant::field(build-depends)[0]" (Path [Step Descendant (FieldNamed "build-depends") [At 0]]) [([1, 1], "build-depends")]
  , PathCase "/section()[build-depends]" (Path [Step Child AnySection [Has (Path [Step Child (Named "build-depends") []])]]) [([1], "library"), ([2], "test-suite")]
  , PathCase "/*[args(\"spec\")]" (Path [Step Child AnyItem [Args ["spec"]]]) [([2], "test-suite")]
  , PathCase "/*[args()]" (Path [Step Child AnyItem [Args []]]) [([1], "library")]
  , PathCase "/library/if/parent::*" (Path [Step Child (Named "library") [], Step Child (Named "if") [], Step Parent AnyItem []]) [([1], "library")]
  , PathCase "/library/if/build-depends/ancestor::*" (Path [Step Child (Named "library") [], Step Child (Named "if") [], Step Child (Named "build-depends") [], Step Ancestor AnyItem []]) [([1], "library"), ([1, 3], "if")]
  , PathCase "/library/exposed-modules/following-sibling::*" (Path [Step Child (Named "library") [], Step Child (Named "exposed-modules") [], Step FollowingSibling AnyItem []]) [([1, 1], "build-depends"), ([1, 2], "build-depends"), ([1, 3], "if")]
  , PathCase "/library/if/preceding-sibling::*[last()]" (Path [Step Child (Named "library") [], Step Child (Named "if") [], Step PrecedingSibling AnyItem [AtLast]]) [([1, 2], "build-depends")]
  , PathCase "/library/if/preceding-sibling::*[0]" (Path [Step Child (Named "library") [], Step Child (Named "if") [], Step PrecedingSibling AnyItem [At 0]]) [([1, 0], "exposed-modules")]
  , PathCase "/descendant::*/ancestor::*" (Path [Step Descendant AnyItem [], Step Ancestor AnyItem []]) [([1], "library"), ([1, 3], "if"), ([2], "test-suite")]
  , PathCase "/Library/self::section()" (Path [Step Child (Named "Library") [], Step Self AnySection []]) [([1], "library")]
  , PathCase "/*[?]" (Path [Step Child AnyItem [Where ((== "name") . itemName)]]) [([0], "name")]
  , PathCase "/parent::*" (Path [Step Parent AnyItem []]) []
  , PathCase "/" (Path []) []
  ]

-- | An offset into the sample, and the index path of the item there.
data AtCase = AtCase String Int (Maybe [Int])

atGolden :: B.ByteString -> AtCase -> [String]
atGolden input (AtCase label i expected) = case parseDocument input of
  Left e -> ["CURSOR-AT " ++ label ++ ": does not parse: " ++ show e]
  Right d
    | actual == expected -> []
    | otherwise -> ["CURSOR-AT " ++ label ++ " at " ++ show i ++ ": expected " ++ show expected ++ ", got " ++ show actual]
    where
      actual = indexPath <$> cursorAt i d

ats :: [AtCase]
ats =
  [ AtCase "the first byte" 0 (Just [0])
  , AtCase "inside a value" (B.length "name: f") (Just [0])
  , AtCase "the newline after a top-level item is the document's" (B.length "name: foo") Nothing
  , AtCase "a top-level comment" (B.length "name: foo\n-- about") Nothing
  , AtCase "a section's name" (B.length "name: foo\n-- about the library\n") (Just [1])
  , AtCase "the newline that ends a header line is the body's" (B.length "name: foo\n-- about the library\nlibrary") (Just [1])
  , AtCase "the indentation of a field" (B.length "name: foo\n-- about the library\nlibrary\n") (Just [1, 0])
  , AtCase "a nested field" (B.length "name: foo\n-- about the library\nlibrary\n  exposed-modules: Foo\n  build-depends: base\n  build-depends: text\n  if os(windows)\n    build-") (Just [1, 3, 0])
  , AtCase "the blank line between sections is the document's" (B.length "name: foo\n-- about the library\nlibrary\n  exposed-modules: Foo\n  build-depends: base\n  build-depends: text\n  if os(windows)\n    build-depends: Win32\n") Nothing
  , AtCase "the last byte" (B.length sample - 1) Nothing
  , AtCase "past the end" (B.length sample) Nothing
  ]

-- | A label, an input, an edit through cursors, and what 'editDocument'
-- should return.
data CursorEditCase = CursorEditCase String B.ByteString (Style -> Document Token -> Either EditError (Document Token)) (Either EditError B.ByteString)

cursorEditGolden :: CursorEditCase -> [String]
cursorEditGolden (CursorEditCase label input edit expected)
  | actual == expected = []
  | otherwise =
      [ "CURSOR-EDIT " ++ label
          ++ "\n  expected:\n" ++ showResult expected
          ++ "\n  actual:\n" ++ showResult actual
      ]
  where
    actual = editDocument (styled edit) input
    showResult = either show (intercalate "\n" . map ("    | " ++) . lines . B8.unpack)

-- | The one cursor a path selects, or 'NoLayout' saying which path found
-- nothing: how a caller requires a match.
one :: Path -> Document Token -> Either EditError Cursor
one p d = case select p d of
  c : _ -> Right c
  [] -> Left (NoLayout ("nothing at " ++ showPath p))

-- | 'delete' as an edit, failing when no item is left to focus.
deleted :: Cursor -> Either EditError Cursor
deleted = either (const (Left (NoLayout "no item left"))) Right . delete

-- | Require the focus to be the item with this index path and name.
focusedAt :: [Int] -> B.ByteString -> Cursor -> Either EditError Cursor
focusedAt path name c
  | indexPath c == path && itemName (focus c) == name = Right c
  | otherwise = Left (NoLayout ("focus is " ++ show (indexPath c) ++ " " ++ show (itemName (focus c))))

libraryBuildDepends :: Int -> Path
libraryBuildDepends i = Path [Step Child (Named "library") [], Step Child (Named "build-depends") [At i]]

-- | §15's worked example: add a line to the first field of the name in every
-- @library@ section without arguments, creating the field if there is none, one section at a
-- time.
addLineByCursor :: Style -> B.ByteString -> B.ByteString -> Document Token -> Either EditError (Document Token)
addLineByCursor s name line = go 0
  where
    libraries i = Path [Step Child (SectionNamed "library") [Args [], At i]]
    go i doc = case select (libraries i) doc of
      [] -> Right doc
      lib : _ -> do
        doc' <- fromCursor <$> case selectFrom (Path [Step Child (FieldNamed name) []]) lib of
          f : _ -> modifyField (insertValueLine s maxBound line) f
          [] -> insertLast s (NewField name [line]) lib
        go (i + 1) doc'

cursorEdits :: [CursorEditCase]
cursorEdits =
  [ CursorEditCase
      "insertAfter the second of two fields with one name"
      sample
      (\s d -> fromCursor <$> (one (libraryBuildDepends 1) d >>= insertAfter s (NewField "ghc-options" ["-Wall"])))
      (Right (B8.unlines ["name: foo", "-- about the library", "library", "  exposed-modules: Foo", "  build-depends: base", "  build-depends: text", "  ghc-options: -Wall", "  if os(windows)", "    build-depends: Win32", "", "test-suite spec", "  type: exitcode-stdio-1.0", "  build-depends: base"]))
  , CursorEditCase
      "insertAfter focuses the new item"
      sample
      (\s d -> fromCursor <$> (one (libraryBuildDepends 1) d >>= insertAfter s (NewField "ghc-options" ["-Wall"]) >>= focusedAt [1, 3] "ghc-options"))
      (Right (B8.unlines ["name: foo", "-- about the library", "library", "  exposed-modules: Foo", "  build-depends: base", "  build-depends: text", "  ghc-options: -Wall", "  if os(windows)", "    build-depends: Win32", "", "test-suite spec", "  type: exitcode-stdio-1.0", "  build-depends: base"]))
  , CursorEditCase
      "insertBefore the first field of a section"
      sample
      (\s d -> fromCursor <$> (one (Path [Step Child (Named "test-suite") [], Step Child AnyItem [At 0]]) d >>= insertBefore s (NewField "main-is" ["Spec.hs"])))
      (Right (B8.unlines ["name: foo", "-- about the library", "library", "  exposed-modules: Foo", "  build-depends: base", "  build-depends: text", "  if os(windows)", "    build-depends: Win32", "", "test-suite spec", "  main-is: Spec.hs", "  type: exitcode-stdio-1.0", "  build-depends: base"]))
  , CursorEditCase
      "insertFirst and insertLast into a section"
      sample
      (\s d -> fromCursor <$> (one (Path [Step Child (Named "library") []]) d >>= insertFirst s (NewField "default-language" ["GHC2021"]) >>= maybe (Left (NoLayout "no parent")) Right . up >>= insertLast s (NewField "ghc-options" ["-Wall"])))
      (Right (B8.unlines ["name: foo", "-- about the library", "library", "  default-language: GHC2021", "  exposed-modules: Foo", "  build-depends: base", "  build-depends: text", "  if os(windows)", "    build-depends: Win32", "  ghc-options: -Wall", "", "test-suite spec", "  type: exitcode-stdio-1.0", "  build-depends: base"]))
  , CursorEditCase
      "insertFirst into a field"
      sample
      (\s d -> fromCursor <$> (one (Path [Step Child (Named "name") []]) d >>= insertFirst s (NewField "x" ["y"])))
      (Left (NoLayout "a field has no items"))
  , CursorEditCase
      "delete moves the focus to the following sibling"
      sample
      (\_ d -> fromCursor <$> (one (libraryBuildDepends 0) d >>= deleted >>= focusedAt [1, 1] "build-depends"))
      (Right (B8.unlines ["name: foo", "-- about the library", "library", "  exposed-modules: Foo", "  build-depends: text", "  if os(windows)", "    build-depends: Win32", "", "test-suite spec", "  type: exitcode-stdio-1.0", "  build-depends: base"]))
  , CursorEditCase
      "delete of a last child moves the focus to the preceding sibling, then to the parent"
      sample
      ( \_ d -> do
          c <- one (Path [Step Child (Named "library") [], Step Child (Named "if") [], Step Child AnyItem []]) d
          c' <- deleted c >>= focusedAt [1, 3] "if"
          fromCursor <$> (deleted c' >>= focusedAt [1, 2] "build-depends")
      )
      (Right (B8.unlines ["name: foo", "-- about the library", "library", "  exposed-modules: Foo", "  build-depends: base", "  build-depends: text", "", "test-suite spec", "  type: exitcode-stdio-1.0", "  build-depends: base"]))
  , CursorEditCase
      "delete of the only item gives the document back"
      "name: foo\n"
      (\_ d -> one (Path [Step Child AnyItem []]) d >>= either Right (const (Left (NoLayout "an item is left"))) . delete)
      (Right "")
  , CursorEditCase
      "modifyField on the focus"
      sample
      (\s d -> fromCursor <$> (one (Path [Step Child (Named "library") [], Step Child (Named "exposed-modules") []]) d >>= modifyField (insertValueLine s maxBound "Bar")))
      (Right (B8.unlines ["name: foo", "-- about the library", "library", "  exposed-modules: Foo", "                   Bar", "  build-depends: base", "  build-depends: text", "  if os(windows)", "    build-depends: Win32", "", "test-suite spec", "  type: exitcode-stdio-1.0", "  build-depends: base"]))
  , CursorEditCase
      "§15: add a line, to an existing field in one library and a new one in another"
      "library\n  exposed-modules: Foo\n\nlibrary\n  build-depends: base\n"
      (\s -> addLineByCursor s "exposed-modules" "Bar")
      (Right "library\n  exposed-modules: Foo\n                   Bar\n\nlibrary\n  build-depends: base\n  exposed-modules: Bar\n")
  ]
