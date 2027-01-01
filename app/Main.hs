{-# LANGUAGE OverloadedStrings #-}

-- | A downstream application. Both the synthetic and network paths use the
-- public client, with the same page rendering and stream callback.
module Main (main) where

import Control.Monad (forM_, when)
import qualified Data.ByteString.Char8 as BS
import Data.IORef (modifyIORef', newIORef, readIORef)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import System.Environment (getArgs, lookupEnv)
import System.Exit (die)
import System.IO (BufferMode (LineBuffering), hSetBuffering, stdout)
import Text.Printf (printf)

import Alpaca.Client
import Alpaca.MarketData.Common
import Alpaca.MarketData.Crypto (CryptoLocation (Us))
import Alpaca.MarketData.Stocks (StockFeed (Iex))
import qualified Alpaca.Streaming.Events as Stream
import Paths_alpaca_market_data_demo (getDataFileName)
import Rehearsal (rehearse)

-- | With no arguments or @--offline@, replay packaged bars and one reconnect.
-- @--rehearse@ selects synthetic scenarios. Only explicit live modes open a
-- connection. Invalid arguments and failed operations exit unsuccessfully.
main :: IO ()
main = do
  hSetBuffering stdout LineBuffering
  args <- getArgs
  case args of
    [] -> offline
    ["--offline"] -> offline
    ["--rehearse"] -> rehearse Nothing
    ["--rehearse", selection] -> rehearse (Just selection)
    ["--live-crypto"] -> do
      putStrLn "Alpaca | Public BTC/USD history"
      history <- newHistoryClient Nothing
      fetchBars history 2 (CryptoBars Us (query ["BTC/USD"] 3) (Minutes 1)) >>= printHistory
    ["--live-stocks"] -> do
      credentials <- loadCredentials
      putStrLn "Alpaca | IEX stock history"
      history <- newHistoryClient (Just credentials)
      fetchBars history 2 stocks >>= printHistory
    ["--live-test"] -> do
      credentials <- loadCredentials
      putStrLn "Alpaca | FAKEPACA test stream | Waiting for one minute bar"
      showStream 1 (streamBars credentials StreamTest ["FAKEPACA"] 1)
    ["--help"] -> putStr usage
    _ -> die usage

usage :: String
usage = unlines
  [ "Usage: alpaca-market-data-demo [--offline | --live-crypto | --live-stocks | --live-test]"
  , "       alpaca-market-data-demo --rehearse [scenario prefix]"
  , "  --rehearse     Check the synthetic REST, SSE and WebSocket scenarios"
  , "  --offline      Replay synthetic stock history and a reconnect (default)"
  , "  --live-crypto  Fetch public BTC/USD history without credentials"
  , "  --live-stocks  Fetch IEX stock history using Alpaca credentials"
  , "  --live-test    Subscribe to FAKEPACA using Alpaca credentials"
  , "Set APCA_API_KEY_ID and APCA_API_SECRET_KEY only for --live-stocks and --live-test."
  ]

loadCredentials :: IO Credentials
loadCredentials = do
  key <- lookupEnv "APCA_API_KEY_ID"
  secret <- lookupEnv "APCA_API_SECRET_KEY"
  case (key, secret) of
    (Just k, Just s) -> either (die . Text.unpack) pure (mkCredentials (Text.pack k) (Text.pack s))
    _ -> die "Set both APCA_API_KEY_ID and APCA_API_SECRET_KEY for this mode."

-- The offset counts minutes from 15:00 UTC. Keep both ends inclusive
-- so the example can use the same historical window outside market hours.
query :: [Text] -> Integer -> MarketQuery
query symbols lastMinute = MarketQuery symbols (Just (at 0)) (Just (at lastMinute))
  (Just 2) (Just Asc) Nothing
  where
    at minute = UTCTime (fromGregorian 2025 1 2) (secondsToDiffTime (15 * 3600 + 60 * minute))

stocks :: HistoryRequest
stocks = StockBars (query ["AAPL", "MSFT"] 1) (Minutes 1) [] (Just Iex)

offline :: IO ()
offline = do
  putStrLn "Alpaca | Offline replay | Synthetic stock bars"
  pages <- mapM fixture ["history-1.json", "history-2.json"]
  printHistory (replayBars (map (HistoryReply 200 []) pages) 2 stocks)
  sessions <- mapM fixture ["session-1.jsonl", "session-2.jsonl"]
  putStrLn "\nIEX replay | AAPL and MSFT"
  showStream 3 (replayStream (map BS.lines sessions) StockIex ["AAPL","MSFT"] 1)
  where
    fixture name = getDataFileName ("fixtures/" ++ name) >>= BS.readFile

-- Render typed failures before printing any rows. Preserve the final cursor's
-- meaning without disclosing the token or requesting another page.
printHistory :: Either HistoryError [BarsPage] -> IO ()
printHistory (Left problem) = die ("History failed: " ++ show problem)
printHistory (Right pages) = do
  putStrLn "             Symbol    Bar start (UTC)            Close         Volume"
  forM_ (zip [1 :: Int ..] pages) $ \(number, BarsPage page) -> do
    let label = "Page " ++ show number
        rows = Map.toAscList (symbolPageData page)
    when (all (null . snd) rows) $ putStrLn (label ++ "       No bars")
    forM_ rows $ \(symbol, bars) -> forM_ bars $ \bar ->
      row label symbol (barTime bar) (barClose bar) (barVolume bar)
  case reverse pages of
    BarsPage page : _ | isJust (symbolPageToken page) ->
      putStrLn "Page budget reached. More data is available."
    _ -> putStrLn "End of history."

row :: (Show a, Show b) => String -> Text -> UTCTime -> a -> b -> IO ()
row label symbol time close volume =
  printf "%-12s %-9s %-23s %10s %14s\n"
    label (Text.unpack symbol) (show time) (show close) (show volume)

-- Stop after a bounded number of bars. Subscription confirmations and
-- disconnects remain visible but do not count as data.
showStream :: Int -> ((BarEvent -> IO StreamControl) -> IO (Either StreamFailure ())) -> IO ()
showStream limit run = do
  count <- newIORef (0 :: Int)
  let report Subscribed = putStrLn "Subscription confirmed." >> pure Continue
      report PossibleGap = putStrLn "Connection lost. Possible gap in bar history." >> pure Continue
      report (MinuteBarReceived bar) = do
        row "Stream" (Stream.barSymbol bar) (Stream.barTime bar)
          (Stream.barClose bar) (Stream.barVolume bar)
        modifyIORef' count (+ 1)
        received <- readIORef count
        pure (if received >= limit then Stop else Continue)
  result <- run report
  either (die . ("Stream failed: " ++) . show) (const (putStrLn "Stream complete.")) result
