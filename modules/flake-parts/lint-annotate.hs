{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

module Main (main) where

import Control.Lens ((&), (.~), (?~))
import Control.Monad (forM, unless, when)
import Data.Aeson (FromJSON (parseJSON), eitherDecodeStrictText, withObject, (.:), (.:?))
import Data.Maybe (fromMaybe, isJust, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.IO qualified as T
import GitHub.Workflow.Command qualified as GH
import GitHub.Workflow.Command.Annotation.Properties qualified as Annotation
import Options.Applicative qualified as Opt
import System.Exit qualified as Exit
import System.IO (stderr)
import Text.Read (readMaybe)
import Turtle qualified as Tu

data Finding = Finding
    { path :: Text
    , line :: Int
    , endLine :: Int
    , column :: Maybe Int
    , title :: Text
    , message :: Text
    }

relative :: Text -> Text
relative p = fromMaybe p (T.stripPrefix "./" p)

die :: Text -> IO a
die = Exit.die . T.unpack

readText :: (Read a) => Text -> Maybe a
readText = readMaybe . T.unpack

-- | Run a linter whose non-zero exit means either findings or a crash; only findings may be silent on stderr.
runLinter :: Text -> [Text] -> (Text -> Either String [Finding]) -> IO [Finding]
runLinter cmd args parse = do
    (code, out, err) <- Tu.procStrictWithErr cmd args Tu.empty
    case parse out of
        Left problem -> die (T.unwords (cmd : args) <> ": " <> T.pack problem <> "\n" <> err)
        Right [] | code /= Tu.ExitSuccess -> die (T.unwords (cmd : args) <> " failed:\n" <> err)
        Right findings -> pure findings

newtype AstGrepMatch = AstGrepMatch Finding

instance FromJSON AstGrepMatch where
    parseJSON = withObject "ast-grep match" $ \o -> do
        file <- o .: "file"
        start <- (.: "start") =<< o .: "range"
        end <- (.: "end") =<< o .: "range"
        startLine <- start .: "line"
        stopLine <- end .: "line"
        col <- start .: "column"
        rule <- o .: "ruleId"
        text <- o .: "message"
        -- ast-grep positions are zero-based
        pure . AstGrepMatch $ Finding (relative file) (startLine + 1) (stopLine + 1) (Just (col + 1)) ("ast-grep: " <> rule) text

astGrep :: Text -> IO [Finding]
astGrep rule =
    runLinter "ast-grep" ["scan", "--rule", rule, "--json=stream", ".", ".github"] $ \out ->
        forM (filter (not . T.null) (T.lines out)) $ \l -> do
            AstGrepMatch finding <- eitherDecodeStrictText l
            pure finding

newtype HlintIdea = HlintIdea Finding

instance FromJSON HlintIdea where
    parseJSON = withObject "hlint idea" $ \o -> do
        file <- o .: "file"
        startLine <- o .: "startLine"
        stopLine <- o .: "endLine"
        col <- o .: "startColumn"
        hint <- o .: "hint"
        replacement <- o .:? "to"
        notes <- o .: "note"
        let suggestion = maybe [] (\to -> ["Why not: " <> T.unwords (T.words to)]) replacement
        pure . HlintIdea $
            Finding (relative file) startLine stopLine (Just col) ("hlint: " <> hint) (if null (suggestion ++ notes) then hint else T.intercalate "\n" (suggestion ++ notes))

hlint :: Text -> IO [Finding]
hlint hints =
    runLinter "hlint" ["--json", "--hint=" <> hints, "."] $ \out -> do
        ideas <- eitherDecodeStrictText out
        pure [finding | HlintIdea finding <- ideas]

-- | One errfmt line: @file>line:col:severity:code:[name] message@.
statixLine :: Text -> Maybe Finding
statixLine l = do
    let (file, located) = T.breakOn ">" l
    rest <- T.stripPrefix ">" located
    case T.splitOn ":" rest of
        (lineText : colText : _ : _ : described) -> do
            n <- readText lineText
            col <- readText colText
            let (name, text) = T.breakOn " " (T.intercalate ":" described)
            pure (Finding (relative file) n n (Just col) ("statix: " <> T.filter (`notElem` ("[]" :: String)) name) (T.drop 1 text))
        _ -> Nothing

statix :: IO [Finding]
statix = runLinter "statix" ["check", "-o", "errfmt", "."] (Right . mapMaybe statixLine . T.lines)

-- | Each hunk @git diff -U0@ reports, as the lines it now spans.
formatDiff :: IO [Finding]
formatDiff = do
    (code, out, err) <- Tu.procStrictWithErr "git" ["diff", "-U0", "--no-color", "--no-ext-diff"] Tu.empty
    when (code /= Tu.ExitSuccess) $ die ("git diff failed:\n" <> err)
    pure (go Nothing (T.lines out))
  where
    go :: Maybe Text -> [Text] -> [Finding]
    go current (l : rest)
        | Just file <- T.stripPrefix "+++ b/" l = go (Just file) rest
        | "+++ " `T.isPrefixOf` l = go Nothing rest
        | "@@ " `T.isPrefixOf` l
        , Just file <- current
        , Just (start, count) <- hunk l =
            Finding file (max 1 start) (max 1 (start + count - 1)) Nothing "nix fmt" "Not formatted; run `nix fmt`." : go current rest
        | otherwise = go current rest
    go _ [] = []
    hunk l = case T.words l of
        (_ : _ : added : _) -> do
            (start, count) <- T.breakOn "," <$> T.stripPrefix "+" added
            (,) <$> readText start <*> maybe (Just 1) readText (T.stripPrefix "," count)
        _ -> Nothing

annotate :: Finding -> IO ()
annotate f =
    GH.executeCommand $
        GH.error (GH.Message (message f))
            & Annotation.annotationProperties
                .~ Annotation.Properties (Just (title f)) (Just location)
  where
    location =
        GH.inFile (GH.File (path f))
            & GH.position
                ?~ ( GH.atLine (GH.Line (fromIntegral (line f)))
                        & GH.extent .~ extent
                   )
    extent
        | endLine f > line f = Just (GH.ToLine (GH.Line (fromIntegral (endLine f))))
        | otherwise = GH.WithinLine . GH.atColumn . GH.Column . fromIntegral <$> column f

plain :: Finding -> Text
plain f = path f <> ":" <> Tu.repr (line f) <> maybe "" ((":" <>) . Tu.repr) (column f) <> ": " <> title f <> ": " <> message f

data Mode = Lint | FormatDiff

modeParser :: Opt.Parser Mode
modeParser =
    Opt.hsubparser
        ( Opt.command "lint" (Opt.info (pure Lint) (Opt.progDesc "Run ast-grep, statix and hlint over the working directory"))
            <> Opt.command "fmt-diff" (Opt.info (pure FormatDiff) (Opt.progDesc "Report the hunks a formatter left in the git working tree"))
        )

requireEnv :: Text -> IO Text
requireEnv name = maybe (die (name <> " is not set")) pure =<< Tu.need name

main :: IO ()
main = do
    mode <-
        Opt.execParser
            ( Opt.info
                (modeParser Opt.<**> Opt.helper)
                (Opt.progDesc "Report lint findings, as GitHub annotations under Actions")
            )
    findings <- case mode of
        Lint -> do
            rules <- filter (not . T.null) . T.splitOn ":" <$> requireEnv "AST_GREP_RULES"
            hints <- requireEnv "HLINT_HINTS"
            astGrepFindings <- concat <$> mapM astGrep rules
            statixFindings <- statix
            hlintFindings <- hlint hints
            pure (astGrepFindings ++ statixFindings ++ hlintFindings)
        FormatDiff -> formatDiff
    inActions <- isJust <$> Tu.need "GITHUB_ACTIONS"
    mapM_ (if inActions then annotate else T.putStrLn . plain) findings
    unless (null findings) $ do
        T.hPutStrLn stderr (Tu.repr (length findings) <> " finding(s)")
        Exit.exitFailure
