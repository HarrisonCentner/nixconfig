#!/usr/bin/env runghc
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}
{-# OPTIONS_GHC -Wall -Wincomplete-uni-patterns -Wincomplete-record-updates #-}

{- | Step around blocky (and Mullvad) long enough to clear a captive portal.

@dns-bypass.service@ runs @apply@ on start and @revert@ on stop, so the
bypass ends with the unit's timer, on @dns-bypass off@, or at reboot.
-}
module Main where

import Control.Applicative ((<|>))
import Control.Monad (join, unless, when)
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.IO qualified as T
import Options.Applicative qualified as Opt
import System.Directory (removePathForcibly)
import System.Exit (die)
import System.IO (stderr)
import Text.Read (readMaybe)
import Turtle qualified as Tu

-- What Mullvad looked like before apply, for revert to put back.
data Saved = Saved {connected :: Bool, lockdown :: Bool}
    deriving (Read, Show)

data Probe = Redirect Text | Online | Intercepted | Unreachable

unit, resolved, probeUrl :: Text
unit = "dns-bypass.service"
resolved = "systemd-resolved.service"
probeUrl = "http://detectportal.firefox.com/success.txt"

dropIn, savedFile :: FilePath
dropIn = "/run/systemd/resolved.conf.d/90-dns-bypass.conf"
savedFile = "/run/dns-bypass-mullvad"

whenM :: IO Bool -> IO () -> IO ()
whenM cond act = cond >>= \c -> when c act

-- A failed step must not stop the rest of apply/revert from running.
attempt :: Text -> [Text] -> IO ()
attempt cmd args = do
    code <- Tu.proc cmd args Tu.empty
    unless (code == Tu.ExitSuccess) (warn (T.unwords (cmd : args) <> " failed"))

warn :: Text -> IO ()
warn msg = T.hPutStrLn stderr ("warning: " <> msg)

hasMullvad :: IO Bool
hasMullvad = isJust <$> Tu.which "mullvad"

-- Nothing when the daemon is unreachable. Output that parses to nothing
-- is fatal: guessing could leave lockdown on and the portal blocked.
query :: [Text] -> (Text -> Maybe a) -> IO (Maybe a)
query args parse =
    Tu.procStrict "mullvad" args Tu.empty >>= \case
        (Tu.ExitSuccess, out) -> case parse out of
            Just x -> pure (Just x)
            Nothing -> die ("unrecognised output of mullvad " ++ T.unpack (T.unwords args) ++ ": " ++ T.unpack out)
        _ -> pure Nothing

-- "Blocked:" is a tunnel that wants to be up but errored.
tunnelUp :: Text -> Maybe Bool
tunnelUp out = case T.words out of
    w : _
        | w `elem` ["Connected", "Connecting", "Blocked:"] -> Just True
        | w `elem` ["Disconnected", "Disconnecting"] -> Just False
    _ -> Nothing

lockdownOn :: Text -> Maybe Bool
lockdownOn out = case T.stripPrefix "Block traffic when the VPN is disconnected: " (T.strip out) of
    Just "on" -> Just True
    Just "off" -> Just False
    _ -> Nothing

apply :: IO ()
apply = do
    Tu.mktree (Tu.directory dropIn)
    T.writeFile dropIn "[Resolve]\nDNS=\nDomains=\n"
    attempt "systemctl" ["restart", resolved]
    whenM hasMullvad $ do
        up <- query ["status"] tunnelUp
        locked <- query ["lockdown-mode", "get"] lockdownOn
        case Saved <$> up <*> locked of
            Nothing -> warn "mullvad daemon unreachable; leaving it alone"
            Just saved -> do
                writeFile savedFile (show saved)
                when (lockdown saved) (attempt "mullvad" ["lockdown-mode", "set", "off"])
                when (connected saved) (attempt "mullvad" ["disconnect", "--wait"])

-- resolved restarts before Mullvad reconnects so the tunnel's DNS lands
-- on the restored configuration.
revert :: IO ()
revert = do
    removePathForcibly dropIn
    attempt "systemctl" ["restart", resolved]
    whenM (Tu.testfile savedFile) $ do
        contents <- T.readFile savedFile
        case readMaybe (T.unpack contents) of
            Just saved -> do
                when (lockdown saved) (attempt "mullvad" ["lockdown-mode", "set", "on"])
                when (connected saved) (attempt "mullvad" ["connect"])
            Nothing -> warn ("unreadable " <> T.pack savedFile <> "; Mullvad not restored")
        removePathForcibly savedFile

-- curl appends "\n<redirect_url>" after the body, so the text after the
-- last newline is the redirect target (empty when there was none).
probe :: IO Probe
probe = do
    (code, out) <-
        Tu.procStrict "curl" ["-s", "-m", "3", "--retry", "10", "--retry-delay", "1", "--retry-all-errors", "-w", "\n%{redirect_url}", probeUrl] Tu.empty
    pure $ case (code, T.breakOnEnd "\n" out) of
        (Tu.ExitFailure _, _) -> Unreachable
        (_, (body, ""))
            | T.strip body == "success" -> Online
            | otherwise -> Intercepted
        (_, (_, url)) -> Redirect url

on :: IO ()
on = do
    code <- Tu.proc "systemctl" ["restart", unit] Tu.empty
    unless (code == Tu.ExitSuccess) (Tu.exit code)
    mullvad <- hasMullvad
    T.putStrLn ("blocky" <> (if mullvad then " and mullvad" else "") <> " bypassed; reverts on its own, or run 'dns-bypass off'")
    probe >>= \case
        Redirect url -> openPortal url
        Online -> T.putStrLn "no portal detected; already online"
        Intercepted -> openPortal probeUrl
        Unreachable -> T.putStrLn ("probe failed; try opening " <> probeUrl)

openPortal :: Text -> IO ()
openPortal url = do
    T.putStrLn ("portal: " <> url)
    attempt "xdg-open" [url]

status :: IO ()
status = do
    code <- Tu.proc "systemctl" ["is-active", "--quiet", unit] Tu.empty
    T.putStrLn (if code == Tu.ExitSuccess then "bypassed" else "blocky")

commandParser :: Opt.Parser (IO ())
commandParser =
    Opt.hsubparser
        ( mconcat
            [ Opt.command "on" (Opt.info (pure on) (Opt.progDesc "Bypass blocky and Mullvad, then report the portal address (default)"))
            , Opt.command "off" (Opt.info (pure (Tu.proc "systemctl" ["stop", unit] Tu.empty >>= Tu.exit)) (Opt.progDesc "Restore blocky and Mullvad"))
            , Opt.command "status" (Opt.info (pure status) (Opt.progDesc "Print whether the bypass is active"))
            ]
        )
        <|> Opt.hsubparser
            ( mconcat
                [ Opt.command "apply" (Opt.info (pure apply) (Opt.progDesc "Run by dns-bypass.service"))
                , Opt.command "revert" (Opt.info (pure revert) (Opt.progDesc "Run by dns-bypass.service"))
                , Opt.internal
                ]
            )
        <|> pure on

main :: IO ()
main =
    join $
        Opt.execParser
            ( Opt.info
                (commandParser Opt.<**> Opt.helper)
                (Opt.progDesc "Temporarily resolve via the network's own DNS to get through a captive portal")
            )
