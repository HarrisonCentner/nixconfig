{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

{- | List an AI agent's recent sessions, newest first, with their title and
how long ago they were last written to. Each agent jail exposes this as its
@ls@ subcommand, e.g. @claudius ls@.
-}
module Main (main) where

import Control.Applicative ((<|>))
import Control.Monad (forM)
import Data.Aeson (Value, decodeStrict, withObject, (.:), (.:?))
import Data.Aeson.Types (Parser, parseMaybe)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BC
import Data.Char (isAlphaNum)
import Data.List (nubBy, sortOn)
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
import Data.Ord (Down (Down))
import Data.Text qualified as T
import Data.Text.IO qualified as TIO
import Data.Time (UTCTime, diffUTCTime, getCurrentTime)
import Options.Applicative qualified as Opt
import System.Directory (
    canonicalizePath,
    doesDirectoryExist,
    getCurrentDirectory,
    getHomeDirectory,
    getModificationTime,
    listDirectory,
 )
import System.FilePath (takeBaseName, takeExtension, (</>))

data Agent = Claude

data Options = Options
    { optAgent :: Agent
    , optAll :: Bool
    , optCount :: Int
    }

options :: Opt.Parser Options
options =
    Options
        <$> Opt.option
            (Opt.maybeReader agentNamed)
            ( mconcat
                [ Opt.long "agent"
                , Opt.metavar "AGENT"
                , Opt.help "Agent whose sessions to list: claude"
                , Opt.completeWith ["claude"]
                , Opt.internal
                ]
            )
        <*> Opt.switch
            ( mconcat
                [ Opt.long "all"
                , Opt.short 'a'
                , Opt.help "List sessions from every directory, not just this one"
                ]
            )
        <*> Opt.option
            Opt.auto
            ( mconcat
                [ Opt.long "count"
                , Opt.short 'n'
                , Opt.metavar "N"
                , Opt.value 15
                , Opt.showDefault
                , Opt.help "Number of sessions to show"
                ]
            )

agentNamed :: String -> Maybe Agent
agentNamed = \case
    "claude" -> Just Claude
    _ -> Nothing

data Session = Session
    { sessId :: String
    , sessTime :: UTCTime
    , sessCwd :: Maybe T.Text
    , sessTitle :: T.Text
    }

{- | Where an agent keeps its transcripts and how to read one. 'candidates'
may narrow to a directory's sessions as an optimisation; 'main' still
filters parsed sessions by cwd.
-}
data Backend = Backend
    { candidates :: FilePath -> Maybe FilePath -> IO [FilePath]
    , parse :: FilePath -> UTCTime -> IO (Maybe Session)
    }

backend :: Agent -> Backend
backend = \case
    Claude -> Backend claudeCandidates claudeSession

main :: IO ()
main = do
    opts <-
        Opt.execParser $
            Opt.info
                (Opt.helper <*> options)
                (Opt.fullDesc <> Opt.progDesc "List recent agent sessions")
    home <- getHomeDirectory
    cwd <- getCurrentDirectory
    let Backend{candidates, parse} = backend (optAgent opts)
        scope = if optAll opts then Nothing else Just cwd
        inScope sess = all (\d -> sessCwd sess == Just (T.pack d)) scope
    files <- candidates home scope
    stamped <- forM files $ \f -> (,) <$> canonicalizePath f <*> getModificationTime f
    let newest = sortOn (Down . snd) (nubBy (\a b -> fst a == fst b) stamped)
    sessions <- collect (optCount opts) (\(f, t) -> (>>= keep inScope) <$> parse f t) newest
    now <- getCurrentTime
    mapM_ (TIO.putStrLn . render home (optAll opts) now) sessions
  where
    keep p x = if p x then Just x else Nothing

collect :: Int -> (a -> IO (Maybe b)) -> [a] -> IO [b]
collect n f xs
    | n <= 0 = pure []
    | otherwise = case xs of
        [] -> pure []
        x : rest ->
            f x >>= \case
                Just y -> (y :) <$> collect (n - 1) f rest
                Nothing -> collect n f rest

jsonlIn :: FilePath -> IO [FilePath]
jsonlIn dir = do
    exists <- doesDirectoryExist dir
    if exists
        then map (dir </>) . filter ((== ".jsonl") . takeExtension) <$> listDirectory dir
        else pure []

-- Claude Code names a project directory after its cwd with every
-- non-alphanumeric character replaced by '-'.
claudeCandidates :: FilePath -> Maybe FilePath -> IO [FilePath]
claudeCandidates home scope = do
    let projects = home </> ".claude" </> "projects"
    dirs <- case scope of
        Just cwd -> pure [projects </> map (\c -> if isAlphaNum c then c else '-') cwd]
        Nothing -> map (projects </>) <$> listDirectory projects
    concat <$> mapM jsonlIn dirs

data Meta = Meta
    { metaCustom :: Maybe T.Text
    , metaAi :: Maybe T.Text
    , metaSummary :: Maybe T.Text
    , metaPrompt :: Maybe T.Text
    , metaCwd :: Maybe T.Text
    }

-- Only lines whose type marker matches are decoded; transcripts run to
-- megabytes of tool output.
claudeSession :: FilePath -> UTCTime -> IO (Maybe Session)
claudeSession path time = do
    contents <- BS.readFile path
    let meta = foldl step (Meta Nothing Nothing Nothing Nothing Nothing) (BC.lines contents)
        title =
            listToMaybe . mapMaybe (>>= nonEmpty) $
                [metaCustom meta, metaAi meta, metaSummary meta, metaPrompt meta]
    -- sessions holding only local slash commands have no title or prompt
    pure $
        ( \t ->
            Session
                { sessId = takeBaseName path
                , sessTime = time
                , sessCwd = metaCwd meta
                , sessTitle = t
                }
        )
            <$> title
  where
    nonEmpty t = let s = T.strip t in if T.null s then Nothing else Just s
    field key line = decodeStrict line >>= parseMaybe (withObject "entry" (.: key) :: Value -> Parser T.Text)
    hasType ty = BS.isInfixOf ("\"type\":\"" <> ty <> "\"")
    pick old new = new <|> old
    step m line
        | hasType "custom-title" line = m{metaCustom = pick (metaCustom m) (field "customTitle" line)}
        | hasType "ai-title" line = m{metaAi = pick (metaAi m) (field "aiTitle" line)}
        | hasType "summary" line = m{metaSummary = pick (metaSummary m) (field "summary" line)}
        | hasType "last-prompt" line = m{metaPrompt = pick (metaPrompt m) (field "lastPrompt" line)}
        | hasType "user" line = m{metaCwd = metaCwd m <|> (decodeStrict line >>= parseMaybe cwdOf)}
        | otherwise = m
    cwdOf :: Value -> Parser T.Text
    cwdOf = withObject "entry" $ \o -> o .:? "cwd" >>= maybe (fail "no cwd") pure

render :: FilePath -> Bool -> UTCTime -> Session -> T.Text
render home showCwd now s =
    T.intercalate "  " $
        [T.justifyRight 4 ' ' (age (diffUTCTime now (sessTime s))), T.pack (sessId s)]
            ++ [T.justifyLeft 32 ' ' (truncateTo 32 (tilde (fromMaybe "?" (sessCwd s)))) | showCwd]
            ++ [truncateTo 80 (T.unwords (T.words (sessTitle s)))]
  where
    homeT = T.pack home
    tilde p = maybe p ("~" <>) (T.stripPrefix homeT p)
    truncateTo n t = if T.length t > n then T.take (n - 1) t <> "…" else t
    age d =
        let secs = floor d :: Integer
            units = [(604800, "w"), (86400, "d"), (3600, "h"), (60, "m")]
         in case [T.pack (show (secs `div` u)) <> l | (u, l) <- units, secs >= u] of
                a : _ -> a
                [] -> "now"
