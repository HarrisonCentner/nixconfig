{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

module Main (main) where

import Core (Decision (..), Env (..), Request (..), decide, respond)
import Data.ByteString (ByteString)
import Data.ByteString.Base64 qualified as Base64
import Data.ByteString.Char8 qualified as C
import Data.Foldable (for_)
import Hedgehog (Gen, Group (..), Property, PropertyT, annotateShow, assert, forAll, property, withTests, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Test.Tasty (defaultMain, testGroup)
import Test.Tasty.Hedgehog (fromGroup)

main :: IO ()
main = defaultMain (testGroup "nix-cache-worker" (map fromGroup [readers', objects, signing, answers]))

readers' :: Group
readers' =
    Group
        "readers"
        [
            ( "each reader's own password works"
            , property $ do
                password <- forAll genPassword
                user <- forAll (Gen.element ["rwzfs", "zylphia", "ci"])
                let vars = env{readers = [(user, password)]}
                status vars request{authorization = basic user password} === fetched
            )
        ,
            ( "any other password is refused"
            , property $ do
                password <- forAll genPassword
                other <- forAll (Gen.filter (/= password) genPassword)
                status env{readers = [("ci", password)]} request{authorization = basic "ci" other} === 401
            )
        ,
            ( "one reader cannot use another's password"
            , once $ status env request{authorization = basic "rwzfs" "zylphia-password"} === 401
            )
        ,
            ( "unknown users are refused"
            , once . for_ ["", "root", "RWZFS", "constructor"] $ \user ->
                status env request{authorization = basic user "rwzfs-password"} === 401
            )
        ,
            ( "an unset password admits nobody"
            , once $ status env{readers = [("ci", "")]} request{authorization = basic "ci" ""} === 401
            )
        ,
            ( "malformed headers are refused"
            , once . for_ ["", "Basic", "Basic ", "Basic %%%", "Basic =", "Basic ====", "Bearer x", "Basic " <> Base64.encode "rwzfs", C.drop 6 (basic "rwzfs" "rwzfs-password")] $ \header ->
                status env request{authorization = header} === 401
            )
        ,
            ( "arbitrary headers are refused"
            , property $ do
                junk <- forAll (Gen.bytes (Range.linear 0 64))
                scheme <- forAll (Gen.element ["", "Basic "])
                status env request{authorization = scheme <> junk} === 401
            )
        ,
            ( "a refusal asks for a password"
            , once $ case decide env request{authorization = ""} of
                Respond _ headers -> lookup "WWW-Authenticate" headers === Just "Basic realm=\"nix-cache\""
                Fetch url _ -> annotateShow url >> assert False
            )
        ,
            ( "the password is checked before the path and method"
            , once $ status env request{authorization = "", method = "PUT", path = "x"} === 401
            )
        ]

objects :: Group
objects =
    Group
        "objects"
        [
            ( "cache objects are fetched"
            , property $ do
                object <- forAll genObject
                status env request{path = object} === fetched
            )
        ,
            ( "nothing else is"
            , once . for_ ["", "index.html", "pins/rwzfs", "nar/x.nar.zst", "nar/../x", "x/" <> narinfo, narinfo <> "/", narinfo <> "x", "e" <> C.drop 1 narinfo, C.drop 1 narinfo, "log/.drv", "log/a/b.drv", "log/a%2Fb.drv"] $ \object ->
                status env request{path = object} === 404
            )
        ,
            ( "only GET and HEAD are allowed"
            , once $ do
                for_ ["GET", "HEAD"] $ \verb -> status env request{method = verb} === fetched
                for_ ["PUT", "POST", "DELETE", "get", ""] $ \verb -> status env request{method = verb} === 405
            )
        ]

signing :: Group
signing =
    Group
        "signing"
        [ -- signatures computed by aws4fetch 1.0.20

            ( "GET matches aws4fetch"
            , once $ signature request === "2a89457ce733bc65c6540016a72efbbcd546d76fc9c1d65329f552d39d4f6163"
            )
        ,
            ( "HEAD of a name with a plus matches aws4fetch"
            , once $
                signature request{method = "HEAD", path = "log/" <> digest <> "-gtk+3-3.24.drv"}
                    === "f7ee15d6d2d67c59b5e338eb60fcfe56b43aa0d44ae708f108c4f11627a0a246"
            )
        ,
            ( "the URL is escaped and stays in the bucket"
            , property $ do
                object <- forAll genObject
                case decide env request{path = object} of
                    Fetch url _ -> case C.stripPrefix "https://s3.us-east-005.backblazeb2.com/hcentner-nix-cache/" url of
                        Just key -> do
                            assert (C.all (`C.elem` "%-._~/ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789") key)
                            C.count '/' key === C.count '/' object
                        Nothing -> annotateShow url >> assert False
                    Respond code _ -> annotateShow code >> assert False
            )
        ,
            ( "a range is passed on only when asked for"
            , once $ do
                lookup "Range" (sent request) === Nothing
                lookup "Range" (sent request{range = "bytes=0-9"}) === Just "bytes=0-9"
            )
        ,
            ( "no password or secret key reaches B2"
            , once . for_ (sent request) $ \(_, value) ->
                for_ ["Basic", "rwzfs-password", "app-key"] $ \secret -> assert (not (secret `C.isInfixOf` value))
            )
        ]

answers :: Group
answers =
    Group
        "answers"
        [
            ( "metadata is labelled as zstd, packages are not"
            , once $ do
                respond narinfo 200 === (200, [private, ("Content-Type", "text/x-nix-narinfo"), ("Content-Encoding", "zstd")])
                respond nar 200 === (200, [private, ("Content-Type", "application/x-nix-nar")])
                respond "nix-cache-info" 200 === (200, [private, ("Content-Type", "text/x-nix-cache-info")])
            )
        ,
            ( "partial content is passed on"
            , once $ respond nar 206 === (206, [private, ("Content-Type", "application/x-nix-nar")])
            )
        ,
            ( "a missing object is a 404"
            , once $ respond narinfo 404 === (404, [private])
            )
        ,
            ( "any other B2 answer is a 502, so a rejected key never looks like an empty cache"
            , property $ do
                code <- forAll (Gen.filter (`notElem` [200, 206, 404]) (Gen.int (Range.linear 100 599)))
                respond narinfo code === (502, [private])
            )
        ]
  where
    private = ("Cache-Control", "private")

once :: PropertyT IO () -> Property
once = withTests 1 . property

env :: Env
env =
    Env
        { endpoint = "s3.us-east-005.backblazeb2.com"
        , region = "us-east-005"
        , bucket = "hcentner-nix-cache"
        , keyId = "key-id"
        , appKey = "app-key"
        , readers = [("rwzfs", "rwzfs-password"), ("zylphia", "zylphia-password"), ("ci", "ci-password")]
        }

request :: Request
request =
    Request
        { now = "20261224T160000Z"
        , method = "GET"
        , path = narinfo
        , authorization = basic "rwzfs" "rwzfs-password"
        , range = ""
        }

digest, narinfo, nar :: ByteString
digest = "0123456789abcdfghijklmnpqrsvwxyz"
narinfo = digest <> ".narinfo"
nar = "nar/" <> digest <> C.take 20 digest <> ".nar.zst"

basic :: ByteString -> ByteString -> ByteString
basic user password = "Basic " <> Base64.encode (user <> ":" <> password)

-- | The status of a refusal, or 'fetched'.
status :: Env -> Request -> Int
status vars req = case decide vars req of
    Respond code _ -> code
    Fetch _ _ -> fetched

fetched :: Int
fetched = 0

sent :: Request -> [(ByteString, ByteString)]
sent req = case decide env req of
    Respond _ _ -> []
    Fetch _ headers -> headers

signature :: Request -> ByteString
signature = maybe "" (C.takeWhileEnd (/= '=')) . lookup "Authorization" . sent

genPassword :: Gen ByteString
genPassword = Gen.utf8 (Range.linear 1 64) (Gen.enum '!' '~')

genObject :: Gen ByteString
genObject = do
    hash32 <- genHash 32
    hash52 <- genHash 52
    name <- genName
    output <- genName
    ext <- Gen.element ["", ".zst", ".xz", ".bz2"]
    Gen.element
        [ "nix-cache-info"
        , hash32 <> ".narinfo"
        , hash32 <> ".ls"
        , "nar/" <> hash52 <> ".nar" <> ext
        , "log/" <> name <> ".drv"
        , "realisations/sha256:" <> hash52 <> "!" <> output <> ".doi"
        , "build-trace-v2/" <> hash32 <> "-" <> name <> ".drv/" <> output <> ".doi"
        ]
  where
    genHash n = C.pack <$> Gen.list (Range.singleton n) (Gen.element (C.unpack digest))
    genName = C.pack <$> Gen.list (Range.linear 1 40) (Gen.element (['a' .. 'z'] <> ['A' .. 'Z'] <> ['0' .. '9'] <> "+._?=-"))
