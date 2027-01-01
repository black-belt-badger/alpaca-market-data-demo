module Rehearsal (rehearse) where

import Control.Exception (IOException, throwIO, try)
import Control.Monad (forM, unless, when)
import Data.List (isPrefixOf)
import System.Exit (die)
import System.IO (hPutStrLn, stderr)

import Rehearsal.Actions (actionScenarios)
import Rehearsal.Rest (restScenarios)
import Rehearsal.Streams (streamScenarios)

-- | Run all packaged scenarios or select names by a case-sensitive prefix.
-- A missing match fails. Report each scenario's IO failure and continue
-- with the remaining matches before returning a failing exit status.
rehearse :: Maybe String -> IO ()
rehearse prefix = do
  rest <- if maybe True selectsRest prefix then loadRest else pure []
  let cases = rest ++ selected (actionScenarios ++ streamScenarios)
  when (null cases) (die "No matching rehearsal scenarios.")
  results <- forM cases $ \(label, scenario) -> do
    result <- try scenario :: IO (Either IOException ())
    case result of
      Right () -> putStrLn ("PASS " ++ label) >> pure True
      Left problem -> hPutStrLn stderr ("FAIL " ++ label ++ " (" ++ show problem ++ ")") >> pure False
  let failures = length (filter not results)
  let noun = if length results == 1 then " scenario" else " scenarios"
  putStrLn ("Rehearsal: " ++ show (length results) ++ noun ++ ", " ++ show failures ++ " failed.")
  unless (failures == 0) (die "Offline rehearsal failed.")

  where
    selected = filter (maybe (const True) isPrefixOf prefix . fst)
    selectsRest value = value `isPrefixOf` "REST GET " || "REST GET " `isPrefixOf` value
    loadRest = do
      result <- try restScenarios :: IO (Either IOException [(String, IO ())])
      pure $ case result of
        Right cases -> selected cases
        Left problem -> [("REST fixture catalog", throwIO problem)]
