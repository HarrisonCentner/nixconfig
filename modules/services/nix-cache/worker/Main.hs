{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards #-}
{-# LANGUAGE StrictData #-}

-- | Core's functions as WebAssembly exports, with newline-separated fields.
module Main (main) where

import Core (Decision (..), Env (..), Request (..), decide, respond)
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as C
import GHC.Wasm.Prim (JSString (..), fromJSString, toJSString)

foreign export javascript "decide sync" decideJs :: JSString -> IO JSString
foreign export javascript "respond sync" respondJs :: JSString -> Int -> IO JSString

decideJs :: JSString -> IO JSString
decideJs input = pure . output $ case C.split '\n' (C.pack (fromJSString input)) of
    [now, method, path, authorization, range, endpoint, region, bucket, keyId, appKey, rwzfs, zylphia, ci] ->
        case decide
            Env{readers = [("rwzfs", rwzfs), ("zylphia", zylphia), ("ci", ci)], ..}
            Request{..} of
            Respond status headers -> ("", C.pack (show status), headers)
            Fetch url headers -> (url, "", headers)
    _ -> ("", "500", [])
  where
    output (url, status, headers) = render (url : status : pairs headers)

respondJs :: JSString -> Int -> IO JSString
respondJs path status =
    let (code, headers) = respond (C.pack (fromJSString path)) status
     in pure (render (C.pack (show code) : pairs headers))

pairs :: [(ByteString, ByteString)] -> [ByteString]
pairs = concatMap (\(k, v) -> [k, v])

render :: [ByteString] -> JSString
render = toJSString . C.unpack . C.intercalate "\n"

main :: IO ()
main = pure ()
