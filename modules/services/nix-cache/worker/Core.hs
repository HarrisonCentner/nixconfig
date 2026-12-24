{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

-- | Every decision the cache Worker makes; glue.js only does I/O.
module Core (Env (..), Request (..), Decision (..), decide, respond) where

import Crypto.Hash.SHA256 (hash, hmac)
import Data.Bits (shiftL, shiftR, xor, (.&.), (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as B
import Data.ByteString.Char8 qualified as C
import Data.Char (isAlphaNum, isAscii, isDigit, isLower, toLower)
import Data.List (find)
import Data.Word (Word8)

data Env = Env
    { endpoint, region, bucket, keyId, appKey :: ByteString
    , readers :: [(ByteString, ByteString)]
    }

data Request = Request
    { now, method, path, authorization, range :: ByteString
    }

type Headers = [(ByteString, ByteString)]

data Decision
    = Respond Int Headers
    | Fetch ByteString Headers

data Object = Object {contentType :: ByteString, zstd :: Bool}

decide :: Env -> Request -> Decision
decide env request@Request{method, path, authorization}
    | not (isReader (readers env) authorization) =
        refuse 401 [("WWW-Authenticate", "Basic realm=\"nix-cache\"")]
    | method `notElem` ["GET", "HEAD"] = refuse 405 [("Allow", "GET, HEAD")]
    | Nothing <- classify path = refuse 404 []
    | otherwise = sign env request

refuse :: Int -> Headers -> Decision
refuse status headers = Respond status (private : headers)

private :: (ByteString, ByteString)
private = ("Cache-Control", "private")

-- | What to answer once B2 has: a rejected key must not look like an empty cache.
respond :: ByteString -> Int -> (Int, Headers)
respond path status = case classify path of
    Just Object{contentType, zstd}
        | status `elem` [200, 206] ->
            ( status
            , private : ("Content-Type", contentType) : [("Content-Encoding", "zstd") | zstd, status == 200]
            )
    _ | status == 404 -> (404, [private])
    _ -> (502, [private])

-- same objects as niks3's IsValidCachePath, minus the landing page and pins
classify :: ByteString -> Maybe Object
classify path = case C.split '/' path of
    ["nix-cache-info"] -> Just (Object "text/x-nix-cache-info" False)
    ["nar", file]
        | (h, ext) <- C.splitAt 52 file
        , isHash 52 h
        , ext `elem` [".nar", ".nar.zst", ".nar.xz", ".nar.bz2"] ->
            Just (Object "application/x-nix-nar" False)
    ["log", file] | Just name <- C.stripSuffix ".drv" file, isName name -> metadata "text/plain"
    ["build-trace-v2", drv, file]
        | (h, rest) <- C.splitAt 32 drv
        , isHash 32 h
        , Just name <- C.stripPrefix "-" rest >>= C.stripSuffix ".drv"
        , isName name
        , Just output <- C.stripSuffix ".doi" file
        , isName output ->
            metadata "application/json"
    "realisations" : rest
        | (algo, digest) <- C.break (== ':') (C.intercalate "/" rest)
        , nonEmpty (\c -> isDigit c || isAscii c && isLower c) algo
        , (drv, output) <- C.break (== '!') (C.drop 1 digest)
        , nonEmpty (\c -> isAlnum c || c `C.elem` "+/=") drv
        , Just name <- C.stripSuffix ".doi" (C.drop 1 output)
        , isName name ->
            metadata "application/json"
    [file]
        | (h, ext) <- C.splitAt 32 file
        , isHash 32 h ->
            case ext of
                ".narinfo" -> metadata "text/x-nix-narinfo"
                ".ls" -> metadata "application/json"
                _ -> Nothing
    _ -> Nothing
  where
    metadata contentType = Just (Object contentType True)
    isHash n h = C.length h == n && C.all (`C.elem` "0123456789abcdfghijklmnpqrsvwxyz") h
    isName = nonEmpty (\c -> isAlnum c || c `C.elem` "+._?=-")
    nonEmpty p s = not (C.null s) && C.all p s

isAlnum :: Char -> Bool
isAlnum c = isAscii c && isAlphaNum c

isReader :: [(ByteString, ByteString)] -> ByteString -> Bool
isReader readers header = case credentials header of
    Just (user, given)
        | Just (_, expected) <- find ((== user) . fst) readers ->
            not (C.null expected) && sameDigest (hash given) (hash expected)
    _ -> False
  where
    sameDigest a b = foldr (\(x, y) acc -> acc .|. (x `xor` y)) 0 (B.zip a b) == (0 :: Word8)

credentials :: ByteString -> Maybe (ByteString, ByteString)
credentials header = do
    let (scheme, rest) = C.splitAt 6 header
    if C.map toLower scheme == "basic " then Just () else Nothing
    (user, rest') <- C.break (== ':') <$> decodeBase64 rest
    (_, password) <- C.uncons rest'
    pure (user, password)

decodeBase64 :: ByteString -> Maybe ByteString
decodeBase64 text
    | C.length text `mod` 4 /= 0 || C.length padding > 2 = Nothing
    | otherwise = B.pack . take (C.length body * 3 `div` 4) . bytes <$> traverse digit (C.unpack body)
  where
    (body, padding) = C.spanEnd (== '=') text
    digit c = fromIntegral <$> C.elemIndex c "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    bytes (a : b : rest) =
        let (c, d, more) = case rest of
                x : y : zs -> (x, y, zs)
                [x] -> (x, 0, [])
                [] -> (0, 0, [])
         in (a `shiftL` 2 .|. b `shiftR` 4) : (b `shiftL` 4 .|. c `shiftR` 2) : (c `shiftL` 6 .|. d) : bytes more
    bytes _ = []

-- | AWS Signature Version 4 with an unsigned payload.
sign :: Env -> Request -> Decision
sign Env{endpoint, region, bucket, keyId, appKey} Request{now, method, path, range} =
    Fetch ("https://" <> endpoint <> uri) $
        [ ("Authorization", "AWS4-HMAC-SHA256 Credential=" <> keyId <> "/" <> scope <> ", SignedHeaders=" <> signed <> ", Signature=" <> signature)
        , ("X-Amz-Content-Sha256", payload)
        , ("X-Amz-Date", now)
        ]
            <> [("Range", range) | not (C.null range)]
  where
    uri = "/" <> bucket <> "/" <> C.concatMap escape path
    day = C.take 8 now
    scope = C.intercalate "/" [day, region, "s3", "aws4_request"]
    signed = "host;x-amz-content-sha256;x-amz-date"
    payload = "UNSIGNED-PAYLOAD"
    canonical =
        C.intercalate
            "\n"
            [method, uri, "", "host:" <> endpoint, "x-amz-content-sha256:" <> payload, "x-amz-date:" <> now, "", signed, payload]
    key = foldl hmac ("AWS4" <> appKey) [day, region, "s3", "aws4_request"]
    signature = hex (hmac key (C.intercalate "\n" ["AWS4-HMAC-SHA256", now, scope, hex (hash canonical)]))
    escape c
        | isAlnum c || c `C.elem` "-._~/" = C.singleton c
        | otherwise = C.cons '%' (C.map toUpperHex (hex (C.singleton c)))
    toUpperHex c = if c >= 'a' then toEnum (fromEnum c - 32) else c

hex :: ByteString -> ByteString
hex = C.concatMap (\c -> let w = fromEnum c in C.pack [nibble (w `shiftR` 4), nibble (w .&. 15)])
  where
    nibble = C.index "0123456789abcdef"
