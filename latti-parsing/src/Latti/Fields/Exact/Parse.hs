-- |
-- Module      :  Latti.Fields.Exact.Parse
-- License     :  BSD3
--
-- Parse a cabal-style file into a lossless 'Document'.
module Latti.Fields.Exact.Parse
  ( parseDocument
  , ParseError (..)
  ) where

import Data.ByteString (ByteString)
import Latti.Fields.Exact.Syntax (Document, Token)
import Latti.Fields.Grammar (ParseError (..), Parsed (..), parseTree)
import Latti.Fields.SpanTree (toDocument)

-- | Parse a file into a document that 'Latti.Fields.Exact.Syntax.render's
-- back to the same bytes.
--
-- This runs the same grammar as 'Latti.Fields.Parser.readFields', so it fails
-- exactly when 'Latti.Fields.Parser.readFields' fails, with the same error,
-- and otherwise 'Latti.Fields.Exact.Syntax.documentFields' of the result is
-- what 'Latti.Fields.Parser.readFields' returns, without the positions.
parseDocument :: ByteString -> Either ParseError (Document Token)
parseDocument input = do
  Parsed hasBom input' elems _ <- parseTree input
  pure (toDocument hasBom input' elems)
