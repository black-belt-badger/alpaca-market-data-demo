{-# LANGUAGE OverloadedStrings #-}

module Rehearsal.Streams (streamScenarios) where

import Alpaca.Client
import Alpaca.MarketData.EventContracts (TakerSide (No))
import qualified Alpaca.Streaming.Events as E
import Alpaca.Streaming.MarketData
import qualified Alpaca.Streaming.News as N
import qualified Alpaca.Streaming.Options as O
import Alpaca.Streaming.Session (acknowledgedSubscriptions)
import qualified Alpaca.Streaming.WebSocket as B
import Control.Monad (unless)
import qualified Data.ByteString.Char8 as BS
import Data.Char (digitToInt, isHexDigit)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List (sort)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time (UTCTime)

import Paths_alpaca_market_data_demo (getDataFileName)

-- | Feed, route, symbol, channels, recording stem and expected payload labels
-- in callback order. Several routes deliberately share a synthetic recording.
data FeedCase = FeedCase StreamFeed Text Text [StreamChannel] FilePath [String]

stock :: StreamFeed -> Text -> FeedCase
stock feed route = FeedCase feed route "AAPL" [Trades, Quotes, Bars, DailyBars, UpdatedBars, Statuses, Lulds, Imbalances]
  "iex" ["stock-trade", "stock-quote", "minute", "daily", "updated", "status", "luld",
         "imbalance", "correction", "cancel", "trade-error"]

crypto :: StreamFeed -> Text -> FeedCase
crypto feed route = FeedCase feed route "BTC/USD" [Trades, Quotes, Bars, DailyBars, UpdatedBars, Orderbooks]
  "us" ["crypto-trade", "crypto-quote", "minute", "daily", "updated", "reset", "delta"]

production :: [FeedCase]
production =
  [ stock StockIex "/v2/iex"
  , stock StockDelayedSip "/v2/delayed_sip"
  , stock StockOvernight "/v1beta1/overnight"
  , crypto CryptoUs "/v1beta3/crypto/us"
  , crypto CryptoUs1 "/v1beta3/crypto/us-1"
  , crypto CryptoEu1 "/v1beta3/crypto/eu-1"
  , FeedCase OptionIndicative "/v1beta1/indicative" "OPT" [Trades, Quotes] "options"
      ["option-trade", "option-quote", "option-quote", "option-whole-second"]
  , FeedCase StreamNews "/v1beta1/news" "AAPL" [News] "news" ["news", "revision"]
  , FeedCase StreamKalshi "/v1/event_contracts/kalshi" "Case-2.A" [Trades, Quotes] "kalshi"
      ["kalshi-trade", "kalshi-quote", "unsolicited"]
  ]

-- | Verify the Basic inventory, replay each route and check failure and stop
-- behavior. A matching recording says nothing about account entitlements.
streamScenarios :: [(String, IO ())]
streamScenarios =
  ("WebSocket Basic feed inventory", unless
    (sort (map (\(FeedCase feed _ _ _ _ _) -> show feed) production) == sort (map show basicProductionFeeds))
    (fail "Basic feed inventory changed")) :
  map (entry "WebSocket") production ++
  [ entry "WebSocket test" (FeedCase StreamTest "/v2/test" "FAKEPACA" [Trades, Quotes, Bars] "test"
      ["stock-trade", "stock-quote", "minute", "correction", "cancel", "trade-error"])
  , ("WebSocket failures and early stop", sessionFailures)
  ]
  where
    entry label scenario@(FeedCase _ route _ channels _ _) =
      (unwords [label, Text.unpack route, Text.unpack (Text.intercalate "," (map channelText channels))], runFeed scenario)

runFeed :: FeedCase -> IO ()
runFeed (FeedCase feed route symbol channels recording expected) = do
  unless (streamUrl Production feed == Right ("wss://stream.data.alpaca.markets" <> route)
      && sort (allowedChannels feed) == sort channels
      && streamEncoding feed == if binary then MsgPackOnly else JsonOrMsgPack)
    (fail "unexpected feed URL, channels or encoding")
  frames <- BS.lines <$> (getDataFileName ("fixtures/ws-" ++ recording ++ suffix) >>= BS.readFile)
  wire <- if binary then mapM (fmap BS.pack . decodeHex . BS.unpack) frames else pure frames
  remaining <- newIORef (["authenticated", "unsolicited", "acknowledged"] ++ expected ++ ["future"])
  book <- newIORef Nothing
  let selection = [(channel, [symbol]) | channel <- channels]
      confirmed = Map.fromList [(channelText channel, Set.singleton symbol) | channel <- channels]
  result <- replayMarketData [wire] feed selection 0 $ \event state -> do
    label <- case event of
      B.Authenticated -> pure "authenticated"
      B.Acknowledged -> do
        unless (Map.restrictKeys (acknowledgedSubscriptions state) (Map.keysSet confirmed) == confirmed)
          (fail "unexpected acknowledged subscriptions")
        pure "acknowledged"
      B.UnknownEvent "new" _ -> pure "future"
      B.DataEvent B.Unsolicited _ _ -> pure "unsolicited"
      B.DataEvent B.Matched payload _ -> describePayload book payload
      _ -> fail "unexpected WebSocket callback"
    pending <- readIORef remaining
    case pending of
      name : rest | name == label -> do
        writeIORef remaining rest
        pure (if null rest then StopSubscriptions else KeepSubscriptions)
      _ -> fail ("unexpected callback " ++ label)
  done <- null <$> readIORef remaining
  unless (result == Right () && done) (fail ("incomplete replay: " ++ show result))
  where
    binary = feed == OptionIndicative
    suffix = if binary then ".hex" else ".jsonl"

decodeHex :: String -> IO String
decodeHex [] = pure []
decodeHex (a:b:rest) | isHexDigit a && isHexDigit b =
  (toEnum (digitToInt a * 16 + digitToInt b) :) <$> decodeHex rest
decodeHex _ = fail "invalid hexadecimal frame fixture"

sessionFailures :: IO ()
sessionFailures = do
  let connected = "[{\"T\":\"success\",\"msg\":\"connected\"}]"
      authenticated = "[{\"T\":\"success\",\"msg\":\"authenticated\"}]"
      ack = "[{\"T\":\"subscription\",\"bars\":[\"AAPL\"]}]"
      selection = [(Bars,["AAPL"])]
      replay frames = replayMarketData [frames] StockIex selection 0
      listener event _ = case event of
        B.Authenticated -> pure KeepSubscriptions
        B.Acknowledged -> pure StopSubscriptions
        _ -> fail "unexpected callback in refusal replay"
  stopped <- replay [connected, authenticated, ack, "bad frame"] listener
  unless (stopped == Right ()) (fail "Stop must prevent the next callback and decode")
  bad <- replay [connected, authenticated, "bad frame"] listener
  unless (bad == Left InvalidStreamFrame) (fail "malformed frame did not fail")
  denied <- replay [connected, "[{\"T\":\"error\",\"code\":402,\"msg\":\"synthetic\"}]"] listener
  unless (denied == Left (StreamRejected InvalidCredentials)) (fail "auth failure was not typed")
describePayload :: IORef (Maybe E.Orderbook) -> B.Payload -> IO String
describePayload book payload = case payload of
  B.Market marketPayload -> describe book marketPayload
  B.OptionTradeData tick
    | O.optionTradePrice tick == 3.125 && O.optionTradeTime tick == stamp -> pure "option-trade"
  B.OptionQuoteData tick
    | O.optionQuoteAskSize tick == 5 && O.optionQuoteTime tick == stamp -> pure "option-quote"
    | O.optionQuoteAskSize tick == 5 && O.optionQuoteTime tick == read "2026-03-02 15:00:00 UTC" ->
        pure "option-whole-second"
  B.Article article
    | N.streamingNewsId article == 42 && N.streamingNewsCreatedAt article == stamp
      && N.streamingNewsSymbols article == ["MSFT", "AAPL"] ->
        case N.streamingNewsContent article of
          Just "" | N.streamingNewsUpdatedAt article == stamp -> pure "news"
          Just "<p>Synthetic</p>"
            | N.streamingNewsUpdatedAt article == read "2026-03-02 15:00:01.123456789 UTC" ->
                pure "revision"
          _ -> fail "unexpected news revision"
  _ -> fail "unexpected feed payload"

stamp :: UTCTime
stamp = read "2026-03-02 15:00:00.123456789 UTC"

describe :: IORef (Maybe E.Orderbook) -> E.MarketPayload -> IO String
describe book payload = case payload of
  E.StockTradeEvent trade | E.stockTradeId trade == 71 && E.stockTradeTime trade == stamp ->
    pure "stock-trade"
  E.StockQuoteEvent quote | E.stockQuoteBidSize quote == 2 -> pure "stock-quote"
  E.CryptoTradeEvent trade | E.cryptoTradeSize trade == 0.125 && E.cryptoTradeTime trade == stamp ->
    pure "crypto-trade"
  E.CryptoQuoteEvent quote | E.cryptoQuoteBidSize quote == 0.125 -> pure "crypto-quote"
  E.StockBarEvent kind bar | E.barVolume bar == 7 -> pure (barKind kind)
  E.CryptoBarEvent kind bar | E.barVolume bar == 0.125 && E.barTradeCount bar == Just 0 ->
    pure (barKind kind)
  E.StockStatusEvent status | E.statusCode status == "H" -> pure "status"
  E.StockLuldEvent luld | E.luldLower luld == 3 -> pure "luld"
  E.StockImbalanceEvent imbalance | E.imbalancePrice imbalance == 3.125 -> pure "imbalance"
  E.StockCorrectionEvent correction
    | E.correctionOriginalId correction == 71 && E.correctionCorrectedId correction == 72 ->
        pure "correction"
  E.StockCancelErrorEvent cancel | E.cancelTradeId cancel == 72 -> case E.cancelAction cancel of
    "C" -> pure "cancel"
    "E" -> pure "trade-error"
    _ -> fail "bad trade action"
  E.CryptoOrderbookEvent update -> do
    previous <- readIORef book
    next <- either (const (fail "order book update")) pure (E.applyOrderbook previous update)
    writeIORef book (Just next)
    case previous of
      Nothing | E.bookBids next == Map.fromList [(3, 0.125), (2, 0.25)] -> pure "reset"
      Just _ | E.bookBids next == Map.singleton 2 0.5 -> pure "delta"
      _ -> fail "unexpected book levels"
  E.KalshiTradeEvent trade
    | E.kalshiYesPrice trade == 0.735 && E.kalshiTradeSize trade == 0.625
      && E.kalshiTradeTime trade == stamp && E.kalshiTakerSide trade == No ->
        pure "kalshi-trade"
  E.KalshiQuoteEvent quote
    | map (\level -> (E.outcomePrice level, E.outcomeSize level))
          [E.kalshiYesBid quote, E.kalshiYesAsk quote, E.kalshiNoBid quote, E.kalshiNoAsk quote]
        == [(0, 0), (0.735, 2.625), (0.265, 2.625), (0.28, 1.125)] -> pure "kalshi-quote"
  _ -> fail "unexpected typed payload"
  where
    barKind E.MinuteBar = "minute"
    barKind E.DailyBar = "daily"
    barKind E.UpdatedBar = "updated"
