module Main (main) where

import Control.Monad (forM_, unless)
import Data.Char (isAlphaNum, toLower)
import Data.List (isPrefixOf, stripPrefix)
import System.Directory (canonicalizePath, doesPathExist)
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath (isAbsolute, splitDirectories, takeDirectory, (</>), makeRelative)
import System.IO (IOMode(ReadMode), hGetContents', hSetEncoding, hSetNewlineMode,
                  universalNewlineMode, utf8, withFile)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [directory] -> canonicalizePath directory >>= checkGuides
    _ -> die "Usage: runghc ci/CheckGuideLinks.hs PACKAGED_ROOT"

checkGuides :: FilePath -> IO ()
checkGuides root = do
  let guides = ["README.md", "CONTRIBUTING.md", "REHEARSAL.md", "FIXTURE-PROVENANCE.md",
                "AGENTS.md", ".agents/workflow-v1.md", ".agents/reviewer-brief.md"]
  forM_ guides $ \guide -> do
    let source = root </> guide
    contents <- readUtf8 source
    forM_ (inlineLinks contents) $ \link ->
      unless (any (`isPrefixOf` link) ["https://", "http://"]) $ do
        let (path, suffix) = break (== '#') link
            fragment = drop 1 suffix
        target <- if null path then pure source else canonicalizePath (takeDirectory source </> path)
        let relative = makeRelative root target
            contained = not (isAbsolute relative) && ".." `notElem` splitDirectories relative
        exists <- doesPathExist target
        unless (contained && exists) $
          die (guide ++ ": missing packaged link target " ++ link)
        unless (null fragment) $ do
          headings <- readUtf8 target
          unless (fragment `elem` anchors headings) $
            die (guide ++ ": missing packaged link anchor " ++ link)
  putStrLn "Packaged verification guide links passed"

-- Match the existing guide convention: inline destinations without literal spaces.
inlineLinks :: String -> [String]
inlineLinks [] = []
inlineLinks (']' : '(' : rest) =
  case break (`elem` [' ', ')']) rest of
    (link, ')' : following) | not (null link) -> link : inlineLinks following
    _ -> inlineLinks rest
inlineLinks (_ : rest) = inlineLinks rest

-- The shipped guides use ATX headings and unsuffixed, case-folded anchors.
anchors :: String -> [String]
anchors source =
  [map hyphenate (filter anchorChar (map toLower heading))
  | line <- lines source
  , let (hashes, suffix) = span (== '#') line
  , not (null hashes)
  , Just heading <- [stripPrefix " " suffix]
  , not (null heading)]
  where
    anchorChar c = isAlphaNum c || c `elem` "_ -"
    hyphenate ' ' = '-'
    hyphenate c = c

readUtf8 :: FilePath -> IO String
readUtf8 path = withFile path ReadMode $ \handle -> do
  hSetEncoding handle utf8
  hSetNewlineMode handle universalNewlineMode
  hGetContents' handle
