{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

module Main (main) where

import Control.Lens ((&), (.~))
import Control.Monad (filterM, forM, when)
import Data.Aeson (FromJSON (parseJSON), eitherDecodeStrictText, withObject, (.:))
import Data.List (find)
import Data.Maybe (isJust, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.IO qualified as T
import GitHub.Workflow.Command qualified as GH
import GitHub.Workflow.Command.Annotation.Properties qualified as Annotation
import Options.Applicative qualified as Opt
import System.Exit qualified as Exit
import Text.Printf (printf)
import Turtle ((</>))
import Turtle qualified as Tu

data Options = Options
    { repo :: Text
    , baseSha :: Text
    , snapshotDir :: FilePath
    , baselineDir :: FilePath
    , threshold :: Double
    , hosts :: [Text]
    }

optionsParser :: Opt.Parser Options
optionsParser =
    Options
        <$> Opt.strOption (Opt.long "repo" <> Opt.metavar "OWNER/REPO" <> Opt.help "Repository whose artifacts hold the baselines")
        <*> Opt.strOption (Opt.long "base" <> Opt.metavar "SHA" <> Opt.help "Commit to compare against")
        <*> Opt.strOption
            ( Opt.long "snapshots"
                <> Opt.metavar "DIR"
                <> Opt.value "snapshots"
                <> Opt.showDefault
                <> Opt.help "Directory holding closure-<host>.json for the new revision"
            )
        <*> Opt.strOption
            ( Opt.long "baselines"
                <> Opt.metavar "DIR"
                <> Opt.value "baselines"
                <> Opt.showDefault
                <> Opt.help "Directory to download baseline snapshots into"
            )
        <*> Opt.option
            Opt.auto
            ( Opt.long "threshold"
                <> Opt.metavar "PERCENT"
                <> Opt.value 5
                <> Opt.showDefault
                <> Opt.help "Fail when a closure grows by more than this"
            )
        <*> Opt.some (Opt.strArgument (Opt.metavar "HOST..."))

-- | Closure size in bytes at the baseline, then now.
data Totals = Totals Integer Integer

instance FromJSON Totals where
    parseJSON = withObject "dix diff" $ \o -> Totals <$> o .: "size_old" <*> o .: "size_new"

data Comparison = Comparison
    { baselineSha :: Text
    , totals :: Totals
    , report :: Text
    }

data Outcome
    = NotBuilt
    | NoBaseline
    | Compared Comparison

die :: Text -> IO a
die = Exit.die . T.unpack

capture :: Text -> [Text] -> IO Text
capture cmd args = do
    (code, out, err) <- Tu.procStrictWithErr cmd args Tu.empty
    case code of
        Tu.ExitSuccess -> pure out
        Tu.ExitFailure _ -> die (T.unwords (cmd : args) <> " failed:\n" <> err)

succeeds :: Text -> [Text] -> IO Bool
succeeds cmd args = do
    (code, _, _) <- Tu.procStrictWithErr cmd args Tu.empty
    pure (code == Tu.ExitSuccess)

artifactName :: Text -> Text
artifactName host = "closure-" <> host

snapshotFile :: FilePath -> Text -> FilePath
snapshotFile dir host = dir </> T.unpack (artifactName host <> ".json")

-- | Master runs that uploaded this host's snapshot, newest first, as (run id, commit).
masterSnapshots :: Text -> Text -> IO [(Text, Text)]
masterSnapshots repository host = do
    out <-
        capture
            "gh"
            [ "api"
            , "--paginate"
            , "repos/" <> repository <> "/actions/artifacts?per_page=100&name=" <> artifactName host
            , "--jq"
            , ".artifacts[] | select(.expired | not) | select(.workflow_run.head_branch == \"master\") | \"\\(.workflow_run.id) \\(.workflow_run.head_sha)\""
            ]
    pure [(run, sha) | [run, sha] <- map T.words (T.lines out)]

-- | The base commit's own snapshot, else the newest one from an ancestor of it.
findBaseline :: Text -> [(Text, Text)] -> IO (Maybe (Text, Text))
findBaseline base candidates = case find ((== base) . snd) candidates of
    Just exact -> pure (Just exact)
    Nothing -> listToMaybe <$> filterM (\(_, sha) -> succeeds "git" ["merge-base", "--is-ancestor", sha, base]) candidates

fetchBaseline :: Options -> Text -> IO (Maybe (Text, FilePath))
fetchBaseline opts host
    | T.all (== '0') (baseSha opts) = pure Nothing
    | otherwise = do
        found <- findBaseline (baseSha opts) =<< masterSnapshots (repo opts) host
        forM found $ \(run, sha) -> do
            let dir = baselineDir opts </> T.unpack host
            Tu.mktree dir
            _ <- capture "gh" ["run", "download", run, "--repo", repo opts, "--name", artifactName host, "--dir", T.pack dir]
            pure (sha, snapshotFile dir host)

compareHost :: Options -> Text -> IO Outcome
compareHost opts host = do
    let new = snapshotFile (snapshotDir opts) host
    built <- Tu.testfile new
    if not built
        then pure NotBuilt
        else do
            baseline <- fetchBaseline opts host
            case baseline of
                Nothing -> pure NoBaseline
                Just (sha, old) -> do
                    let paths = map T.pack [old, new]
                    json <- capture "dix" ("diff" : "--output=json" : paths)
                    sizes <- either Exit.die pure (eitherDecodeStrictText json)
                    text <- capture "dix" ("diff" : "--color=never" : paths)
                    let isHeader l = T.null l || T.take 3 l `elem` ["<<<", ">>>"]
                    pure (Compared (Comparison sha sizes (T.unlines (dropWhile isHeader (T.lines text)))))

growth :: Totals -> Double
growth (Totals old new)
    | old == 0 = 0
    | otherwise = 100 * fromIntegral (new - old) / fromIntegral old

tooLarge :: Options -> Outcome -> Bool
tooLarge opts (Compared c) = growth (totals c) > threshold opts
tooLarge _ _ = False

humanSize :: Integer -> Text
humanSize bytes = go (fromIntegral (abs bytes) :: Double) (["B", "KiB", "MiB", "GiB", "TiB"] :: [Text])
  where
    sign = if bytes < 0 then "-" else ""
    go n (unit : rest)
        | n >= 1024 && not (null rest) = go (n / 1024) rest
        | unit == "B" = sign <> T.pack (printf "%.0f %s" n unit)
        | otherwise = sign <> T.pack (printf "%.1f %s" n unit)
    go n [] = sign <> Tu.repr n

signed :: Text -> Text
signed s
    | "-" `T.isPrefixOf` s = s
    | otherwise = "+" <> s

delta :: Totals -> Text
delta (Totals old new) = signed (humanSize (new - old))

percent :: Totals -> Text
percent sizes = signed (T.pack (printf "%.2f%%" (growth sizes)))

row :: Options -> (Text, Outcome) -> Text
row opts (host, outcome) = cells $ case outcome of
    NotBuilt -> [host, "", "", "", "", "", "not built"]
    NoBaseline -> [host, "", "", "", "", "", "no baseline"]
    Compared c@(Comparison _ sizes@(Totals old new) _) ->
        [ host
        , "`" <> T.take 8 (baselineSha c) <> "`"
        , humanSize old
        , humanSize new
        , delta sizes
        , percent sizes
        , if tooLarge opts outcome then "❌" else "✅"
        ]
  where
    cells xs = "| " <> T.intercalate " | " xs <> " |"

details :: (Text, Outcome) -> Text
details (host, Compared c) =
    T.unlines ["<details><summary>" <> host <> "</summary>", "", "```", report c <> "```", "", "</details>"]
details _ = ""

markdown :: Options -> [(Text, Outcome)] -> Text
markdown opts outcomes =
    T.unlines $
        [ "## Closure size"
        , ""
        , T.pack (printf "Base `%s`; fails above +%g%%." (T.take 8 (baseSha opts)) (threshold opts))
        , ""
        , "| Host | Baseline | Old | New | Δ | Δ% | |"
        , "|---|---|--:|--:|--:|--:|---|"
        ]
            ++ map (row opts) outcomes
            ++ [""]
            ++ map details outcomes

annotate :: Options -> (Text, Outcome) -> IO ()
annotate opts (host, outcome) = case outcome of
    NotBuilt -> emit GH.warning "not built"
    NoBaseline -> emit GH.warning "no baseline snapshot found"
    Compared c@(Comparison _ sizes@(Totals old new) _)
        | tooLarge opts outcome -> emit GH.error (change <> T.pack (printf ", over the +%g%% limit" (threshold opts)))
        | otherwise -> emit GH.notice change
      where
        change = T.pack (printf "%s → %s (%s, %s) vs %s" (humanSize old) (humanSize new) (delta sizes) (percent sizes) (T.take 8 (baselineSha c)))
  where
    emit :: (GH.ToCommand a, Annotation.HasProperties a) => (GH.Message -> a) -> Text -> IO ()
    emit level message =
        GH.executeCommand $
            level (GH.Message message)
                & Annotation.annotationProperties .~ Annotation.Properties (Just ("Closure size " <> host)) Nothing

main :: IO ()
main = do
    opts <-
        Opt.execParser
            ( Opt.info
                (optionsParser Opt.<**> Opt.helper)
                ( Opt.progDesc
                    "Compare each host's closure snapshot against the base commit's. \
                    \Under GitHub Actions the table goes to the job summary and each host gets an annotation."
                )
            )
    outcomes <- forM (hosts opts) $ \host -> (,) host <$> compareHost opts host
    summary <- Tu.need "GITHUB_STEP_SUMMARY"
    maybe T.putStr (T.appendFile . T.unpack) summary (markdown opts outcomes)
    inActions <- isJust <$> Tu.need "GITHUB_ACTIONS"
    when inActions $ mapM_ (annotate opts) outcomes
    when (any (tooLarge opts . snd) outcomes) Exit.exitFailure
