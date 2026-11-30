{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Lens ((&), (.~))
import Control.Monad (filterM, forM, when)
import Data.Aeson (FromJSON (parseJSON), eitherDecode, withObject, (.:))
import qualified Data.ByteString.Lazy.Char8 as BL
import Data.List (find, intercalate)
import Data.Maybe (isJust, listToMaybe)
import qualified Data.Text as Text
import qualified GitHub.Workflow.Command as GH
import qualified GitHub.Workflow.Command.Annotation.Properties as Annotation
import qualified Options.Applicative as Opt
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (ExitFailure, ExitSuccess), die, exitFailure)
import System.FilePath ((</>))
import System.Process (readProcessWithExitCode)
import Text.Printf (printf)

data Options = Options
    { repo :: String
    , baseSha :: String
    , snapshotDir :: FilePath
    , baselineDir :: FilePath
    , threshold :: Double
    , hosts :: [String]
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
    { baselineSha :: String
    , totals :: Totals
    , report :: String
    }

data Outcome
    = NotBuilt
    | NoBaseline
    | Compared Comparison

capture :: String -> [String] -> IO String
capture cmd args = do
    (code, out, err) <- readProcessWithExitCode cmd args ""
    case code of
        ExitSuccess -> pure out
        ExitFailure _ -> die (unwords (cmd : args) ++ " failed:\n" ++ err)

succeeds :: String -> [String] -> IO Bool
succeeds cmd args = do
    (code, _, _) <- readProcessWithExitCode cmd args ""
    pure (code == ExitSuccess)

artifactName :: String -> String
artifactName host = "closure-" ++ host

-- | Master runs that uploaded this host's snapshot, newest first, as (run id, commit).
masterSnapshots :: String -> String -> IO [(String, String)]
masterSnapshots repository host = do
    out <-
        capture
            "gh"
            [ "api"
            , "--paginate"
            , "repos/" ++ repository ++ "/actions/artifacts?per_page=100&name=" ++ artifactName host
            , "--jq"
            , ".artifacts[] | select(.expired | not) | select(.workflow_run.head_branch == \"master\") | \"\\(.workflow_run.id) \\(.workflow_run.head_sha)\""
            ]
    pure [(run, sha) | [run, sha] <- map words (lines out)]

-- | The base commit's own snapshot, else the newest one from an ancestor of it.
findBaseline :: String -> [(String, String)] -> IO (Maybe (String, String))
findBaseline base candidates = case find ((== base) . snd) candidates of
    Just exact -> pure (Just exact)
    Nothing -> listToMaybe <$> filterM (\(_, sha) -> succeeds "git" ["merge-base", "--is-ancestor", sha, base]) candidates

fetchBaseline :: Options -> String -> IO (Maybe (String, FilePath))
fetchBaseline opts host
    | all (== '0') (baseSha opts) = pure Nothing
    | otherwise = do
        found <- findBaseline (baseSha opts) =<< masterSnapshots (repo opts) host
        forM found $ \(run, sha) -> do
            let dir = baselineDir opts </> host
            createDirectoryIfMissing True dir
            _ <- capture "gh" ["run", "download", run, "--repo", repo opts, "--name", artifactName host, "--dir", dir]
            pure (sha, dir </> (artifactName host ++ ".json"))

compareHost :: Options -> String -> IO Outcome
compareHost opts host = do
    let new = snapshotDir opts </> (artifactName host ++ ".json")
    built <- doesFileExist new
    if not built
        then pure NotBuilt
        else do
            baseline <- fetchBaseline opts host
            case baseline of
                Nothing -> pure NoBaseline
                Just (sha, old) -> do
                    json <- capture "dix" ["diff", "--output=json", old, new]
                    sizes <- either die pure (eitherDecode (BL.pack json))
                    text <- capture "dix" ["diff", "--color=never", old, new]
                    let isHeader l = null l || take 3 l `elem` ["<<<", ">>>"]
                    pure (Compared (Comparison sha sizes (unlines (dropWhile isHeader (lines text)))))

growth :: Totals -> Double
growth (Totals old new)
    | old == 0 = 0
    | otherwise = 100 * fromIntegral (new - old) / fromIntegral old

tooLarge :: Options -> Outcome -> Bool
tooLarge opts (Compared c) = growth (totals c) > threshold opts
tooLarge _ _ = False

humanSize :: Integer -> String
humanSize bytes = go (fromIntegral (abs bytes) :: Double) (["B", "KiB", "MiB", "GiB", "TiB"] :: [String])
  where
    sign = if bytes < 0 then "-" else ""
    go n (unit : rest)
        | n >= 1024 && not (null rest) = go (n / 1024) rest
        | unit == "B" = sign ++ printf "%.0f %s" n unit
        | otherwise = sign ++ printf "%.1f %s" n unit
    go n [] = sign ++ show n

signed :: String -> String
signed s@('-' : _) = s
signed s = '+' : s

delta :: Totals -> String
delta (Totals old new) = signed (humanSize (new - old))

percent :: Totals -> String
percent sizes = signed (printf "%.2f%%" (growth sizes))

row :: Options -> (String, Outcome) -> String
row opts (host, outcome) = cells $ case outcome of
    NotBuilt -> [host, "", "", "", "", "", "not built"]
    NoBaseline -> [host, "", "", "", "", "", "no baseline"]
    Compared c@(Comparison _ sizes@(Totals old new) _) ->
        [ host
        , "`" ++ take 8 (baselineSha c) ++ "`"
        , humanSize old
        , humanSize new
        , delta sizes
        , percent sizes
        , if tooLarge opts outcome then "❌" else "✅"
        ]
  where
    cells xs = "| " ++ intercalate " | " xs ++ " |"

details :: (String, Outcome) -> String
details (host, Compared c) =
    unlines ["<details><summary>" ++ host ++ "</summary>", "", "```", report c ++ "```", "", "</details>"]
details _ = ""

markdown :: Options -> [(String, Outcome)] -> String
markdown opts outcomes =
    unlines $
        [ "## Closure size"
        , ""
        , printf "Base `%s`; fails above +%g%%." (take 8 (baseSha opts)) (threshold opts)
        , ""
        , "| Host | Baseline | Old | New | Δ | Δ% | |"
        , "|---|---|--:|--:|--:|--:|---|"
        ]
            ++ map (row opts) outcomes
            ++ [""]
            ++ map details outcomes

annotate :: Options -> (String, Outcome) -> IO ()
annotate opts (host, outcome) = case outcome of
    NotBuilt -> emit GH.warning "not built"
    NoBaseline -> emit GH.warning "no baseline snapshot found"
    Compared c@(Comparison _ sizes@(Totals old new) _)
        | tooLarge opts outcome -> emit GH.error (change ++ printf ", over the +%g%% limit" (threshold opts))
        | otherwise -> emit GH.notice change
      where
        change = printf "%s → %s (%s, %s) vs %s" (humanSize old) (humanSize new) (delta sizes) (percent sizes) (take 8 (baselineSha c))
  where
    emit :: (GH.ToCommand a, Annotation.HasProperties a) => (GH.Message -> a) -> String -> IO ()
    emit level message =
        GH.executeCommand $
            level (GH.Message (Text.pack message))
                & Annotation.annotationProperties .~ Annotation.Properties (Just (Text.pack ("Closure size " ++ host))) Nothing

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
    summary <- lookupEnv "GITHUB_STEP_SUMMARY"
    maybe putStr appendFile summary (markdown opts outcomes)
    inActions <- isJust <$> lookupEnv "GITHUB_ACTIONS"
    when inActions $ mapM_ (annotate opts) outcomes
    when (any (tooLarge opts . snd) outcomes) exitFailure
