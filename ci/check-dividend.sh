#!/usr/bin/env bash
# Run in a prepared Cabal project. The caller supplies any Cabal flags.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
mkdir -m 700 dividend-check
cabal exec "$@" -- ghc -Wall -Wmissing-signatures -Werror -i \
  -package alpaca-market-data-api -package alpaca-market-data-client \
  -outputdir dividend-check -o dividend-check/consumer "$here/DividendCheckpoint.hs"
cd dividend-check
env -i ./consumer begin
cp dividend original
env -i ./consumer resume
cp dividend revised
env -i ./consumer repeat
cmp dividend revised
# A truncated on-disk record must fail before replay, leaving it untouched.
mkdir broken
head -c 12 original > broken/dividend
(
  cd broken
  status=0
  env -i ../consumer resume 2>diagnostic || status=$?
  test "$status" = 1
  grep -Fxq 'Invalid dividend checkpoint' diagnostic
  head -c 12 ../original | cmp - dividend
)
echo 'PASS dividend callback failure, restart, overlap, terminal replay and truncated state'
