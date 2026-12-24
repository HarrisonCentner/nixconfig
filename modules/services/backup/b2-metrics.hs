{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

{- | Pushes Backblaze B2 bucket sizes and access-log totals to VictoriaMetrics.

B2 delivers access logs hours late, so each log file is counted once, when it
first appears, into counters that persist across runs. A failed push loses
nothing: the next run sends the same totals again.
-}
module Main (main) where

import Control.Monad (unless)
import Data.Aeson ((.:), (.=))
import Data.Aeson qualified as A
import Data.ByteString qualified as BS
import Data.Map.Strict qualified as M
import Data.Maybe (mapMaybe)
import Data.Set qualified as S
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error qualified as TE
import Data.Text.IO qualified as TIO
import Data.Text.Read qualified as TR
import Data.Time.Calendar (Day, addDays)
import Data.Time.Clock (getCurrentTime, utctDay)
import Data.Time.Clock.POSIX (getPOSIXTime)
import Data.Time.Format (defaultTimeLocale, formatTime)
import Options.Applicative qualified as Opt
import System.Directory (doesFileExist, renameFile)
import System.Environment (getEnv, setEnv)
import System.Exit (ExitCode (ExitSuccess), die)
import System.FilePath ((</>))
import Turtle qualified as Tu

data Config = Config
    { keyIdFile :: FilePath
    , appKeyFile :: FilePath
    , logBucket :: T.Text
    , buckets :: [T.Text]
    , stateFile :: FilePath
    , importUrl :: T.Text
    }

data Series = Series
    { bucket :: T.Text
    , operation :: T.Text
    , status :: T.Text
    }
    deriving (Eq, Ord)

data Totals = Totals
    { requests :: Integer
    , bytesSent :: Integer
    }

instance Semigroup Totals where
    Totals r1 b1 <> Totals r2 b2 = Totals (r1 + r2) (b1 + b2)

type Counters = M.Map Series Totals

data State = State
    { seen :: S.Set T.Text
    , counters :: Counters
    }

instance A.ToJSON State where
    toJSON st =
        A.object
            [ "seen" .= seen st
            , "counters"
                .= [ (bucket s, operation s, status s, requests t, bytesSent t)
                   | (s, t) <- M.toList (counters st)
                   ]
            ]

instance A.FromJSON State where
    parseJSON = A.withObject "State" $ \o -> do
        files <- o .: "seen"
        rows <- o .: "counters"
        pure (State files (M.fromList [(Series b op s, Totals r n) | (b, op, s, r, n) <- rows]))

data Size = Size
    { objects :: Integer
    , bytes :: Integer
    }

instance A.FromJSON Size where
    parseJSON = A.withObject "Size" $ \o -> Size <$> o .: "count" <*> o .: "bytes"

loadConfig :: IO Config
loadConfig =
    Config
        <$> getEnv "B2_METRICS_KEY_ID_FILE"
        <*> getEnv "B2_METRICS_APP_KEY_FILE"
        <*> (T.pack <$> getEnv "B2_METRICS_LOG_BUCKET")
        <*> (T.words . T.pack <$> getEnv "B2_METRICS_BUCKETS")
        <*> getEnv "B2_METRICS_STATE_FILE"
        <*> (T.pack <$> getEnv "B2_METRICS_IMPORT_URL")

readSecret :: FilePath -> IO String
readSecret path = do
    exists <- doesFileExist path
    unless exists $ die ("b2-metrics: missing secret: " ++ path)
    value <- T.strip <$> TIO.readFile path
    if T.null value
        then die ("b2-metrics: empty secret: " ++ path)
        else pure (T.unpack value)

run :: T.Text -> [T.Text] -> T.Text -> IO T.Text
run cmd args input = do
    (code, out) <- Tu.procStrict cmd args (Tu.select (Tu.textToLines input))
    case code of
        ExitSuccess -> pure out
        _ -> die ("b2-metrics: " ++ T.unpack cmd ++ " " ++ T.unpack (T.unwords (take 1 args)) ++ " failed")

loadState :: FilePath -> IO State
loadState path = do
    exists <- doesFileExist path
    if exists
        then A.eitherDecodeFileStrict path >>= either (die . ("b2-metrics: bad state: " ++)) pure
        else pure (State S.empty M.empty)

saveState :: FilePath -> State -> IO ()
saveState path st = do
    let partial = path ++ ".partial"
    A.encodeFile partial st
    renameFile partial path

-- | S3 access-log fields: @[..]@ and @".."@ group words.
fields :: T.Text -> [T.Text]
fields line = case T.uncons (T.stripStart line) of
    Nothing -> []
    Just ('[', rest) -> group ']' rest
    Just ('"', rest) -> group '"' rest
    Just _ ->
        let (field, rest) = T.break (== ' ') (T.stripStart line)
         in field : fields rest
  where
    group end rest =
        let (field, after) = T.break (== end) rest
         in field : fields (T.drop 1 after)

parseLine :: T.Text -> Maybe (Series, Totals)
parseLine line = case fields line of
    (_owner : b : _time : _ip : _identity : _request : op : _key : _uri : code : _error : sent : _) ->
        Just (Series b op code, Totals 1 (either (const 0) fst (TR.decimal sent)))
    _ -> Nothing

countLogs :: T.Text -> Counters
countLogs content =
    foldl'
        (\acc (series, totals) -> M.insertWith (<>) series totals acc)
        M.empty
        (mapMaybe parseLine (T.lines content))

-- | How far back late log files are still picked up.
lookbackDays :: Integer
lookbackDays = 7

-- | Layout: @prefix/account/region/bucket/YYYY/MM/DD/file@.
dayFilters :: Day -> [T.Text]
dayFilters today =
    concat
        [ ["--include", T.pack (formatTime defaultTimeLocale "/*/*/*/*/%Y/%m/%d/**" (addDays (negate n) today))]
        | n <- [0 .. lookbackDays]
        ]

ingest :: Config -> State -> IO State
ingest cfg st = do
    today <- utctDay <$> getCurrentTime
    let remote = "b2:" <> logBucket cfg
    listed <- S.fromList . T.lines <$> run "rclone" (["lsf", "-R", "--files-only"] ++ dayFilters today ++ [remote]) ""
    let new = S.toList (listed S.\\ seen st)
    fresh <-
        if null new
            then pure M.empty
            else Tu.with (Tu.mktempdir "/tmp" "b2-metrics") $ \dir -> do
                _ <- run "rclone" ["copy", "--files-from-raw", "-", remote, T.pack dir] (T.intercalate "\n" new)
                M.unionsWith (<>) <$> mapM (fmap countLogs . readLog . (dir </>) . T.unpack) new
    putStrLn ("b2-metrics: " ++ show (length new) ++ " new log files")
    pure (State listed (M.unionWith (<>) (counters st) fresh))
  where
    readLog path = TE.decodeUtf8With TE.lenientDecode <$> BS.readFile path

bucketSize :: T.Text -> IO (T.Text, Size)
bucketSize name = do
    out <- run "rclone" ["size", "--json", "--fast-list", "--b2-versions", "b2:" <> name] ""
    either
        (die . (("b2-metrics: size of " ++ T.unpack name ++ ": ") ++))
        (pure . (,) name)
        (A.eitherDecodeStrict (TE.encodeUtf8 out))

sample :: T.Text -> [(T.Text, T.Text)] -> Integer -> T.Text
sample name labels value =
    name <> "{" <> T.intercalate "," [k <> "=\"" <> escape v <> "\"" | (k, v) <- labels] <> "} " <> T.pack (show value)
  where
    escape = T.replace "\"" "\\\"" . T.replace "\\" "\\\\"

render :: Integer -> [(T.Text, Size)] -> Counters -> T.Text
render now sizes totals =
    T.intercalate "\n" $
        concat
            [ concat
                [ [sample "b2_bucket_bytes" [("bucket", b)] (bytes s), sample "b2_bucket_objects" [("bucket", b)] (objects s)]
                | (b, s) <- sizes
                ]
            , concat
                [ [sample "b2_requests_total" labels (requests t), sample "b2_sent_bytes_total" labels (bytesSent t)]
                | (s, t) <- M.toList totals
                , let labels = [("bucket", bucket s), ("operation", operation s), ("status", status s)]
                ]
            , ["b2_metrics_last_success_timestamp_seconds " <> T.pack (show now)]
            ]

main :: IO ()
main = do
    () <- Opt.execParser (Opt.info (pure () Opt.<**> Opt.helper) (Opt.progDesc "Push Backblaze B2 metrics to VictoriaMetrics"))
    cfg <- loadConfig
    setEnv "RCLONE_CONFIG" "/dev/null"
    setEnv "RCLONE_CONFIG_B2_ACCOUNT" =<< readSecret (keyIdFile cfg)
    setEnv "RCLONE_CONFIG_B2_KEY" =<< readSecret (appKeyFile cfg)
    st <- ingest cfg =<< loadState (stateFile cfg)
    saveState (stateFile cfg) st
    sizes <- mapM bucketSize (buckets cfg)
    now <- floor <$> getPOSIXTime
    _ <-
        run
            "curl"
            ["--fail", "--silent", "--show-error", "--max-time", "30", "--retry", "3", "--data-binary", "@-", importUrl cfg]
            (render now sizes (counters st))
    pure ()
