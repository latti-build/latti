{-# LANGUAGE TupleSections #-}

-- | Separate module for HTTP actions, using a proxy server if one exists.
module Distribution.Client.HttpUtils (
    configureTransport,
    HttpTransport (..),
    HttpCode,
) where

import Latti.Logger (Logger, logDebug, logWarn)
import Distribution.Pretty (prettyShow)
import Distribution.Utils.Generic

import qualified Control.Exception as Exception
import Latti.Version (lattiVersion)
import Distribution.Simple.Program (
    ConfiguredProgram,
    Program,
    ProgramInvocation (..),
    getProgramInvocationOutput,
    programInvocation,
    programPath,
    simpleProgram,
 )
import Distribution.Simple.Program.Db (
    ProgramDb,
    addKnownPrograms,
    configureAllKnownPrograms,
    emptyProgramDb,
    lookupProgram,
    prependProgramSearchPath,
    requireProgram,
 )
import Distribution.Simple.Program.Run (
    getProgramInvocationOutputAndErrors,
 )
import Distribution.Simple.Utils (
    IOData (..), dieWithException, withTempFile
   )
import Distribution.System (
    buildArch,
    buildOS,
 )
import Distribution.Utils.String (trim)
import Network.Browser (
    browse,
    request,
    setAllowBasicAuth,
    setAuthorityGen,
    setErrHandler,
    setOutHandler,
    setProxy,
    setUserAgent,
 )
import Network.HTTP (
    Header (..),
    HeaderName (..),
    Request (..),
    RequestMethod (..),
    Response (..),
    lookupHeader,
 )
import Network.HTTP.Proxy (Proxy (..), fetchProxy)
import Network.URI (
    URI (..),
    URIAuth (..),
    uriToString,
 )
import System.IO (
    IOMode (ReadMode),
    hClose,
    hGetContents,
    withFile,
 )
import System.IO.Error (
    isDoesNotExistError,
 )

import Control.DeepSeq (force)
import Control.Exception (evaluate)
import Control.Monad (guard, when)
import qualified Data.ByteString.Lazy as LBS
import Data.Char (isSpace)
import qualified Data.Char as Char
import Data.Foldable (toList)
import Data.List (find, isPrefixOf)
import Data.Maybe (fromMaybe, listToMaybe)
import Distribution.Client.Errors
import System.Exit (ExitCode (..))
import Text.Read (readMaybe)

------------------------------------------------------------------------------
-- Utilities for repo url management
--

isHttpsURI :: URI -> Bool
isHttpsURI uri = uriScheme uri == "https:"

------------------------------------------------------------------------------
-- Setting up a HttpTransport
--

newtype HttpTransport = HttpTransport
    { getHttp ::
        Logger ->
        URI ->
        Maybe ETag ->
        FilePath ->
        [Header] ->
        IO (HttpCode, Maybe ETag)
    -- ^ GET a URI, with an optional ETag (to do a conditional fetch),
    -- write the resource to the given file and return the HTTP status code,
    -- and optional ETag.
    }

type HttpCode = Int
type ETag = String

supportedTransports ::
    [ ( String
      , Maybe Program
      , ProgramDb -> Maybe HttpTransport
      )
    ]
supportedTransports =
    [ let prog = simpleProgram "curl"
       in ( "curl"
          , Just prog
          , \db -> curlTransport <$> lookupProgram prog db
          )
    , let prog = simpleProgram "wget"
       in ( "wget"
          , Just prog
          , \db -> wgetTransport <$> lookupProgram prog db
          )
    , let prog = simpleProgram "powershell"
       in ( "powershell"
          , Just prog
          , \db -> powershellTransport <$> lookupProgram prog db
          )
    ,
        ( "plain-http"
        , Nothing
        , \_ -> Just plainHttpTransport
        )
    ]

configureTransport :: Logger -> [FilePath] -> Maybe String -> IO HttpTransport
configureTransport logger extraPath (Just name) =
    -- the user specifically selected a transport by name so we'll try and
    -- configure that one

    case find (\(name', _, _) -> name' == name) supportedTransports of
        Just (_, mprog, mkTrans) -> do
            baseProgDb <- prependProgramSearchPath logger extraPath [] emptyProgramDb
            progdb <- case mprog of
                Nothing -> return emptyProgramDb
                Just prog -> snd <$> requireProgram logger prog baseProgDb
            --      ^^ if it fails, it'll fail here

            return $ fromMaybe (error "configureTransport: failed to make transport") $ mkTrans progdb
        Nothing ->
            dieWithException $ UnknownHttpTransportSpecified name [name' | (name', _, _) <- supportedTransports]
configureTransport logger extraPath Nothing = do
    -- the user hasn't selected a transport, so we'll pick the first one we
    -- can configure successfully

    -- for all the transports except plain-http we need to try and find
    -- their external executable
    baseProgDb <- prependProgramSearchPath logger extraPath [] emptyProgramDb
    progdb <-
        configureAllKnownPrograms logger $
            addKnownPrograms
                [prog | (_, Just prog, _) <- supportedTransports]
                baseProgDb

    let availableTransports =
            [ (name, transport)
            | (name, _, mkTrans) <- supportedTransports
            , transport <- toList (mkTrans progdb)
            ]
    let (name, transport) =
            fromMaybe ("plain-http", plainHttpTransport) (safeHead availableTransports)
    logDebug logger $ "Selected http transport implementation: " ++ name
    return transport

------------------------------------------------------------------------------
-- The HttpTransports based on external programs
--

curlTransport :: ConfiguredProgram -> HttpTransport
curlTransport prog =
    HttpTransport gethttp
  where
    gethttp logger uri etag destPath reqHeaders = do
        withTempFile
            "curl-headers.txt"
            $ \tmpFile tmpHandle -> do
                hClose tmpHandle
                let args =
                        [ show uri
                        , "--output"
                        , destPath
                        , "--location"
                        , "--write-out"
                        , "%{http_code}"
                        , "--user-agent"
                        , userAgent
                        , "--silent"
                        , "--show-error"
                        , "--dump-header"
                        , tmpFile
                        ]
                            ++ concat
                                [ ["--header", "If-None-Match: " ++ t]
                                | t <- toList etag
                                ]
                            ++ concat
                                [ ["--header", show name ++ ": " ++ value]
                                | Header name value <- reqHeaders
                                ]

                resp <-
                    getProgramInvocationOutput logger $
                        addAuthConfig
                            uri
                            (programInvocation prog args)

                withFile tmpFile ReadMode $ \hnd -> do
                    headers <- hGetContents hnd
                    (code, _err, etag') <- parseResponse uri resp headers
                    evaluate $ force (code, etag')

    -- A user and password in the URI's authority go to curl on its standard
    -- input, not on the command line.
    addAuthConfig uri progInvocation = do
        -- all `uriUserInfo` values have '@' as a suffix. drop it.
        let uriDerivedAuth = case uriAuthority uri of
                (Just (URIAuth u _ _)) | not (null u) -> Just $ filter (/= '@') u
                _ -> Nothing
        let authnSchemeArg
                -- When using TLS, we can accept Basic authentication.  Let curl
                -- decide based on the scheme(s) offered by the server.
                | isHttpsURI uri = "--anyauth"
                -- When not using TLS, force Digest scheme
                | otherwise = "--digest"
        case uriDerivedAuth of
            Just up ->
                progInvocation
                    { progInvokeInput =
                        Just . IODataText . unlines $
                            [ authnSchemeArg
                            , "--user " ++ up
                            ]
                    , progInvokeArgs = ["--config", "-"] ++ progInvokeArgs progInvocation
                    }
            Nothing -> progInvocation

    -- on success these curl invocations produces an output like "200"
    -- and on failure it has the server error response first
    parseResponse :: URI -> String -> String -> IO (Int, String, Maybe ETag)
    parseResponse uri resp headers =
        let codeerr =
                case reverse (lines resp) of
                    (codeLine : rerrLines) ->
                        case readMaybe (trim codeLine) of
                            Just i ->
                                let errstr = mkErrstr rerrLines
                                 in Just (i, errstr)
                            Nothing -> Nothing
                    [] -> Nothing

            mkErrstr = unlines . reverse . dropWhile (all isSpace)

            mb_etag :: Maybe ETag
            mb_etag =
                listToMaybe $
                    reverse
                        [ etag
                        | [name, etag] <- map words (lines headers)
                        , isETag name
                        ]
         in case codeerr of
                Just (i, err) -> return (i, err, mb_etag)
                _ -> statusParseFail uri resp

wgetTransport :: ConfiguredProgram -> HttpTransport
wgetTransport prog =
    HttpTransport gethttp
  where
    gethttp logger uri etag destPath reqHeaders = do
        resp <- runWGet logger uri args

        -- wget doesn't support range requests.
        -- so, we not only ignore range request headers,
        -- but we also display a warning message when we see them.
        let hasRangeHeader = any isRangeHeader reqHeaders
            warningMsg =
                "the 'wget' transport currently doesn't support"
                    ++ " range requests, which wastes network bandwidth."
                    ++ " To fix this, set 'http-transport' to 'curl' or"
                    ++ " 'plain-http' in '~/.config/cabal/config'."
                    ++ " Note that the 'plain-http' transport doesn't"
                    ++ " support HTTPS.\n"

        when hasRangeHeader $ logWarn logger warningMsg
        (code, etag') <- parseOutput uri resp
        return (code, etag')
      where
        args =
            [ "--output-document=" ++ destPath
            , "--user-agent=" ++ userAgent
            , "--tries=5"
            , "--timeout=15"
            , "--server-response"
            ]
                ++ concat
                    [ ["--header", "If-None-Match: " ++ t]
                    | t <- toList etag
                    ]
                ++ [ "--header=" ++ show name ++ ": " ++ value
                   | hdr@(Header name value) <- reqHeaders
                   , not (isRangeHeader hdr)
                   ]

        -- wget doesn't support range requests.
        -- so, we ignore range request headers, lest we get errors.
        isRangeHeader :: Header -> Bool
        isRangeHeader (Header HdrRange _) = True
        isRangeHeader _ = False

    runWGet logger uri args = do
        -- We pass the URI via STDIN because it contains the users' credentials
        -- and sensitive data should not be passed via command line arguments.
        let
            invocation =
                (programInvocation prog ("--input-file=-" : args))
                    { progInvokeInput = Just $ IODataText $ uriToString id uri ""
                    }

        -- wget returns its output on stderr rather than stdout
        (_, resp, exitCode) <-
            getProgramInvocationOutputAndErrors
                logger
                invocation
        -- wget returns exit code 8 for server "errors" like "304 not modified"
        if exitCode == ExitSuccess || exitCode == ExitFailure 8
            then return resp
            else dieWithException $ WGetServerError (programPath prog) resp

    -- With the --server-response flag, wget produces output with the full
    -- http server response with all headers, we want to find a line like
    -- "HTTP/1.1 200 OK", but only the last one, since we can have multiple
    -- requests due to redirects.
    parseOutput uri resp =
        let parsedCode =
                listToMaybe
                    [ code
                    | (protocol : codestr : _err) <- map words (reverse (lines resp))
                    , "HTTP/" `isPrefixOf` protocol
                    , code <- toList (readMaybe codestr)
                    ]
            mb_etag :: Maybe ETag
            mb_etag =
                listToMaybe
                    [ etag
                    | [name, etag] <- map words (reverse (lines resp))
                    , isETag name
                    ]
         in case parsedCode of
                Just i -> return (i, mb_etag)
                _ -> statusParseFail uri resp

powershellTransport :: ConfiguredProgram -> HttpTransport
powershellTransport prog =
    HttpTransport gethttp
  where
    gethttp logger uri etag destPath reqHeaders = do
        resp <-
            runPowershellScript logger $
                webclientScript
                    (escape (show uri))
                    ( ("$targetStream = New-Object -TypeName System.IO.FileStream -ArgumentList " ++ escape destPath ++ ", Create")
                        : setupHeaders ((useragentHeader : etagHeader) ++ reqHeaders)
                    )
                    [ "$response = $request.GetResponse()"
                    , "$responseStream = $response.GetResponseStream()"
                    , "$buffer = new-object byte[] 10KB"
                    , "$count = $responseStream.Read($buffer, 0, $buffer.length)"
                    , "while ($count -gt 0)"
                    , "{"
                    , "    $targetStream.Write($buffer, 0, $count)"
                    , "    $count = $responseStream.Read($buffer, 0, $buffer.length)"
                    , "}"
                    , "Write-Host ($response.StatusCode -as [int]);"
                    , "Write-Host $response.GetResponseHeader(\"ETag\").Trim('\"')"
                    ]
                    [ "$targetStream.Flush()"
                    , "$targetStream.Close()"
                    , "$targetStream.Dispose()"
                    , "$responseStream.Dispose()"
                    ]
        parseResponse resp
      where
        parseResponse :: String -> IO (HttpCode, Maybe ETag)
        parseResponse x =
            case lines $ trim x of
                (code : etagv : _) -> (,Just etagv) <$> parseCode code x
                (code : _) -> (,Nothing) <$> parseCode code x
                _ -> statusParseFail uri x
        parseCode :: String -> String -> IO HttpCode
        parseCode code x = case readMaybe code of
            Just i -> return i
            Nothing -> statusParseFail uri x
        etagHeader = [Header HdrIfNoneMatch t | t <- toList etag]

    runPowershellScript logger script = do
        let args =
                [ "-InputFormat"
                , "None"
                , -- the default execution policy doesn't allow running
                  -- unsigned scripts, so we need to tell powershell to bypass it
                  "-ExecutionPolicy"
                , "bypass"
                , "-NoProfile"
                , "-NonInteractive"
                , "-Command"
                , "-"
                ]
        logDebug logger script
        getProgramInvocationOutput
            logger
            (programInvocation prog args)
                { progInvokeInput = Just $ IODataText $ script ++ "\nExit(0);"
                }

    escape = show

    useragentHeader = Header HdrUserAgent userAgent

    setupHeaders headers =
        [ "$request." ++ addHeader name value
        | Header name value <- headers
        ]
      where
        addHeader header value =
            case header of
                HdrAccept -> "Accept = " ++ escape value
                HdrUserAgent -> "UserAgent = " ++ escape value
                HdrConnection -> "Connection = " ++ escape value
                HdrContentLength -> "ContentLength = " ++ escape value
                HdrContentType -> "ContentType = " ++ escape value
                HdrDate -> "Date = " ++ escape value
                HdrExpect -> "Expect = " ++ escape value
                HdrHost -> "Host = " ++ escape value
                HdrIfModifiedSince -> "IfModifiedSince = " ++ escape value
                HdrReferer -> "Referer = " ++ escape value
                HdrTransferEncoding -> "TransferEncoding = " ++ escape value
                HdrRange ->
                    let (start, end) =
                            if "bytes=" `isPrefixOf` value
                                then case break (== '-') value' of
                                    (start', '-' : end') -> (start', end')
                                    _ -> error $ "Could not decode range: " ++ value
                                else error $ "Could not decode range: " ++ value
                        value' = drop 6 value
                     in "AddRange(\"bytes\", " ++ escape start ++ ", " ++ escape end ++ ");"
                name -> "Headers.Add(" ++ escape (show name) ++ "," ++ escape value ++ ");"

    webclientScript uri setup action cleanup =
        unlines
            [ "[Net.ServicePointManager]::SecurityProtocol = \"tls12, tls11, tls\""
            , "$uri = New-Object \"System.Uri\" " ++ uri
            , "$request = [System.Net.HttpWebRequest]::Create($uri)"
            , unlines setup
            , "Try {"
            , unlines (map ("  " ++) action)
            , "} Catch [System.Net.WebException] {"
            , "  $exception = $_.Exception;"
            , "  If ($exception.Status -eq "
                ++ "[System.Net.WebExceptionStatus]::ProtocolError) {"
            , "    $response = $exception.Response -as [System.Net.HttpWebResponse];"
            , "    $reader = new-object "
                ++ "System.IO.StreamReader($response.GetResponseStream());"
            , "    Write-Host ($response.StatusCode -as [int]);"
            , "    Write-Host $reader.ReadToEnd();"
            , "  } Else {"
            , "    Write-Host $exception.Message;"
            , "  }"
            , "} Catch {"
            , "  Write-Host $_.Exception.Message;"
            , "} finally {"
            , unlines (map ("  " ++) cleanup)
            , "}"
            ]

------------------------------------------------------------------------------
-- The builtin plain HttpTransport
--

plainHttpTransport :: HttpTransport
plainHttpTransport =
    HttpTransport gethttp
  where
    gethttp logger uri etag destPath reqHeaders = do
        let req =
                Request
                    { rqURI = uri
                    , rqMethod = GET
                    , rqHeaders =
                        [ Header HdrIfNoneMatch t
                        | t <- toList etag
                        ]
                            ++ reqHeaders
                    , rqBody = LBS.empty
                    }
        (_, resp) <- cabalBrowse logger (request req)
        let code = convertRspCode (rspCode resp)
            etag' = lookupHeader HdrETag (rspHeaders resp)
        -- 206 Partial Content is a normal response to a range request; see #3385.
        when (code == 200 || code == 206)
            $ writeFileAtomic destPath
            $ rspBody resp
        return (code, etag')

    convertRspCode (a, b, c) = a * 100 + b * 10 + c

    cabalBrowse logger act = do
        p <- fixupEmptyProxy <$> fetchProxy True
        Exception.handleJust
            (guard . isDoesNotExistError)
            (const . dieWithException $ Couldn'tEstablishHttpConnection)
            $ browse
            $ do
                setProxy p
                setErrHandler (logWarn logger . ("http error: " ++))
                setOutHandler (logDebug logger)
                setUserAgent userAgent
                setAllowBasicAuth False
                setAuthorityGen (\_ _ -> return Nothing)
                act

    fixupEmptyProxy (Proxy uri _) | null uri = NoProxy
    fixupEmptyProxy p = p

------------------------------------------------------------------------------
-- Common stuff used by multiple transport impls
--

userAgent :: String
userAgent =
    concat
        [ "cabal-install/"
        , prettyShow lattiVersion
        , " ("
        , prettyShow buildOS
        , "; "
        , prettyShow buildArch
        , ")"
        ]

statusParseFail :: URI -> String -> IO a
statusParseFail uri r =
    dieWithException $ StatusParseFail uri r

isETag :: String -> Bool
isETag name = fmap Char.toLower name == "etag:"
