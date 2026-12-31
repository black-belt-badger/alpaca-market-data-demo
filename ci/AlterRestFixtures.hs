{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Data.Aeson (Object, Value(..), eitherDecodeStrict', encode, withArray, withObject, withScientific, (.:))
import Data.Aeson.Key (Key)
import qualified Data.Aeson.KeyMap as Keys
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as Lazy
import qualified Data.Vector as Vector
import System.Environment (getArgs)
import System.Exit (die)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [file] -> do
      bytes <- B.readFile file
      changed <- either die pure (eitherDecodeStrict' bytes >>= parseEither mutateFixtures)
      Lazy.writeFile file (encode changed)
    _ -> die "Usage: runghc ci/AlterRestFixtures.hs REST_FIXTURE_COPY"

mutateFixtures :: Value -> Parser Value
mutateFixtures = withObject "REST fixtures" $ \rows -> do
  stock <- updateObject "StockLatestBarSingle" (update "replies" (withArray "stock replies" changeStock)) rows
  bars <- updateObject "CryptoLatestBars" copyFirstReply stock
  Object <$> updateObject "CryptoLatestQuotes" copyFirstReply bars
  where
    changeStock replies = case replies Vector.!? 0 of
      Nothing -> fail "StockLatestBarSingle requires a first reply"
      Just first -> do
        changed <- withObject "stock reply" (updateObject "bar" (update "v" increment)) first
        pure (Array (replies Vector.// [(0, Object changed)]))
    increment = withScientific "stock volume" (pure . Number . (+ 1))
    copyFirstReply row = do
      replies <- row .: "replies"
      case replies Vector.!? 0 of
        Nothing -> fail "Crypto fixture requires a first reply"
        Just first -> pure (Keys.insert "empty" first row)

update :: Key -> (Value -> Parser Value) -> Object -> Parser Object
update key change row = do
  value <- row .: key >>= change
  pure (Keys.insert key value row)

updateObject :: Key -> (Object -> Parser Object) -> Object -> Parser Object
updateObject key change = update key (withObject "fixture object" (fmap Object . change))
