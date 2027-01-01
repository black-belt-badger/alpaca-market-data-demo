{-# LANGUAGE OverloadedStrings #-}

-- | Offline consumer for a single synthetic cash dividend and its revision.
-- The shell driver runs each phase in a separate process in a fresh directory.
module Main (main) where

import Alpaca.Client
import Alpaca.Decimal (decimalText)
import Alpaca.MarketData.CorporateActions
import Alpaca.Streaming.CorporateActions
import Control.Exception (bracket)
import Control.Monad (unless, when)
import qualified Data.ByteString.Char8 as BS
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as Encoding
import Data.Time (UTCTime (..), fromGregorian)
import System.Directory (doesPathExist, renameFile)
import System.Environment (getArgs)
import System.Exit (die)
import System.Posix.IO (OpenMode (ReadOnly), closeFd, defaultFileFlags, openFd)
import System.Posix.Unistd (fileSynchronise)

-- The rate and cursor form a single replaceable record. A crash between
-- separate writes must never acknowledge an effect that was not stored.
syncPath :: FilePath -> IO ()
syncPath path = bracket (openFd path ReadOnly defaultFileFlags) closeFd fileSynchronise

store :: EventId -> Text -> IO ()
store key value = do
  BS.writeFile "pending" (record key value)
  syncPath "pending"
  renameFile "pending" "dividend"
  syncPath "."

record :: EventId -> Text -> BS.ByteString
record key value = Encoding.encodeUtf8 (eventIdText key <> " " <> value <> "\n")

-- Both emissions refer to the same action. The overlapping first emission
-- must be suppressed by the Client after the checkpoint has been reloaded.
reply :: ActionReply
reply = ActionReply 200 [("Content-Type","text/event-stream")]
  [emission "01" "insert" "0.05", emission "02" "update" "0.06"]
  where
    emission suffix operation amount = BS.concat
      [ "data: {\"event_id\":\"000000000000000000000000", suffix
      , "\",\"at\":\"2024-02-03T00:00:00Z\",\"region\":\"us\","
      , "\"event_type\":\"cash_dividend_corporateaction_event\",\"action\":\"", operation
      , "\",\"ca\":{\"symbol\":\"KITE\",\"cusip\":\"101\",\"ex_date\":\"2024-02-08\","
      , "\"rate\":\"", amount, "\",\"special\":false,\"foreign\":false,"
      , "\"id\":\"00000000-0000-4000-8000-000000000001\",\"process_date\":\"2024-02-02\"}}\n\n" ]

-- | Fail before committing the second event, recover, then verify a no-op replay.
main :: IO ()
main = do
  let cursor n = either (die . T.unpack) pure (parseEventId (T.justifyRight 26 '0' n))
  one <- cursor "1"
  two <- cursor "2"
  args <- getArgs
  let first = record one "0.05"
      revised = record two "0.06"
      load = do
        bytes <- BS.readFile "dividend"
        case BS.words bytes of
          [raw,_] -> case Encoding.decodeUtf8' raw of
            Right txt | Right key <- parseEventId txt
                      , bytes == first || bytes == revised -> pure (Just key)
            _ -> die "Invalid dividend checkpoint"
          _ -> die "Invalid dividend checkpoint"
  (saved, expected, final, outcome) <- case args of
    ["begin"] -> do
      exists <- doesPathExist "dividend"
      when exists (die "Expected a new checkpoint directory")
      pure (Nothing, [one,two], one, Left ActionCallbackFailed)
    ["resume"] -> do
      key <- load
      unless (key == Just one) (die "Expected first checkpoint")
      pure (key, [two], two, Right ())
    ["repeat"] -> do
      key <- load
      unless (key == Just two) (die "Expected revised checkpoint")
      pure (key, [], two, Right ())
    _ -> die "Expected begin, resume or repeat"
  let selection = liveActions { streamTypes = [CashDividendType], streamRegion = Just US
                              , streamReplay = SinceId one (Just two) }
      now = UTCTime (fromGregorian 2024 2 4) 0
  seen <- newIORef []
  result <- replayCorporateActions now [reply] selection saved 0 $ \notice -> case notice of
    ActionOpened _ -> pure Continue
    ActionGap {} -> fail "Unexpected gap"
    ActionReceived event -> case actionDetails (eventAction event) of
      CashDividend {rate = amount} -> do
        let key = eventId event
        modifyIORef' seen (key :)
        when (saved == Nothing && key == two) (fail "Simulated failed update")
        store key (decimalText amount)
        pure Continue
      _ -> fail "Unexpected action"
  actual <- reverse <$> readIORef seen
  bytes <- BS.readFile "dividend"
  unless (actual == expected && result == ActionResult (Just final) outcome
          && bytes == (if final == one then first else revised)) $
    die "Unexpected dividend callbacks, result or durable state"
