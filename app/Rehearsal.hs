module Rehearsal (rehearse) where

import Control.Exception (IOException, try)
import Control.Monad (forM, unless, when)
import Data.List (isPrefixOf)
import System.Exit (die)
import System.IO (hPutStrLn, stderr)

import Rehearsal.Actions (actionScenarios)
import Rehearsal.Rest (restScenarios)
import Rehearsal.Streams (streamScenarios)

-- A prefix can select one route or a family from the complete offline matrix.
rehearse :: Maybe String -> IO ()
rehearse prefix = do
  rest <- restScenarios
  let cases = filter (maybe (const True) isPrefixOf prefix . fst) (rest ++ actionScenarios ++ streamScenarios)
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
