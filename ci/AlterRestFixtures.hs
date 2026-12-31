{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Data.Aeson (Object, Value(..), eitherDecodeStrict', encode, toJSON, withArray, withObject, withScientific, (.:))
import Data.Aeson.Key (Key)
import qualified Data.Aeson.KeyMap as Keys
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as Lazy
import Data.Foldable (toList)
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
    changeStock replies = case toList replies of
      [] -> fail "StockLatestBarSingle requires a first reply"
      first : remaining -> do
        changed <- withObject "stock reply" (updateObject "bar" (update "v" increment)) first
        pure (toJSON (Object changed : remaining))
    increment = withScientific "stock volume" (pure . Number . (+ 1))
    copyFirstReply row = do
      replies <- row .: "replies" :: Parser [Value]
      case replies of
        [] -> fail "Crypto fixture requires a first reply"
        first : _ -> pure (Keys.insert "empty" first row)

update :: Key -> (Value -> Parser Value) -> Object -> Parser Object
update key change row = do
  value <- row .: key >>= change
  pure (Keys.insert key value row)

updateObject :: Key -> (Object -> Parser Object) -> Object -> Parser Object
updateObject key change = update key (withObject "fixture object" (fmap Object . change))
