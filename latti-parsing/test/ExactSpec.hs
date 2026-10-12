{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}

-- | Tests of exact printing (@EXACT.md@): the laws on every golden input,
-- golden tests of where each trivia token is placed, one or more per
-- placement rule, and golden tests of edits, starting with the worked
-- examples of §11.
module ExactSpec (exactFailures) where

import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as B8
import Data.Functor (void)
import Data.List (intercalate)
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
      bad = lawFailures ++ goldenFailures ++ editFailures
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
        ++ " edit cases passed; laws checked on "
        ++ show (length inputs)
        ++ " inputs"
    )
  pure bad

-------------------------------------------------------------------------------
-- Laws
-------------------------------------------------------------------------------

-- | Laws 1, 2 and 4 of @EXACT.md@ §12 on one input.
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
      ]

-------------------------------------------------------------------------------
-- Placement
-------------------------------------------------------------------------------

-- | A document as one line of nested brackets: each node in parentheses,
-- each token as its kind and text. The shape says which node holds which
-- token, which is what the placement rules decide.
shape :: Document Token -> String
shape (Document cs) = "(doc" ++ concatMap child cs ++ ")"
  where
    child (Trivia t) = " " ++ tok t
    child (Node i) = " " ++ item i
    item (ItemField (FieldItem ind name bc colon value)) =
      "(field" ++ toks ind ++ " " ++ tok name ++ toks bc ++ " " ++ tok colon ++ " " ++ val value ++ ")"
    item (ItemSection (SectionItem ind name header body)) =
      "(section" ++ toks ind ++ " " ++ tok name ++ toks header ++ " " ++ bod body ++ ")"
    val (LayoutValue ts) = "(layout" ++ toks ts ++ ")"
    val (BracedValue ts (Braced open inside close after)) = "(braced" ++ toks ts ++ " " ++ tok open ++ toks inside ++ " " ++ tok close ++ toks after ++ ")"
    val (InlineValue ts) = "(inline" ++ toks ts ++ ")"
    bod (LayoutBody cs') = "(layout" ++ concatMap child cs' ++ ")"
    bod (BracedBody (Braced open cs' close after)) = "(braced " ++ tok open ++ concatMap child cs' ++ " " ++ tok close ++ toks after ++ ")"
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
