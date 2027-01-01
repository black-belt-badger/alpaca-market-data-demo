{-# LANGUAGE OverloadedStrings #-}

module Rehearsal.Actions (actionScenarios) where

import Alpaca.Client
import Alpaca.Decimal (decimalText)
import Alpaca.Endpoint (Method (GET))
import Alpaca.MarketData.Common (MarketServer (MarketProduction))
import Alpaca.MarketData.CorporateActions
import Alpaca.Streaming.CorporateActions
import Control.Monad (unless)
import qualified Data.ByteString as BS
import Data.IORef (modifyIORef', newIORef, readIORef)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian)

import Paths_alpaca_market_data_demo (getDataFileName)

-- | Replay corporate action SSE records, checkpoint recovery and failures.
-- Only a successful callback for a fresh @ActionReceived@ advances the
-- in-memory checkpoint. Open and gap notices leave it unchanged. No ID is
-- persisted to disk by this example.
actionScenarios :: [(String, IO ())]
actionScenarios =
  [ ("SSE GET /v1beta1/events/corporate-actions " ++
        Text.unpack (Text.intercalate "," (map eventTypeText rehearsedActionTypes)), variants)
  , ("SSE reconnect and inclusive checkpoint", reconnect)
  , ("SSE refusals and callback failure", refusals)
  ]

at :: UTCTime
at = UTCTime (fromGregorian 2024 2 3) 0.123456789

cursor :: Int -> IO EventId
cursor n = either (const (fail "invalid synthetic event ID")) pure $
  parseEventId (Text.justifyRight 26 '0' (Text.pack (show n)))

fixtureReply :: FilePath -> IO ActionReply
fixtureReply name = do
  bytes <- getDataFileName ("fixtures/actions" ++ name ++ ".sse") >>= BS.readFile
  -- Byte-sized reads exercise boundaries within CRLF, fields and UTF-8.
  pure (ActionReply 200 [("Content-Type","text/event-stream; charset=UTF-8")] (map BS.singleton (BS.unpack bytes)))

check :: Bool -> String -> IO ()
check ok problem = unless ok (fail problem)

rehearsedActionTypes :: [ActionType]
rehearsedActionTypes =
  [CapitalGainsDistributionType, CashDividendType, CashMergerType, ForwardSplitType,
    NameChangeType, PartialCallType, RedemptionType, ReorganizationType, ReverseSplitType,
    RightsDistributionType, SpinOffType, StockAndCashMergerType, StockDividendType,
    StockMergerType, UnitSplitType, WorthlessRemovalType]

variants :: IO ()
variants = do
  let types = rehearsedActionTypes
      selection = liveActions {streamTypes = types, streamRegion = Just AllRegions,
                               streamReplay = Since at (Just at)}
      stamp = "2024-02-03T00:00:00.123456789Z"
  check (length types == 16 && all (`elem` types) [minBound..maxBound]) "SSE type inventory changed"
  request <- either (const (fail "SSE request rejected")) pure $
    subscribeToCorporateActionsEventsSSE MarketProduction at selection
  check (streamMethod request == GET
    && streamUrl request == "https://stream.data.alpaca.markets/v1beta1/events/corporate-actions"
    && streamHeaders request == [("Accept","text/event-stream")]
    && streamQuery request == [("type",Text.intercalate "," (map eventTypeText types)),("region","all"),
                                ("since",stamp),("until",stamp)]) "wrong SSE request"
  reply <- fixtureReply ""
  ids <- mapM cursor [1..16]
  (result, notices) <- collect selection Nothing 0 [reply]
  let events = [event | ActionReceived event <- notices]
  check (length notices == 17 && result == ActionResult (Just (last ids)) (Right ())
    && map eventId events == ids && map eventType events == types
    && map mutation events == [if n == 1 then Insert else if n == 4 then Delete else Update | n <- [1..16 :: Int]]
    && all (\e -> emittedAt e == at && eventRegion e == EventNonUS
      && actionIdText (actionId (eventAction e)) == "00000000-0000-4000-8000-000000000001"
      && matches (eventType e) (actionDetails (eventAction e))) events) "unexpected typed action or completion"
  where
    matches kind details = case (kind, details) of
      (CapitalGainsDistributionType, CapitalGainsDistribution {}) -> True
      (CashDividendType, CashDividend {}) -> True
      (CashMergerType, CashMerger {}) -> True
      (ForwardSplitType, ForwardSplit {}) -> True
      (NameChangeType, NameChange {}) -> True
      (PartialCallType, PartialCall {}) -> True
      (RedemptionType, Redemption {rate = value, security = Security "ŁKA" _ _}) ->
        decimalText value == "2.0000000000000010"
      (ReorganizationType, Reorganization {}) -> True
      (ReverseSplitType, ReverseSplit {}) -> True
      (RightsDistributionType, RightsDistribution {}) -> True
      (SpinOffType, SpinOff {}) -> True
      (StockAndCashMergerType, StockAndCashMerger {}) -> True
      (StockDividendType, StockDividend {}) -> True
      (StockMergerType, StockMerger {}) -> True
      (UnitSplitType, UnitSplit {}) -> True
      (WorthlessRemovalType, WorthlessRemoval {}) -> True
      _ -> False

collect :: Subscription -> Maybe EventId -> Int -> [ActionReply] -> IO (ActionResult, [ActionNotice])
collect selection saved retries replies = do
  seen <- newIORef []
  result <- replayCorporateActions at replies selection saved retries $ \notice ->
    modifyIORef' seen (notice :) >> pure Continue
  notices <- reverse <$> readIORef seen
  pure (result, notices)

reconnect :: IO ()
reconnect = do
  first <- fixtureReply "-before"
  resumed <- fixtureReply "-resume"
  one <- cursor 1
  two <- cursor 2
  three <- cursor 3
  four <- cursor 4
  let filters = liveActions {streamTypes = [RedemptionType,PartialCallType],streamRegion = Just NonUS}
      selection = filters {streamReplay = SinceId three (Just four),lastEventId = Just one}
  request <- either (const (fail "failed to resume synthetic checkpoint")) pure $
    subscribeToCorporateActionsEventsSSE MarketProduction at (resumeSubscription two selection)
  check (lookup "region" (streamQuery request) == Just "non_us"
      && lookup "since_id" (streamQuery request) == Just (eventIdText three)
      && lookup "until_id" (streamQuery request) == Just (eventIdText four)
      && lookup "Last-Event-Id" (streamHeaders request) == Just (eventIdText two))
    "wrong ID replay bounds or override"
  (result, notices) <- collect selection Nothing 1 [first, resumed]
  case notices of
    [ActionOpened _, ActionReceived a, ActionReceived b, ActionGap ActionTruncated (Just saved),
     ActionOpened _, ActionReceived c, ActionReceived d] ->
      check (map eventId [a,b,c,d] == [one,two,three,four]
        && map mutation [a,b,c,d] == [Insert,Update,Update,Delete]
        && all ((== actionId (eventAction a)) . actionId . eventAction) [b,c,d]
        && saved == two && result == ActionResult (Just four) (Right ())) "wrong reconnect result"
    _ -> fail "wrong reconnect notice sequence"

refusals :: IO ()
refusals = do
  first <- fixtureReply "-before"
  unknown <- fixtureReply "-unknown"
  malformed <- fixtureReply "-malformed"
  one <- cursor 1
  let invalid reply expected = do
        (result, notices) <- collect liveActions (Just one) 0 [reply]
        check (result == ActionResult (Just one) (Left expected)
          && null [() | ActionReceived _ <- notices]) "failure advanced the SSE checkpoint"
  invalid unknown ActionMalformedEvent
  invalid malformed ActionMalformedEvent
  invalid (ActionReply 200 [("Content-Type","application/json")] []) ActionContentType
  invalid (ActionReply 401 [] []) (ActionStatus 401)
  invalid (ActionReply 429 [("X-RateLimit-Remaining","0")] [])
    (ActionRateLimited (RateLimit Nothing (Just 0) Nothing))
  result <- replayCorporateActions at [first] liveActions Nothing 0 $ \notice -> case notice of
    ActionReceived event | eventId event /= one -> fail "synthetic callback exception"
    _ -> pure Continue
  check (result == ActionResult (Just one) (Left ActionCallbackFailed)) "failed callback committed an ID"
  stopped <- replayCorporateActions at [first] liveActions Nothing 0 $ \notice -> case notice of
    ActionOpened _ -> pure Stop
    _ -> fail "unexpected callback after Stop"
  check (stopped == ActionResult Nothing (Right ())) "stopping at open read an event"
