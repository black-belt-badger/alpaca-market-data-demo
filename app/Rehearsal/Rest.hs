{-# LANGUAGE OverloadedStrings #-}

module Rehearsal.Rest (restScenarios) where

import Alpaca.Client
import Alpaca.Decimal (decimalText)
import Alpaca.MarketData.Common
import Alpaca.MarketData.CorporateActions
import qualified Alpaca.MarketData.Crypto as Crypto
import Alpaca.MarketData.EventContracts
import Alpaca.MarketData.News
import Alpaca.MarketData.Options
import qualified Alpaca.MarketData.Screener as Screener
import Alpaca.MarketData.Stocks hiding (SpinOff)
import qualified Alpaca.MarketData.Stocks as Stocks
import Alpaca.Models (PageToken (..))
import Control.Monad (unless)
import Data.Aeson (FromJSON (..), Value, encode, eitherDecodeFileStrict', withObject, (.:))
import Data.ByteString (ByteString)
import qualified Data.ByteString.Lazy as Lazy
import Data.List (sort)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Text.Encoding (encodeUtf8)
import qualified Data.Text.IO as Text
import Data.Time (UTCTime (..), fromGregorian)

import Paths_alpaca_market_data_demo (getDataFileName)

-- | Synthetic responses and exact request targets for one REST route.
data Fixture = Fixture
  { path :: Text -- ^ Route template from the Basic inventory.
  , targets :: [Text] -- ^ Encoded targets in request order for the populated case.
  , replies :: [Value] -- ^ One populated body per target, including continuations.
  , minimal :: Text -- ^ Target with optional parameters omitted where possible.
  , small :: Maybe Text -- ^ Target at the lower count bound when applicable.
  , empty :: Value -- ^ Valid response for minimal and lower-bound requests.
  , malformed :: Value -- ^ Body that must fail typed decoding.
  }

-- | Read the fixture envelope. Defer body validation to the public decoder
-- so intentionally malformed cases reach the same path as valid replies.
instance FromJSON Fixture where
  parseJSON = withObject "REST fixture" $ \row -> Fixture
    <$> row .: "path" <*> row .: "targets" <*> row .: "replies"
    <*> row .: "minimal" <*> row .: "small" <*> row .: "empty" <*> row .: "malformed"

data Variant
  = Filled -- ^ Populated filters and the expected page sequence.
  | Minimal -- ^ Only the inputs required by this example.
  | Limited Int -- ^ Explicit count, including out-of-range validation cases.
  deriving (Eq)

-- Each scenario pairs a public call with a projection of its typed result.
-- Errors and request targets are checked without logging response bodies or tokens.
type Scenario = (Text, Fixture -> Either String ())

-- | Reconcile packaged paths and query keys before returning the REST cases.
-- Missing files, invalid JSON or a different inventory fail the catalog load.
restScenarios :: IO [(String, IO ())]
restScenarios = do
  file <- getDataFileName "fixtures/rest.json"
  fixtures <- either fail pure =<< eitherDecodeFileStrict' file
  inventory <- map Text.words . Text.lines <$> (getDataFileName "fixtures/basic-rest.txt" >>= Text.readFile)
  let scenarios = stockScenarios ++ basicScenarios ++ eventScenarios
      names = map fst scenarios
      baseline = map inventoryRow (Map.elems fixtures)
  unless (sort names == Map.keys fixtures && sort baseline == sort inventory && length inventory == 49)
    (fail "REST rehearsal paths or query keys differ from the Basic inventory")
  pure [ (label fixture, either fail pure (run fixture))
       | (name, run) <- scenarios, Just fixture <- [Map.lookup name fixtures] ]
  where
    label fixture = "REST GET "
      ++ Text.unpack (path fixture)

fixtureTargets :: Fixture -> [Text]
fixtureTargets fixture = [minimal fixture] ++ maybe [] pure (small fixture) ++ targets fixture

inventoryRow :: Fixture -> [Text]
inventoryRow fixture = path fixture : Map.keys keys
  where
    targetKeys target =
      [ Text.takeWhile (/= '=') field
      | field <- Text.splitOn "&" (Text.drop 1 (Text.dropWhile (/= '?') target)), not (Text.null field) ]
    -- The pinned HTTPS peer verifies the mutually exclusive selector.
    peerOnlyKeys = ["ids" | path fixture == "/v1/corporate-actions"]
    keys = Map.fromList [(key, ()) | key <- concatMap targetKeys (fixtureTargets fixture) ++ peerOnlyKeys]

-- Reconcile the encoded targets with the independently listed route
-- templates. A fixture cannot claim one route while exercising another.
matchesPath :: Text -> Text -> Bool
matchesPath template target =
  length expected == length actual && and (zipWith matches expected actual)
  where
    expected = Text.splitOn "/" template
    actual = Text.splitOn "/" (Text.takeWhile (/= '?') target)
    matches segment value
      | "{" `Text.isPrefixOf` segment && "}" `Text.isSuffixOf` segment = not (Text.null value)
      | otherwise = segment == value

checkRoute :: ([HistoryReply] -> Variant -> Either HistoryError ([ByteString], a))
           -> Maybe (Text, Int) -> (a -> Bool) -> (a -> Bool) -> Fixture -> Either String ()
checkRoute run bounds observe observeMinimal fixture = do
  unless (all (matchesPath (path fixture)) (fixtureTargets fixture)) (Left "fixture target differs from inventory path")
  let response = HistoryReply 200 [] . Lazy.toStrict . encode
      checkTarget variant target = case run [response (empty fixture)] variant of
        Right ([actual], value)
          | actual == encodeUtf8 target && observeMinimal value -> Right ()
        _ -> Left ("unexpected decoded result or target for " ++ variantName variant)
      rejected problem input = case run input Filled of
        Left actual | actual == problem -> Right ()
        _ -> Left ("expected " ++ show problem)
  case run (map response (replies fixture)) Filled of
    Right (actual, value) | actual == map encodeUtf8 (targets fixture) && observe value -> Right ()
    Right (actual, _) | actual /= map encodeUtf8 (targets fixture) -> Left "unexpected populated request target"
    Right _ -> Left "unexpected decoded observations"
    Left problem -> Left ("populated case returned " ++ show problem)
  checkTarget Minimal (minimal fixture)
  case (bounds, small fixture, targets fixture) of
    (Nothing, Nothing, _) -> Right ()
    (Just (parameter, upper), Just lowerTarget, upperTarget : _) -> do
      let hasBound target n = (parameter <> "=" <> Text.pack (show n)) `elem`
            Text.splitOn "&" (Text.drop 1 (Text.dropWhile (/= '?') target))
          rejectBound n = case run [response (empty fixture)] (Limited n) of
            Left (InvalidHistoryRequest message)
              | ("1.." <> Text.pack (show upper)) `Text.isSuffixOf` message -> Right ()
            _ -> Left ("expected validation failure for " ++ variantName (Limited n))
      unless (hasBound lowerTarget (1 :: Int) && hasBound upperTarget upper)
        (Left "fixture omits a count boundary")
      checkTarget (Limited 1) lowerTarget
      mapM_ rejectBound [0, upper + 1]
    _ -> Left "fixture does not match the route count bounds"
  rejected MalformedHistoryPage [response (malformed fixture)]
  mapM_ (\status -> rejected (HistoryStatus status) [HistoryReply status [] "synthetic"])
    [302, 400, 401, 403, 404, 500, 503]
  rejected (RateLimited (RateLimit (Just 120) Nothing (Just 1700000001)))
    [HistoryReply 429 [("X-RateLimit-Limit", "120"), ("X-RateLimit-Remaining", "?"),
                       ("X-RateLimit-Reset", "1700000001")] "synthetic"]
  case replies fixture of
    [first, _] -> do
      rejected MissingReplayPage [response first]
      rejected RepeatedPageToken [response first, response first]
    _ -> Right ()
  where
    variantName Filled = "populated filters"
    variantName Minimal = "minimal filters"
    variantName (Limited n) = "count " ++ show n

terminalPage :: (a -> Maybe PageToken) -> (a -> Bool) -> [a] -> Bool
terminalPage token check = oneRow (\p -> token p == Nothing && check p)

one :: Eq k => k -> (a -> Bool) -> [(k, a)] -> Bool
one key check [(actual, value)] = actual == key && check value
one _ _ _ = False

oneRow :: (a -> Bool) -> [a] -> Bool
oneRow check [row] = check row
oneRow _ _ = False

twoPages :: (a -> Maybe PageToken) -> (a -> Bool) -> (a -> Bool) -> [a] -> Bool
twoPages token noRows check [first, lastPage] =
  isJust (token first) && noRows first && token lastPage == Nothing && check lastPage
twoPages _ _ _ _ = False

stockScenarios :: [Scenario]
stockScenarios =
  [ stockHistory "StockAuctions" (\v -> GetStockAuctions 3 symbols (history v Sip)) (many matchesAuctions) manyEmpty
  , stockHistory "StockAuctionSingle" (\v -> GetStockAuctionSingle 3 symbol (history v Sip)) (single matchesAuctions) singleEmpty
  , stockHistory "StockBars" (\v -> GetStockBars 3 symbols (history v Boats) (Hours 1) (adjustments v)) (many matchesStockBar) manyEmpty
  , stockHistory "StockBarSingle" (\v -> GetStockBarSingle 3 symbol (history v Iex) (Hours 1) (adjustments v)) (single matchesStockBar) singleEmpty
  , stockHistory "StockQuotes" (\v -> GetStockQuotes 3 symbols (history v Iex)) (many matchesStockQuote) manyEmpty
  , stockHistory "StockQuoteSingle" (\v -> GetStockQuoteSingle 3 symbol (history v Sip)) (single matchesStockQuote) singleEmpty
  , stockHistory "StockTrades" (\v -> GetStockTrades 3 symbols (history v Iex)) (many matchesStockTrade) manyEmpty
  , stockHistory "StockTradeSingle" (\v -> GetStockTradeSingle 3 symbol (history v Boats)) (single matchesStockTrade) singleEmpty
  , same "StockLatestBars" (\v -> GetStockLatestBars symbols (latest v (Latest Iex))) (latestMany matchesStockBar)
  , same "StockLatestBarSingle" (\v -> GetStockLatestBarSingle symbol (latest v (Latest Iex))) (latestOne matchesStockBar)
  , same "StockLatestQuotes" (\v -> GetStockLatestQuotes symbols (latest v DelayedSip)) (latestMany matchesStockQuote)
  , same "StockLatestQuoteSingle" (\v -> GetStockLatestQuoteSingle symbol (latest v Overnight)) (latestOne matchesStockQuote)
  , same "StockLatestTrades" (\v -> GetStockLatestTrades symbols (latest v Overnight)) (latestMany matchesStockTrade)
  , same "StockLatestTradeSingle" (\v -> GetStockLatestTradeSingle symbol (latest v DelayedSip)) (latestOne matchesStockTrade)
  , same "StockSnapshots" (\v -> GetStockSnapshots symbols (latest v DelayedSip))
      (one symbol matchesSnapshot . Map.toList . snapshots)
  , same "StockSnapshotSingle" (\v -> GetStockSnapshotSingle symbol (latest v (Latest Iex)))
      (\s -> snapshotSymbol s == Just symbol && snapshotCurrency s == Just "CAD" && matchesSnapshot s)
  , same "StockMetaConditions"
      (\v -> if v == Minimal then GetStockMetaConditions TradeTick TapeA else GetStockMetaConditions QuoteTick TapeC)
      ((== Map.singleton "A" "Ask") . conditionCodes)
  , same "StockMetaExchanges" (\v -> GetStockMetaExchanges (if v == Minimal then Nothing else Just (Latest Iex)))
      ((== Map.singleton "V" "Venue") . exchangeCodes)
  ]
  where
    stockHistory name call = stock (Just ("limit", 10000)) name call
    same name call observe = stock Nothing name call observe observe
    stock bounds name call observe observeMinimal =
      (name, checkRoute (\input -> replayStockWithTargets input . call) bounds observe observeMinimal)
    symbol = "KI/P"
    symbols = [symbol, "NEW"]
    day = fromGregorian 2020 3 2
    stamp = UTCTime day 0.123456789
    history v feed
      | Minimal <- v = defaultStockHistory
      | Limited n <- v = defaultStockHistory {stockLimit = Just n}
      | otherwise = StockHistory (Just (OnDate day))
          (Just (AtTime (UTCTime day 3600.123456789))) (Just 10000)
          (Just Desc) (Just (PageToken "start+/=%")) (Just NoMapping) (Just feed) (Just "EUR")
    adjustments v = [mode | v == Filled, mode <- [Split, Dividend, Stocks.SpinOff]]
    latest v feed
      | v == Minimal = defaultLatestOptions
      | otherwise = LatestOptions (Just feed) (Just "CAD")
    manyEmpty pages = terminalPage pageToken
      (\p -> Map.null (pageRows p) && pageCurrency p == Nothing) pages
    singleEmpty pages = terminalPage singlePageToken
      (\p -> null (singlePageRows p) && singlePageSymbol p == symbol && singlePageCurrency p == Nothing) pages
    many check = twoPages pageToken (Map.null . pageRows) $ \p ->
      pageCurrency p == Just "EUR" && one "NEW" (oneRow check) (Map.toList (pageRows p))
    single check = twoPages singlePageToken (null . singlePageRows) $ \p ->
      singlePageSymbol p == symbol && singlePageCurrency p == Just "EUR" && oneRow check (singlePageRows p)
    latestMany check p =
      latestValuesCurrency p == Just "CAD" && one symbol check (Map.toList (latestValues p))
    latestOne check p =
      latestSymbol p == symbol && latestValueCurrency p == Just "CAD" && check (latestValue p)
    matchesAuctions p = auctionDate p == day && null (closingAuctions p) && oneRow
      (\a -> auctionTime a == stamp && auctionCondition a == "O" && auctionPrice a == 1) (openingAuctions p)
    matchesStockBar b = stockBarTime b == stamp && stockBarVolume b == 400 && stockBarClose b == 2
    matchesStockQuote q = stockQuoteTime q == stamp && stockQuoteBidSize q == 20 && stockQuoteAskPrice q == 2
    matchesStockTrade t = stockTradeTime t == stamp && stockTradeId t == 23
      && stockTradeConditions t == ["@", "I"] && stockTradeUpdate t == Just Corrected
    matchesSnapshot p = maybe False matchesStockBar (snapshotMinuteBar p)
      && maybe False matchesStockTrade (snapshotLatestTrade p) && maybe False matchesStockQuote (snapshotLatestQuote p)
      && snapshotDailyBar p == Nothing

basicScenarios :: [Scenario]
basicScenarios =
  [ paged 10000 "CryptoBars" (\v -> GetCryptoBars 3 Crypto.Us (history v pairs 10000) (frame v)) (cryptoPages cryptoBar) cryptoEmpty
  , paged 10000 "CryptoQuotes" (\v -> GetCryptoQuotes 3 Crypto.Us (history v pairs 10000)) (cryptoPages cryptoQuote) cryptoEmpty
  , paged 10000 "CryptoTrades" (\v -> GetCryptoTrades 3 Crypto.Us (history v pairs 10000)) (cryptoPages (cryptoTrade Crypto.Seller)) cryptoEmpty
  , basic "CryptoLatestBars" (const (GetCryptoLatestBars Crypto.Us pairs)) (cryptoLatest cryptoBar) (Map.null . Crypto.cryptoValues)
  , basic "CryptoLatestOrderbooks" (const (GetCryptoLatestOrderbooks Crypto.Us pairs)) (cryptoLatest cryptoBook) (Map.null . Crypto.cryptoValues)
  , basic "CryptoLatestQuotes" (const (GetCryptoLatestQuotes Crypto.Us pairs)) (cryptoLatest cryptoQuote) (Map.null . Crypto.cryptoValues)
  , basic "CryptoLatestTrades" (const (GetCryptoLatestTrades Crypto.Us pairs)) (cryptoLatest (cryptoTrade Crypto.Buyer)) (Map.null . Crypto.cryptoValues)
  , basic "CryptoSnapshots" (const (GetCryptoSnapshots Crypto.Us pairs)) (cryptoLatest cryptoSnapshot) (Map.null . Crypto.cryptoValues)
  , paged 10000 "OptionBars" (\v -> GetOptionBars 3 (history v contracts 10000) (frame v))
      (optionPages (\b -> optionBarTime b == stamp && optionBarVolume b == 7)) optionEmpty
  , paged 10000 "OptionTrades" (\v -> GetOptionTrades 3 (history v contracts 10000)) (optionPages optionTrade) optionEmpty
  , basic "OptionLatestQuotes" (\v -> GetOptionLatestQuotes contracts (feed v)) (optionLatest optionQuote) (Map.null . optionValues)
  , basic "OptionLatestTrades" (\v -> GetOptionLatestTrades contracts (feed v)) (optionLatest optionTrade) (Map.null . optionValues)
  , paged 1000 "OptionSnapshots" (\v -> GetOptionSnapshots 3 contracts (snapQuery v)) (snapPages snapshot) snapEmpty
  , paged 1000 "OptionChain" (\v -> GetOptionChain 3 "A/Ł%?#" (snapQuery v) (chain v)) (snapPages chainResults) snapEmpty
  , basic "OptionMetaConditions" (\v -> GetOptionMetaConditions
      (if v == Minimal then OptionTradeTick else OptionQuoteTick)) ((== Map.singleton "q" "Quote") . optionConditions) (Map.null . optionConditions)
  , basic "OptionMetaExchanges" (const GetOptionMetaExchanges) ((== Map.singleton "J" "Jade") . optionExchanges) (Map.null . optionExchanges)
  , paged 50 "News" news (twoPages nextNewsToken (null . newsItems) (articles . newsItems)) (terminalPage nextNewsToken (null . newsItems))
  , top 100 "MostActives" mostActives (oneRow (\a -> Screener.activeSymbol a == "SUN"
      && Screener.activeTradeCount a == 8 && Screener.activeVolume a == 31) . Screener.activeStocks)
      (\m -> null (Screener.activeStocks m) && Screener.activesUpdated m == stamp)
  , top 50 "Movers" movers (\m -> Screener.moversMarket m == Screener.Crypto
      && map Screener.moverPercentChange (Screener.gainers m) == [25]
      && map Screener.moverPercentChange (Screener.losers m) == [-25])
      (\m -> Screener.moversMarket m == Screener.Stocks && Screener.moversUpdated m == stamp
        && null (Screener.gainers m) && null (Screener.losers m))
  ]
  where
    basic name = scenario Nothing name
    paged cap name = scenario (Just ("limit", cap)) name
    top cap name = scenario (Just ("top", cap)) name
    scenario bounds name call observe observeMinimal =
      (name, checkRoute (\input -> replayBasicWithTargets input . call) bounds observe observeMinimal)
    pairs = ["SUN/USD","ICE/EUR"]
    contracts = [putSymbol, optionCallSymbol]
    putSymbol = "SUN260220P00005000"
    optionCallSymbol = "SUN260220C00005000"
    day = fromGregorian 2026 2 3
    stamp = UTCTime day 0.123456789
    start = Just (DateOnly day)
    end = Just (AtUTC (UTCTime day 3600.123456789))
    cursor = Just (PageToken "start+/=%&")
    history Minimal ss _ = defaultHistory ss
    history (Limited n) ss _ = (defaultHistory ss) {historyLimit = Just n, historySort = Just Asc}
    history Filled ss limit = HistoryQuery ss start end (Just limit) (Just Desc) cursor
    frame (Limited _) = Minutes 1
    frame _ = Hours 23
    feed v = if v == Minimal then Nothing else Just Indicative
    snapQuery Minimal = defaultSnapshotQuery
    snapQuery (Limited n) = SnapshotQuery (Just Indicative) start (Just n) Nothing
    snapQuery Filled = SnapshotQuery (feed Filled) end (Just 1000) cursor
    chain Minimal = defaultChainFilters
    chain (Limited _) = defaultChainFilters {chainType = Just Call}
    chain Filled = ChainFilters (Just Put) (Just 4.25) (Just 5.5)
      (Just (fromGregorian 2026 2 20)) (Just day) (Just (fromGregorian 2026 3 1)) (Just "R&/+")
    news v = GetNews 3 (history v (if v == Minimal then [] else ["SUN","ICE"]) 50) $ case v of
      Minimal -> NewsContent Nothing Nothing
      Limited _ -> NewsContent (Just False) (Just True)
      Filled -> NewsContent (Just True) (Just False)
    mostActives Minimal = GetMostActives Nothing Nothing
    mostActives (Limited n) = GetMostActives (Just Screener.ByVolume) (Just n)
    mostActives Filled = GetMostActives (Just Screener.ByTrades) (Just 100)
    movers Minimal = GetMovers Screener.Stocks Nothing
    movers (Limited n) = GetMovers Screener.Stocks (Just n)
    movers Filled = GetMovers Screener.Crypto (Just 50)
    cryptoEmpty pages = terminalPage Crypto.cryptoPageToken (Map.null . Crypto.cryptoRows) pages
    optionEmpty pages = terminalPage optionPageToken
      (\p -> Map.null (optionRows p) && optionCurrency p == Nothing) pages
    snapEmpty = terminalPage optionNextToken (Map.null . optionSnapshotMap)
    cryptoPages check = twoPages Crypto.cryptoPageToken (Map.null . Crypto.cryptoRows)
      (one "SUN/USD" (oneRow check) . Map.toList . Crypto.cryptoRows)
    cryptoLatest check = one "SUN/USD" check . Map.toList . Crypto.cryptoValues
    cryptoBar b = Crypto.cryptoBarTime b == stamp && Crypto.cryptoBarVolume b == 0.25
      && Crypto.cryptoBarTradeCount b == 0
    cryptoQuote q = Crypto.cryptoQuoteTime q == stamp && Crypto.cryptoBidSize q == 0.3 && Crypto.cryptoAskSize q == 0.1
    cryptoTrade side t = Crypto.cryptoTradeTime t == stamp && Crypto.cryptoTradeSide t == side
      && Crypto.cryptoTradeSize t == 0.00012 && Crypto.cryptoTradeId t == 52
    cryptoBook b = Crypto.bookTime b == stamp && null (Crypto.bookAsks b)
      && Crypto.bookBids b == [Crypto.BookLevel 3 0.5, Crypto.BookLevel 2 0.4]
    cryptoSnapshot s = maybe False cryptoBar (Crypto.cryptoDailyBar s)
      && maybe False (cryptoTrade Crypto.Seller) (Crypto.cryptoLatestTrade s)
      && Crypto.cryptoLatestQuote s == Nothing
    optionPages check = twoPages optionPageToken (Map.null . optionRows) $ \p ->
      optionCurrency p == Just "USD" && one putSymbol (oneRow check) (Map.toList (optionRows p))
    optionLatest check = one putSymbol check . Map.toList . optionValues
    optionTrade t = optionTradeTime t == stamp && optionTradeSize t == 5 && optionTradeCondition t == "t"
    optionQuote q = optionQuoteTime q == stamp && optionAskPrice q == 4 && optionBidSize q == 20
    snapPages check = twoPages optionNextToken (Map.null . optionSnapshotMap) (check . optionSnapshotMap)
    snapshot = one putSymbol (\s -> impliedVolatility s == Just 0.25 && greekValues s
      && maybe False optionTrade (optionLatestTrade s) && maybe False optionQuote (optionLatestQuote s)) . Map.toList
    chainResults values = Map.keys values == [optionCallSymbol, putSymbol]
      && maybe False greekValues (Map.lookup optionCallSymbol values)
      && maybe False (\s -> optionGreeks s == Nothing && impliedVolatility s == Nothing) (Map.lookup putSymbol values)
    greekValues s = optionGreeks s == Just (Greeks (-0.2) 0.1 (-0.01) 0.2 0.9)
    articles [a,b] = map articleId [a,b] == [45,46] && articleCreatedAt a == stamp
      && articleHeadline a == "A synthetic report" && not (null (articleImages a))
      && null (articleImages b)
    articles _ = False


eventScenarios :: [Scenario]
eventScenarios =
  [ paged 10000 "EventContractBars" (\v -> GetEventContractBars budget (history v) (frame v)) (ticks matchesBar) ticksEmpty
  , paged 10000 "EventContractQuotes" (\v -> GetEventContractQuotes budget (history v)) (ticks matchesQuote) ticksEmpty
  , paged 10000 "EventContractTrades" (\v -> GetEventContractTrades budget (history v)) (ticks (matchesTrade No)) ticksEmpty
  , scenario "EventContractLatestBars" (GetEventContractLatestBars Kalshi . symbols) (latest matchesBar) latestEmpty
  , scenario "EventContractLatestQuotes" (GetEventContractLatestQuotes Kalshi . symbols) (latest matchesQuote) latestEmpty
  , scenario "EventContractLatestTrades" (GetEventContractLatestTrades Kalshi . symbols) (latest (matchesTrade No)) latestEmpty
  , scenario "EventContractSnapshots" (GetEventContractSnapshots Kalshi . symbols) matchesSnapshots latestEmpty
  , scenario "ListEventContractCategories" (\v -> ListEventContractCategories [Kalshi | v /= Minimal])
      ((== Map.singleton "Sky & Sea" ["Hot+Cold","Mild"]) . categoryTags) (Map.null . categoryTags)
  , paged 5000 "ListEventContractSeries" (ListEventContractSeries budget . series)
      (catalogPages (oneRow (\s -> seriesSymbol s == "S" && seriesTags s == ["Hot+Cold","Mild"]
        && fmap decimalText (seriesVolume s) == Just "1.250"))) catalogEmpty
  , paged 5000 "ListEventContractEvents" (ListEventContractEvents budget . events) (catalogPages matchesEvents) catalogEmpty
  , paged 5000 "ListEventContractContracts" (ListEventContractContracts budget . contracts) (catalogPages matchesContracts) catalogEmpty
  , paged 1000 "CorporateActions" actions (twoPages actionNextToken (Map.null . actionGroups) matchesActions)
      (terminalPage actionNextToken (\p -> Map.null (actionGroups p) && otherActionGroups p == mempty))
  ]
  where
    scenario name = route Nothing name
    paged cap name = route (Just ("limit", cap)) name
    route bounds name call observe observeMinimal =
      (name, checkRoute (\input -> replayEventWithTargets input . call) bounds observe observeMinimal)
    ticksEmpty pages = terminalPage eventNextToken (Map.null . eventRows) pages
    latestEmpty value = Map.null (eventValues value)
    catalogEmpty pages = terminalPage catalogNextToken (null . catalogItems) pages
    ticks check = twoPages eventNextToken (Map.null . eventRows)
      (one "Case-A" (oneRow check) . Map.toList . eventRows)
    latest check = one "Case-A" check . Map.toList . eventValues
    catalogPages check = twoPages catalogNextToken (null . catalogItems) (check . catalogItems)
    budget = 3
    symbols v
      | v == Minimal = ["Case-A"]
      | otherwise = ["Case-A","Z/Ł+%","Missing"]
    token = Just (PageToken "initial+/=%&")
    day = utctDay eventStamp
    end = UTCTime (fromGregorian 2031 5 2) 3600
    prices v = eventHistory Kalshi (symbols v) eventStamp
    history v
      | v == Minimal = prices v
      | Limited n <- v = (prices v) {pricingEnd = Just eventStamp, pricingLimit = Just n, pricingSort = Just Asc}
      | otherwise = EventHistory Kalshi (symbols v) eventStamp (Just end) (Just 10000) (Just Desc) token
    frame (Limited _) = Minutes 1
    frame _ = Hours 23
    catalog v base selectors
      | v == Minimal = base
      | Limited n <- v = base {catalogLimit = Just n}
      | otherwise = CatalogQuery [Kalshi] ["Case-A","Z/Ł+%"] ["Sky & Sea","π"] selectors (Just 5000) token
    series v = catalog v defaultSeries (SeriesFilters ["Hot+Cold","Mild"])
    events v = catalog v defaultEvents
      (EventFilters ["S","S/2"] (Just False) (Just True))
    contracts v = catalog v defaultContracts
      (ContractFilters [Inactive,Active,Closed,Settled] ["E","E+2"] ["S"] (Just eventStamp))
    filters = ActionFilters ["A","B"] ["123456789","ABC&+/%"] [minBound..maxBound]
      (Just NonUS) (Just day) (Just (utctDay end)) (Just AllData)
    query v
      | v == Minimal = defaultActionQuery
      | Limited n <- v = ActionQuery (ByFilters defaultActionFilters
          {actionStart = Just day, actionEnd = Just day, actionRegion = Just AllRegions}) (Just n) Nothing (Just Asc)
      | otherwise = ActionQuery (ByFilters filters) (Just 1000) token (Just Desc)
    actions v = GetCorporateActions budget (query v)

eventStamp :: UTCTime
eventStamp = UTCTime (fromGregorian 2031 5 1) 0.123456789

matchesBar :: EventBar -> Bool
matchesBar b = eventBarTime b == eventStamp && decimalText (eventClose b) == "0.4500"
  && decimalText (eventVolume b) == "4.125" && eventTradeCount b == 2

matchesTrade :: TakerSide -> EventTrade -> Bool
matchesTrade side t = eventTradeTime t == eventStamp && eventTradeExchange t == Kalshi
  && eventTakerSide t == side && decimalText (eventTradePrice t) == "0.4500"
  && decimalText (eventTradeSize t) == "1.250"

matchesQuote :: EventQuote -> Bool
matchesQuote q = eventQuoteTime q == eventStamp && eventQuoteExchange q == Kalshi
  && map decimalText [yesBidPrice q, yesBidSize q, yesAskPrice q, yesAskSize q,
                      noBidPrice q, noBidSize q, noAskPrice q, noAskSize q]
     == ["0","0","0.4500","2.125","0.55","2.125","0.80","3.75"]

matchesSnapshots :: EventLatest EventSnapshot -> Bool
matchesSnapshots (EventLatest values) = case Map.toAscList values of
  [("Case-A", EventSnapshot (Just t) (Just q) (Just b) (Just d) (Just p)),
   ("Z/Ł+%", EventSnapshot Nothing Nothing Nothing Nothing Nothing)] ->
    matchesTrade Yes t && matchesQuote q && all matchesBar [b,d,p]
  _ -> False

matchesContracts :: [Contract] -> Bool
matchesContracts [a,b,c,d] =
  map contractStatus [a,b,c,d] == [Inactive,Active,Closed,Settled]
  && map contractType [a,b,c,d] == [Binary,Multivariate,Binary,Scalar]
  && contractEventSymbol d == "E" && contractResult d == Just "42.5"
  && fmap decimalText (settlementValue d) == Just "0.4250"
matchesContracts _ = False

matchesEvents :: [Event] -> Bool
matchesEvents [a,b,c] = eventSeriesSymbol a == Just "S"
  && maybe False matchesContracts (eventContracts a)
  && eventContracts b == Just [] && eventSeriesSymbol c == Nothing
  && eventContracts c == Nothing
matchesEvents _ = False

matchesActions :: ActionPage -> Bool
matchesActions page = Map.keys groups == [minBound..maxBound]
  && otherActionGroups page /= mempty && all matches (Map.toList groups)
  where
    groups = actionGroups page
    matches (kind,[row]) = processDate row == utctDay eventStamp && case (kind, actionDetails row) of
      (CapitalGainsDistributionType, CapitalGainsDistribution {gainRates = Combined 1 2}) -> True
      (CashDividendType, CashDividend {rate = 1.25, dividendType = Just Interest}) -> True
      (CashMergerType, CashMerger {rate = 3}) -> True
      (ForwardSplitType, ForwardSplit {newRate = 4}) -> True
      (NameChangeType, NameChange {newSecurity = Security "N" _ _}) -> True
      (PartialCallType, PartialCall {lotteryType = Just Supplemental}) -> True
      (RedemptionType, Redemption {rate = 7}) -> True
      (ReorganizationType, Reorganization {stockMovements = Just [Allocation _ 8 1, Allocation _ 9 2]}) -> True
      (ReverseSplitType, ReverseSplit {oldRate = 9}) -> True
      (RightsDistributionType, RightsDistribution {rate = 10}) -> True
      (SpinOffType, SpinOff {spinSourceRate = 11}) -> True
      (StockAndCashMergerType, StockAndCashMerger {cashRate = 12}) -> True
      (StockDividendType, StockDividend {additionalRate = Just 13}) -> True
      (StockMergerType, StockMerger {acquirerRate = 14}) -> True
      (UnitSplitType, UnitSplit {alternateRate = 15}) -> True
      (WorthlessRemovalType, WorthlessRemoval {security = Security "A" _ _}) -> True
      _ -> False
    matches _ = False
