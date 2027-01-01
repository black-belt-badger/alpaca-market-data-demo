module Main (main) where

import Data.List (isInfixOf, isPrefixOf, sort)
import Paths_alpaca_market_data_demo (getDataFileName)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.Process (proc, readCreateProcessWithExitCode, CreateProcess (env))
import Test.Hspec

-- | Exercise the packaged command as a caller. Check stdout, stderr and exit
-- status separately, including rejection before authenticated transport.
main :: IO ()
main = hspec $ describe "alpaca-market-data-demo" $ do
  it "replays both history pages, a batch and a reconnect with a visible gap" $ do
    (status, out, err) <- invoke []
    err `shouldBe` ""
    status `shouldBe` ExitSuccess
    let rows = lines out
    length (filter ("Page 1 " `isPrefixOf`) rows) `shouldBe` 2
    length (filter ("Page 2 " `isPrefixOf`) rows) `shouldBe` 2
    out `shouldSatisfy` isInfixOf "End of history."
    let events = drop 1 (dropWhile (not . isPrefixOf "IEX replay") rows)
    map (take 2 . words) events `shouldBe`
      [ ["Subscription", "confirmed."]
      , ["Stream", "AAPL"]
      , ["Stream", "MSFT"]
      , ["Connection", "lost."]
      , ["Subscription", "confirmed."]
      , ["Stream", "AAPL"]
      , ["Stream", "complete."]
      ]
    out `shouldSatisfy` isInfixOf "Possible gap"
    out `shouldSatisfy` isInfixOf "15:04:00 UTC"
    invoke ["--offline"] `shouldReturn` (status, out, err)
  it "executes all 49 REST routes, SSE replay and each stream path" $ do
    (status, out, err) <- invoke ["--rehearse"]
    (status, err) `shouldBe` (ExitSuccess, "")
    inventory <- lines <$> (getDataFileName "fixtures/basic-rest.txt" >>= readFile)
    let rows = lines out
        routes = [path | path : _ <- map words inventory]
    sort (filter ("PASS REST " `isPrefixOf`) rows)
      `shouldBe` sort (map ("PASS REST GET " ++) routes)
    length (filter ("PASS SSE " `isPrefixOf`) rows) `shouldBe` 3
    length (filter ("PASS WebSocket /" `isPrefixOf`) rows) `shouldBe` 9
    rows `shouldContain` ["PASS WebSocket test /v2/test trades,quotes,bars"]
    last rows `shouldBe` "Rehearsal: 64 scenarios, 0 failed."
    invoke ["--rehearse"] `shouldReturn` (status, out, err)
  it "selects a route by prefix and reports an unknown selection" $ do
    invoke ["--rehearse", "WebSocket /v1beta1/indicative"] `shouldReturn`
      (ExitSuccess, "PASS WebSocket /v1beta1/indicative trades,quotes\nRehearsal: 1 scenario, 0 failed.\n", "")
    invoke ["--rehearse", "missing selection"] `shouldReturn`
      (ExitFailure 1, "", "No matching rehearsal scenarios.\n")
  it "skips unrelated REST fixtures and reports them when they are selected" $ do
    environment <- getEnvironment
    helpPath <- getDataFileName "fixtures/basic-rest.txt"
    let dataVariable = "alpaca_market_data_demo_datadir"
        run args = readCreateProcessWithExitCode
          (proc "alpaca-market-data-demo" args)
            {env = Just ((dataVariable, helpPath) : filter ((/= dataVariable) . fst) environment)} ""
    (status, out, err) <- run ["--rehearse", "WebSocket failures"]
    (status, err) `shouldBe` (ExitSuccess, "")
    out `shouldSatisfy` isInfixOf "Rehearsal: 1 scenario, 0 failed."
    (failed, summary, errors) <- run ["--rehearse", "REST"]
    failed `shouldBe` ExitFailure 1
    summary `shouldBe` "Rehearsal: 1 scenario, 1 failed.\n"
    errors `shouldSatisfy` isInfixOf "FAIL REST fixture catalog"
  it "explains live modes without sending any requests" $ do
    (status, out, _) <- invoke ["--help"]
    status `shouldBe` ExitSuccess
    out `shouldSatisfy` isInfixOf "--live-crypto"
  it "rejects misspelled arguments" $ do
    (status, _, _) <- invoke ["--live"]
    status `shouldBe` ExitFailure 1
  it "requires explicit credentials for stock and stream access" $
    mapM_ checkCredentials ["--live-stocks", "--live-test"]
  where
    invoke args = readCreateProcessWithExitCode (proc "alpaca-market-data-demo" args) ""
    checkCredentials option = do
      (status, _, err) <- readCreateProcessWithExitCode
        (proc "alpaca-market-data-demo" [option]) {env = Just []} ""
      status `shouldBe` ExitFailure 1
      err `shouldSatisfy` isInfixOf "APCA_API_KEY_ID"
