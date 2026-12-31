{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (forM_, unless)
import Data.Aeson (Value(Null), eitherDecodeStrict', withObject, (.:))
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens
import qualified Data.Aeson.KeyMap as Keys
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString as B
import Data.Char (isAscii, isSpace, isPrint, ord)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import qualified Data.Text.IO as T
import GHC.IO.Encoding (getLocaleEncoding)
import Numeric (showHex)
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath ((</>))
import System.IO (hSetEncoding, stderr, stdout, utf8)

type Check = Either Text ()
type Record = [Text]

main :: IO ()
main = do
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8
  args <- getArgs
  case args of
    [variants, work] -> reconcile variants work False
    [variants, work, "--installed-rest-only"] -> reconcile variants work True
    _ -> die "Usage: ReconcilePeers.hs VARIANTS WORK [--installed-rest-only]"

require :: Bool -> Text -> Check
require condition message = unless condition (Left message)

checked :: Either Text a -> IO a
checked (Right value) = pure value
checked (Left message) = do
  encoding <- getLocaleEncoding
  let diagnostic = if show encoding == "ASCII"
        then T.concatMap (\c -> if isAscii c then T.singleton c else escapeCodePoint c) message
        else message
  die (T.unpack diagnostic)

readUtf8 :: FilePath -> IO Text
readUtf8 path = do
  bytes <- B.readFile path
  decoded <- either (die . ((path ++ ": ") ++) . show) pure (T.decodeUtf8' bytes)
  pure (T.replace "\r" "\n" (T.replace "\r\n" "\n" decoded))

-- Compare multiplicities, retaining the first occurrence order in diagnostics.
requireRecords :: Ord a => (a -> Text) -> Text -> [a] -> [a] -> Check
requireRecords render label actual expected =
  require (seen == wanted) $
    label <> " differs. Missing: " <> difference wanted seen expected
          <> "; unexpected: " <> difference seen wanted actual
  where
    counts xs = Map.fromListWith (+) [(x, 1 :: Int) | x <- xs]
    seen = counts actual
    wanted = counts expected
    difference left right input = "[" <> T.intercalate ", "
      [render value | value <- firstOccurrences input,
       _ <- [1 .. Map.findWithDefault 0 value left - Map.findWithDefault 0 value right]] <> "]"
    firstOccurrences = go Set.empty
    go _ [] = []
    go done (x:xs)
      | Set.member x done = go done xs
      | otherwise = x : go (Set.insert x done) xs

quote :: Text -> Text
quote value = T.singleton delimiter <> T.concatMap escape value <> T.singleton delimiter
  where
    delimiter = if T.any (== '\'') value && not (T.any (== '"') value) then '"' else '\''
    escape c
      | c == delimiter || c == '\\' = T.pack ['\\', c]
      | c == '\t' = "\\t"
      | c == '\n' = "\\n"
      | c == '\r' = "\\r"
      | isPrint c = T.singleton c
      | otherwise = escapeCodePoint c

escapeCodePoint :: Char -> Text
escapeCodePoint c = prefix <> T.justifyRight width '0' (T.pack (showHex (ord c) ""))
  where
    (prefix,width)
      | ord c < 256 = ("\\x",2)
      | ord c < 65536 = ("\\u",4)
      | otherwise = ("\\U",8)

tuple :: Record -> Text
tuple fields = "(" <> T.intercalate ", " (map quote fields)
             <> (if length fields == 1 then ",)" else ")")

passRows :: Text -> Text -> [Text]
passRows prefix source = [r | line <- T.lines source, Just r <- [T.stripPrefix prefix line]]

installedRest :: Text -> Text -> Check
installedRest inventory rehearsal = do
  let routes = ["GET " <> path | row <- T.lines inventory, path:_ <- [T.words row]]
  require (length routes == 49 && Set.size (Set.fromList routes) == 49) "Basic REST route inventory differs"
  requireRecords quote "Installed REST inventory" (passRows "PASS REST " rehearsal) routes

-- Use Aeson for values and its token stream for top-level fixture ordering.
-- Python's first-seen diagnostic order depends on this ordering.
fixtureCases :: B.ByteString -> Either Text [(Text, (Bool, Int))]
fixtureCases bytes = do
  fields <- either (Left . T.pack) Right (eitherDecodeStrict' bytes)
  case bsToTokens bytes of
    TkRecordOpen object -> do
      keys <- orderedKeys Set.empty object
      traverse (parseCase fields) keys
    _ -> Left "Expected a REST fixture object"
  where
    orderedKeys seen (TkPair key value) = do
      continuation <- afterValue value
      rest <- orderedKeys (Set.insert key seen) continuation
      pure (if Set.member key seen then rest else key : rest)
    orderedKeys _ (TkRecordEnd _) = Right []
    orderedKeys _ (TkRecordErr message) = Left (T.pack message)
    parseCase fields key = case Keys.lookup key fields of
      Nothing -> Left "Missing REST fixture record"
      Just value -> either (Left . T.pack) Right $ parseEither (withObject "REST fixture" $ \row -> do
        small <- row .: "small"
        replies <- row .: "replies" :: Parser [Value]
        pure (Key.toText key, (small /= Null, length replies))) value

afterValue :: Tokens k String -> Either Text k
afterValue (TkLit _ next) = Right next
afterValue (TkText _ next) = Right next
afterValue (TkNumber _ next) = Right next
afterValue (TkArrayOpen start) = arrayEnd start
  where
    arrayEnd (TkItem item) = afterValue item >>= arrayEnd
    arrayEnd (TkArrayEnd next) = Right next
    arrayEnd (TkArrayErr message) = Left (T.pack message)
afterValue (TkRecordOpen start) = recordEnd start
  where
    recordEnd (TkPair _ value) = afterValue value >>= recordEnd
    recordEnd (TkRecordEnd next) = Right next
    recordEnd (TkRecordErr message) = Left (T.pack message)
afterValue (TkErr message) = Left (T.pack message)

restExpectations :: [(Text, (Bool, Int))] -> Text -> Either Text [Record]
restExpectations cases variants = do
  require (length cases == 49) "REST fixture inventory differs"
  extra <- concat <$> traverse variant [row | row <- T.lines variants, not (T.null row), not ("#" `T.isPrefixOf` row)]
  pure (concatMap fixtureRows cases ++ [corporate] ++ cryptoRows ++ extra)
  where
    eventFull = "[(True,False),(False,True)]"
    corporate = ["threaded", "Event/CorporateActions", "ids", "Right " <> eventFull]
    cryptoRows = [["threaded", "Basic/" <> operation, location, "Right " <> result]
                 | (operation,result) <- cryptoResults, location <- ["us-1","eu-1","us-2","bs-1"]]
    fixtureRows (name,(paged,replies)) =
      [ ["default",operation,"filled","Right " <> filled]
      , ["threaded",operation,"filled","Right " <> filled]
      , ["threaded",operation,"minimal","Right " <> minimal]
      ] ++ [["threaded",operation,"small","Right " <> minimal] | paged && not stock]
      where
        stock = "Stock" `T.isPrefixOf` name
        event = name == "CorporateActions" || any (`T.isPrefixOf` name) ["EventContract","ListEventContract"]
        (operation,filled,minimal)
          | stock = (name, if paged then "2" else "()", if paged then "1" else "()")
          | event = ("Event/" <> name, if paged then eventFull else "True",
                     if paged then "[(False,False)]" else "False")
          | otherwise = ("Basic/" <> (if name == "OptionBars" then "optionBars" else name),
                         if replies == 2 then "[True,False]" else "()",
                         if replies == 2 then "[False]" else "()")
    variant row = case T.splitOn "\t" row of
      [runtime,operations,labels,result] ->
        Right [[mode,operation,label,result]
              | mode <- if runtime == "both" then runtimes else [runtime]
              , operation <- T.splitOn "," operations, label <- T.splitOn "," labels]
      _ -> Left "Invalid REST peer variant row"

runtimes :: [Text]
runtimes = ["default","threaded"]

splitRest :: Text -> Record
splitRest = split (3 :: Int)
  where
    split 0 row = [row]
    split n row = case T.breakOn " " row of
      (field,suffix) | T.null suffix -> [field]
                     | otherwise -> field : split (n-1) (T.drop 1 suffix)

restPeer :: [Record] -> Text -> Check
restPeer expected history = requireRecords tuple "REST peer inventory"
  (map splitRest (passRows "PASS " history)) expected

cryptoResults :: [(Text, Text)]
cryptoResults =
  [ ("CryptoBars", "Right [False]")
  , ("CryptoQuotes", "Right [False]")
  , ("CryptoTrades", "Right [False]")
  , ("CryptoLatestBars", "Right ()")
  , ("CryptoLatestOrderbooks", "Right ()")
  , ("CryptoLatestQuotes", "Right ()")
  , ("CryptoLatestTrades", "Right ()")
  , ("CryptoSnapshots", "Right ()")
  ]

streamFeeds :: [(Text, Text, Text)]
streamFeeds =
  [ ("/v2/iex", "iex", "trades,quotes,bars,dailyBars,updatedBars,statuses,lulds,imbalances")
  , ("/v2/delayed_sip", "delayed", "trades,quotes,bars,dailyBars,updatedBars,statuses,lulds,imbalances")
  , ("/v1beta1/overnight", "overnight", "trades,quotes,bars,dailyBars,updatedBars,statuses,lulds,imbalances")
  , ("/v1beta3/crypto/us", "us", "trades,quotes,bars,dailyBars,updatedBars,orderbooks")
  , ("/v1beta3/crypto/us-1", "us-1", "trades,quotes,bars,dailyBars,updatedBars,orderbooks")
  , ("/v1beta3/crypto/eu-1", "eu-1", "trades,quotes,bars,dailyBars,updatedBars,orderbooks")
  , ("/v1beta1/indicative", "options", "trades,quotes")
  , ("/v1beta1/news", "news", "news")
  , ("/v1/event_contracts/kalshi", "kalshi", "trades,quotes")
  , ("test /v2/test", "test", "trades,quotes,bars")
  ]

streamCases :: [(Text, Int, Text, [Text])]
streamCases =
  [ ("stock", 1, "Right ()", ["ack", "silent", "bar"])
  , ("stock", 1, "Left StreamHandshakeFailed", ["untrusted"])
  , ("stock", 1, "listener exception", ["throw"])
  , ("crypto", 1, "Right ()", ["bar"])
  , ("test", 1, "Right ()", ["bar"])
  , ("options", 2, "Right ()", ["options-reconnect", "options-reconnect", "cancel"])
  , ("options", 1, "Left (StreamRejected InvalidCredentials)", ["key"])
  , ("options", 1, "Left (StreamRejected InsufficientEntitlement)", ["entitlement"])
  , ("options", 1, "Left SubscriptionMismatch", ["snapshot"])
  , ("options", 1, "Left InvalidStreamFrame", ["text", "malformed", "oversized"])
  , ("iex", 2, "Right ()", ["update", "cancel", "drop-boundary", "drop-frame", "drop-record"])
  , ("iex", 3, "Right ()", ["drop-tls-eof", "drop-tls-header", "drop-tls-body", "drop-tls-reset", "drop-tls-server-hello-eof"])
  , ("iex", 2, "Left StreamHandshakeFailed", ["drop-tls-alert", "drop-tls-server-hello-alert"])
  , ("iex", 1, "Left (StreamRejected InvalidCredentials)", ["key"])
  , ("iex", 1, "Left (StreamRejected ConnectionLimitExceeded)", ["connections"])
  , ("iex", 1, "Left (StreamRejected InsufficientEntitlement)", ["entitlement"])
  , ("iex", 1, "Left SubscriptionMismatch", ["snapshot"])
  , ("iex", 1, "Left InvalidStreamFrame", ["binary", "oversized"])
  , ("iex", 1, "Right ()", ["auth-timeout", "ack-timeout"])
  ]

actionTypes :: [Text]
actionTypes =
  [ "capital_gains_distribution"
  , "cash_dividend"
  , "cash_merger"
  , "forward_split"
  , "name_change"
  , "equity_partial_call"
  , "redemption"
  , "reorganization"
  , "reverse_split"
  , "rights_distribution"
  , "spin_off"
  , "stock_and_cash_merger"
  , "stock_dividend"
  , "stock_merger"
  , "unit_split"
  , "worthless_removal"
  ]

oneConnection :: [Text]
oneConnection =
  [ "variants"
  , "chunk-end"
  , "chunk-space"
  , "chunk-overflow"
  , "chunk-extension"
  , "chunk-trailer"
  , "chunk-size-lf"
  , "chunk-data-lf"
  , "chunk-end-lf"
  , "chunk-zero-lf"
  , "chunk-blank-lf"
  , "chunk-trailer-lf"
  , "chunk-long"
  , "saved"
  , "us"
  , "stop"
  , "callback"
  , "quiet"
  , "cancel"
  , "slow"
  , "opening"
  , "backoff"
  , "gap-stop"
  , "gap"
  , "cut"
  , "301"
  , "400"
  , "401"
  , "403"
  , "500"
  , "proxy"
  , "proxy-budget"
  , "waiting"
  , "untrusted"
  , "bad-length"
  , "wrong-type"
  , "encoding"
  , "unknown"
  , "bad"
  , "invalid-utf8"
  , "oversized"
  , "timeout"
  ]

twoConnections :: [Text]
twoConnections =
  [ "time"
  , "ids"
  , "since"
  , "live"
  , "quota"
  ]

streamPeer :: Text -> Text -> Check
streamPeer rehearsal stream = do
  let replayRows = [ [path, T.drop 1 suffix]
                   | row <- passRows "PASS WebSocket " rehearsal
                   , let label = if "test " `T.isPrefixOf` row then "test " else ""
                         (route,suffix) = T.break isSpace (T.drop (T.length label) row)
                         path = label <> route
                   , "/" `T.isPrefixOf` route, T.length route > 1, " " `T.isPrefixOf` suffix
                   , T.length suffix > 1 ]
  requireRecords tuple "WebSocket replay feed and channel inventory" replayRows
    [[path,channels] | (path,_,channels) <- streamFeeds]
  let expected = ["threaded " <> feed <> " matrix, 1 connection(s), Right ()" | (_,feed,_) <- streamFeeds]
        ++ ["threaded " <> feed <> " " <> label <> ", " <> decimal count <> " connection(s), " <> result
           | (feed,count,result,cases) <- streamCases, label <- cases]
        ++ [mode <> " " <> kind <> "validation, runtime and replay, no network entry"
           | mode <- runtimes, kind <- ["","typed "]]
  requireRecords quote "WebSocket peer inventory" (filter (not . T.null) (passRows "PASS " stream)) expected

sseVariants :: Text
sseVariants = "GET /v1beta1/events/corporate-actions " <>
  T.intercalate "," [kind <> "_corporateaction_event" | kind <- actionTypes]

actionsPeer :: Text -> Text -> Check
actionsPeer rehearsal actions = do
  requireRecords quote "SSE replay inventory" (filter (not . T.null) (passRows "PASS SSE " rehearsal))
    [sseVariants,"reconnect and inclusive checkpoint","refusals and callback failure"]
  let expected = [label <> " " <> count <> " connection(s)"
                 | (count,cases) <- [("1",oneConnection),("2",twoConnections)], label <- cases]
        ++ [mode <> " validation and replay without network entry" | mode <- runtimes]
        ++ [mode <> " " <> label <> " " <> variable <> " redacted without network entry"
           | mode <- runtimes, label <- ["bad-proxy","bad-proxy-budget"]
           , variable <- ["HTTPS_PROXY","https_proxy","http_proxy"]]
  requireRecords quote "SSE peer inventory" (passRows "PASS " actions) expected

decimal :: Int -> Text
decimal = T.pack . show

mustReject :: Text -> Check -> Check
mustReject label (Right ()) = Left ("negative control passed: " <> label)
mustReject _ (Left _) = Right ()

rejectControl :: Text -> (Text -> Check) -> Text -> Text -> Text -> IO ()
rejectControl label check source before after = do
  checked (require (T.count before source == 1) ("negative control needs exactly one source row for " <> label))
  checked (mustReject label (check (T.replace before after source)))
  T.putStrLn ("Negative control rejected: " <> label)

rowControls :: Text -> (Text -> Check) -> (Text -> Text) -> Text -> IO ()
rowControls kind check wrong source = do
  let rows = T.splitOn "\n" source
      locations = [(i,row) | (i,row) <- zip [0..] rows, "PASS " `T.isPrefixOf` row]
  forM_ locations $ \(i,row) -> do
    let (before,after) = splitAt i rows
        checkChanged replacement = check (T.intercalate "\n" (before ++ replacement ++ drop 1 after))
    checked (mustReject (kind <> " deletion of " <> row) (checkChanged []))
    checked (mustReject (kind <> " wrong result for " <> row) (checkChanged [wrong row]))
  T.putStrLn (kind <> " negative controls rejected: deletion and wrong result for each of " <> decimal (length locations) <> " rows")

wrongRest :: Text -> Text
wrongRest row = case splitRest (T.drop 5 row) of
  [runtime,operation,label,result] -> T.intercalate " "
    ["PASS",runtime,operation,label,if "Left " `T.isPrefixOf` result then "Right ()" else "Left MalformedHistoryPage"]
  _ -> row

wrongActions :: Text -> Text
wrongActions = T.replace "without network entry" "after network entry"
             . T.replace "1 connection(s)" "0 connection(s)"
             . T.replace "2 connection(s)" "0 connection(s)"

reconcile :: FilePath -> FilePath -> Bool -> IO ()
reconcile variantsPath work installedOnly = do
  let fixtures = work </> "alpaca-market-data-demo" </> "fixtures"
      multiBars = "PASS REST GET /v2/stocks/bars\n"
  rehearsal <- readUtf8 (work </> "rehearsal.log")
  inventory <- readUtf8 (fixtures </> "basic-rest.txt")
  checked (installedRest inventory rehearsal)
  T.putStrLn "Installed REST inventory: 49 exact method and path results"
  checked (require (T.count multiBars rehearsal == 1) "negative control needs exactly one multi-symbol stock bars row")
  rejectControl "replaced single-symbol stock bars with duplicate multi-symbol stock bars"
    (installedRest inventory) rehearsal "PASS REST GET /v2/stocks/{symbol}/bars\n" multiBars
  unless installedOnly $ do
    cases <- B.readFile (fixtures </> "rest.json") >>= checked . fixtureCases
    variants <- readUtf8 variantsPath
    history <- readUtf8 (work </> "peer-history.log")
    stream <- readUtf8 (work </> "peer-stream.log")
    actions <- readUtf8 (work </> "peer-actions.log")
    expected <- checked (restExpectations cases variants)
    checked (restPeer expected history)
    T.putStrLn ("REST peer inventory: 49 routes on each runtime and " <> decimal (length expected) <> " exact results")
    checked (streamPeer rehearsal stream)
    T.putStrLn "WebSocket peer inventory: nine production paths plus FAKEPACA, all replay channels and lifecycle results"
    checked (actionsPeer rehearsal actions)
    T.putStrLn ("SSE peer inventory: all 16 replay discriminators and " <> decimal (length (passRows "PASS " actions)) <> " exact peer results")
    rowControls "REST" (restPeer expected) wrongRest history
    rowControls "SSE" (actionsPeer rehearsal) wrongActions actions
    rejectControl "omitted indicative quotes" (`streamPeer` stream) rehearsal
      "PASS WebSocket /v1beta1/indicative trades,quotes\n" "PASS WebSocket /v1beta1/indicative trades\n"
    rejectControl "missing WebSocket cancellation" (streamPeer rehearsal) stream
      "PASS threaded iex cancel, 2 connection(s), Right ()\n" ""
    let variantsRow = "PASS SSE " <> sseVariants <> "\n"
    rejectControl "missing installed SSE variants result" (`actionsPeer` actions) rehearsal variantsRow ""
    rejectControl "missing installed SSE discriminator" (`actionsPeer` actions) rehearsal variantsRow
      (T.dropEnd 1 (fst (T.breakOnEnd "," variantsRow)) <> "\n")
