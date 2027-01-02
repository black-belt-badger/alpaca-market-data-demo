module Main (main) where

import Data.List (unfoldr)
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath (normalise)
import System.IO (hSetEncoding, stdin, utf8)
import Verification.Archive.Source (Policy(Ollama), againstSource, fileNames, stageArchive)

-- Read Cabal's NUL-delimited list from the exported package source.
main :: IO ()
main = do
  args <- getArgs
  case args of
    [source, top, archive, destination] -> do
      hSetEncoding stdin utf8
      paths <- map normalise . unfoldr nextPath <$> getContents
      verified <- againstSource Ollama source top paths archive
      _ <- stageArchive destination verified
      putStrLn ("Verified " ++ top ++ " (" ++ show (length (fileNames verified)) ++ " files)")
    _ -> die "Usage: stage-source-archive SOURCE PACKAGE_ROOT ARCHIVE DESTINATION"

nextPath :: String -> Maybe (FilePath, String)
nextPath [] = Nothing
nextPath input =
  let (path, rest) = break (== '\0') input
  in Just (path, drop 1 rest)
