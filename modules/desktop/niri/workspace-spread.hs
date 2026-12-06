{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

{- | Spread niri's numbered workspaces over whichever monitors are
connected: workspace @k@ lives on monitor @(k - 1) mod n@, counting
the internal panel first and the external ones left to right.

niri has no output event, but a hotplug always creates or migrates
workspaces, so every @WorkspacesChanged@ re-checks the layout and, if
it is off, sends every correction in one batch. While the session is
locked niri drops actions yet still replies @Handled@, and unlocking
emits no event, so a batch is re-checked until the layout holds.
Workspaces are
addressed by id because @niri msg@ parses a numeric reference as a
per-monitor index, never as a name.
-}
module Main (main) where

import Control.Concurrent.Async (race_)
import Control.Concurrent.MVar (MVar, newEmptyMVar, takeMVar, tryPutMVar)
import Control.Exception (bracket)
import Control.Monad (forever, unless, void, when)
import Data.Aeson ((.:), (.:?), (.=))
import Data.Aeson qualified as A
import Data.Aeson.Key qualified as K
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Types (Pair, parseEither)
import Data.ByteString.Char8 qualified as BS
import Data.ByteString.Lazy.Char8 qualified as BL
import Data.Foldable (for_)
import Data.List (find, sort, sortOn)
import Data.Map.Strict qualified as M
import Data.Maybe (isNothing, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Network.Socket (
    Family (AF_UNIX),
    SockAddr (SockAddrUnix),
    SocketType (Stream),
    connect,
    defaultProtocol,
    socket,
    socketToHandle,
 )
import System.Environment (getEnv)
import System.IO (Handle, IOMode (ReadWriteMode), hClose, hFlush)
import System.Timeout (timeout)
import Text.Read (readMaybe)

newtype Monitor = Monitor (Maybe (Int, Int))

instance A.FromJSON Monitor where
    parseJSON = A.withObject "output" $ \o -> do
        logical <- o .:? "logical"
        Monitor <$> traverse (\l -> (,) <$> l .: "x" <*> l .: "y") logical

data Workspace = Workspace
    { wsId :: Int
    , wsIdx :: Int
    , wsName :: Maybe Text
    , wsOutput :: Maybe Text
    , wsActive :: Bool
    , wsFocused :: Bool
    , wsWindow :: Maybe Int
    }

instance A.FromJSON Workspace where
    parseJSON = A.withObject "workspace" $ \o ->
        Workspace
            <$> o .: "id"
            <*> o .: "idx"
            <*> o .:? "name"
            <*> o .:? "output"
            <*> o .: "is_active"
            <*> o .: "is_focused"
            <*> o .:? "active_window_id"

withNiri :: (Handle -> IO a) -> IO a
withNiri = bracket open hClose
  where
    open = do
        path <- getEnv "NIRI_SOCKET"
        sock <- socket AF_UNIX Stream defaultProtocol
        connect sock (SockAddrUnix path)
        socketToHandle sock ReadWriteMode

send :: Handle -> A.Value -> IO ()
send h req = BL.hPutStrLn h (A.encode req) >> hFlush h

receive :: Handle -> IO A.Value
receive h = do
    line <- BS.hGetLine h
    case A.eitherDecodeStrict line >>= parseEither (A.withObject "reply" (.: "Ok")) of
        Right ok -> pure ok
        Left err -> ioError (userError ("niri: " ++ err ++ ": " ++ BS.unpack line))

query :: (A.FromJSON a) => Text -> IO a
query what = do
    reply <- withNiri $ \h -> send h (A.String what) >> receive h
    either (ioError . userError) pure $
        parseEither (A.withObject "reply" (.: K.fromText what)) reply

monitorOrder :: M.Map Text Monitor -> [Text]
monitorOrder outputs =
    map snd . sort $
        [((external, x, y), name) | (name, Monitor (Just (x, y))) <- M.toList outputs, let external = not (internal name)]
  where
    internal name = any (`T.isPrefixOf` name) ["eDP", "LVDS", "DSI"]

{- | Every action that brings the layout in line, or none when it
already is. A moved workspace lands next to the target's active one
and does not become active itself, hence the reorder and the focus
pass; focus ends where it started.
-}
corrections :: [Text] -> [Workspace] -> [A.Value]
corrections [] _ = []
corrections screens workspaces
    | null moves && all (ascending . map wsIdx . residents) screens = []
    | otherwise = moves ++ reorders ++ reveals ++ restore
  where
    numbered =
        sortOn
            fst
            [ (k, ws)
            | ws <- workspaces
            , Just k <- [wsName ws >>= readMaybe . T.unpack]
            , k >= 1
            ]
    home k = listToMaybe (drop ((k - 1) `mod` length screens) screens)
    residents screen = [ws | (k, ws) <- numbered, home k == Just screen]
    arrivals screen = [ws | ws <- residents screen, wsOutput ws /= Just screen]
    ascending idxs = idxs == sort idxs

    moves =
        [ action "MoveWorkspaceToMonitor" ["output" .= screen] ws
        | (k, ws) <- numbered
        , Just screen <- [home k]
        , wsOutput ws /= Just screen
        ]
    reorders =
        [ action "MoveWorkspaceToIndex" ["index" .= i] ws
        | screen <- screens
        , (i, ws) <- zip [1 :: Int ..] (residents screen)
        ]
    reveals =
        [ action "FocusWorkspace" [] first
        | screen <- screens
        , not (null (arrivals screen))
        , not (any wsFocused (arrivals screen))
        , any (showsSpare screen) workspaces
        , first : _ <- [residents screen]
        ]
    showsSpare screen ws =
        wsOutput ws == Just screen && wsActive ws && isNothing (wsName ws) && isNothing (wsWindow ws)
    restore = [action "FocusWorkspace" [] ws | not (null reveals), Just ws <- [find wsFocused workspaces]]

action :: A.Key -> [Pair] -> Workspace -> A.Value
action kind fields ws =
    A.object
        [ "Action"
            .= A.object [kind .= A.object (("reference" .= A.object ["Id" .= wsId ws]) : fields)]
        ]

workspacesChanged :: BS.ByteString -> Bool
workspacesChanged = either (const False) (KM.member "WorkspacesChanged") . decodeObject
  where
    decodeObject = A.eitherDecodeStrict :: BS.ByteString -> Either String A.Object

listen :: MVar () -> IO ()
listen wake = withNiri $ \h -> do
    send h (A.String "EventStream")
    _ <- receive h
    forever $ do
        event <- BS.hGetLine h
        when (workspacesChanged event) . void $ tryPutMVar wake ()

-- the batch's own events arrive with stale payloads, so read the live
-- state instead of the event's
settle :: MVar () -> IO ()
settle wake = do
    batch <- corrections . monitorOrder <$> query "Outputs" <*> query "Workspaces"
    unless (null batch) $ do
        withNiri $ \conn -> for_ batch (\req -> send conn req >> receive conn)
        _ <- timeout retryMicros (takeMVar wake)
        settle wake
  where
    retryMicros = 1000000

main :: IO ()
main = do
    wake <- newEmptyMVar
    listen wake `race_` forever (takeMVar wake >> settle wake)
