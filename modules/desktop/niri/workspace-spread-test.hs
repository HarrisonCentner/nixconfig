{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

{- | A niri stand-in with two monitors and every workspace on the first.
It drops the actions of the first two seconds, as a locked session
does, and never emits a second event, so only a retry can fix the layout.
-}
module Main (main) where

import Control.Concurrent (forkIO, threadDelay)
import Control.Concurrent.MVar (MVar, modifyMVar_, newMVar, readMVar)
import Control.Monad (forever, unless, void, when)
import Data.Aeson ((.:), (.:?), (.=))
import Data.Aeson qualified as A
import Data.Aeson.Types (Parser, parseMaybe)
import Data.ByteString.Char8 qualified as BS
import Data.ByteString.Lazy.Char8 qualified as BL
import Data.List (partition)
import Data.Maybe (fromMaybe)
import Network.Socket (
    Family (AF_UNIX),
    SockAddr (SockAddrUnix),
    SocketType (Stream),
    accept,
    bind,
    defaultProtocol,
    listen,
    socket,
    socketToHandle,
 )
import System.Environment (getEnv)
import System.Exit (die)
import System.IO (Handle, IOMode (ReadWriteMode), hFlush, hIsEOF)
import System.Timeout (timeout)

data State = State {locked :: Bool, dropped :: Int, left :: [Int], right :: [Int]}

-- workspace ids equal their names, and 1 stays focused
act :: A.Value -> State -> State
act req s
    | locked s = s{dropped = dropped s + 1}
    | otherwise = fromMaybe s (parseMaybe parser req)
  where
    parser :: A.Value -> Parser State
    parser = A.withObject "request" $ \o -> do
        kinds <- o .: "Action"
        case kinds of
            Fields (Just (Move k out)) _ -> pure (move k out)
            Fields _ (Just (Index k i)) -> pure s{left = place k i (left s), right = place k i (right s)}
            _ -> pure s
    move k out =
        let (l, r) = (filter (/= k) (left s), filter (/= k) (right s))
         in if out == ("eDP-1" :: String) then s{left = l ++ [k], right = r} else s{left = l, right = r ++ [k]}
    place k i ws = case partition (== k) ws of
        ([], _) -> ws
        (_, rest) -> let (a, b) = splitAt (i - 1) rest in a ++ [k] ++ b

data Move = Move Int String
data Index = Index Int Int
data Fields = Fields (Maybe Move) (Maybe Index)

instance A.FromJSON Move where
    parseJSON = A.withObject "move" $ \o -> Move <$> (o .: "reference" >>= (.: "Id")) <*> o .: "output"

instance A.FromJSON Index where
    parseJSON = A.withObject "index" $ \o -> Index <$> (o .: "reference" >>= (.: "Id")) <*> o .: "index"

instance A.FromJSON Fields where
    parseJSON = A.withObject "action" $ \o ->
        Fields <$> o .:? "MoveWorkspaceToMonitor" <*> o .:? "MoveWorkspaceToIndex"

workspaces :: State -> A.Value
workspaces s = A.toJSON (on "eDP-1" (left s) ++ on "DP-1" (right s))
  where
    on :: String -> [Int] -> [A.Value]
    on out ks =
        [ A.object
            [ "id" .= k
            , "idx" .= i
            , "name" .= show k
            , "output" .= out
            , "is_active" .= (i == 1)
            , "is_focused" .= (k == 1)
            , "active_window_id" .= A.Null
            ]
        | (i, k) <- zip [1 :: Int ..] ks
        ]

outputs :: A.Value
outputs = A.object ["eDP-1" .= at 0, "DP-1" .= at 1920]
  where
    at :: Int -> A.Value
    at x = A.object ["logical" .= A.object ["x" .= x, "y" .= (0 :: Int)]]

serve :: MVar State -> Handle -> IO ()
serve state h = whileOpen $ do
    line <- BS.hGetLine h
    case A.decodeStrict line of
        Just (A.String "EventStream") -> do
            ok (A.String "Handled")
            s <- readMVar state
            reply (A.object ["WorkspacesChanged" .= A.object ["workspaces" .= workspaces s]])
        Just (A.String "Outputs") -> ok (A.object ["Outputs" .= outputs])
        Just (A.String "Workspaces") -> do
            s <- readMVar state
            ok (A.object ["Workspaces" .= workspaces s])
        Just req -> modifyMVar_ state (pure . act req) >> ok (A.String "Handled")
        Nothing -> die ("unparsable request: " ++ BS.unpack line)
  where
    whileOpen step = hIsEOF h >>= \eof -> unless eof (step >> whileOpen step)
    ok v = reply (A.object ["Ok" .= v])
    reply v = BL.hPutStrLn h (A.encode v) >> hFlush h

main :: IO ()
main = do
    path <- getEnv "NIRI_SOCKET"
    state <- newMVar State{locked = True, dropped = 0, left = [1 .. 9], right = []}
    sock <- socket AF_UNIX Stream defaultProtocol
    bind sock (SockAddrUnix path)
    listen sock 8
    void . forkIO . forever $ do
        (conn, _) <- accept sock
        h <- socketToHandle conn ReadWriteMode
        forkIO (serve state h)

    threadDelay 2000000
    before <- readMVar state
    when (dropped before == 0) $ die "no correction was attempted while locked"
    modifyMVar_ state (\s -> pure s{locked = False})

    settled <- timeout 10000000 (untilSpread state)
    unless (settled == Just ()) $ do
        s <- readMVar state
        die ("still wrong after unlock: " ++ show (left s, right s))

untilSpread :: MVar State -> IO ()
untilSpread state = do
    s <- readMVar state
    unless ((left s, right s) == ([1, 3 .. 9], [2, 4 .. 8])) $
        threadDelay 100000 >> untilSpread state
