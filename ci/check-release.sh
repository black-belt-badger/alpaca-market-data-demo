#!/usr/bin/env bash
# Use trusted, locally staged 0.1.0.1 archives and a prepared Cabal cache.
set -euo pipefail
umask 077
if [[ $# != 2 ]]; then
  echo 'Usage: bash ci/check-release.sh ARCHIVE_DIRECTORY NEW_RECEIPT_DIRECTORY' >&2
  exit 2
fi
here=$(cd "$(dirname "$0")" && pwd -P)
archives=$(cd "$1" && pwd -P)
mkdir -- "$2"
cd -- "$2"
unset APCA_API_KEY_ID APCA_API_SECRET_KEY ALPACA_MARKET_DATA_API_LIVE
for part in api client demo; do
  package=alpaca-market-data-$part
  cp -- "$archives/$package-0.1.0.1.tar.gz" .
done
# The published Demo is fixed. The two library archives are caller-supplied.
echo '3d28ffac428ce4fdc66ff30d44d758563b945a0624519c090cf2ef89560cff4b  alpaca-market-data-demo-0.1.0.1.tar.gz' | sha256sum -c -
sha256sum ./*.tar.gz | tee SHA256SUMS
for part in api client demo; do
  package=alpaca-market-data-$part
  mkdir "$package"
  tar -xzf "$package-0.1.0.1.tar.gz" --strip-components=1 -C "$package"
done
echo 'packages: alpaca-market-data-api alpaca-market-data-client alpaca-market-data-demo' > cabal.project
cabal build --offline -j2 exe:alpaca-market-data-demo
cabal install --offline -j2 exe:alpaca-market-data-demo --installdir="$PWD/bin" --install-method=copy
bash "$here/check-dividend.sh" --offline
exe="$PWD/bin/alpaca-market-data-demo"
mkdir empty
(
  cd empty
  env -i "$exe" >../default.log
  env -i "$exe" --offline >../offline.log
  env -i "$exe" --rehearse >../rehearsal.log
)
cmp default.log offline.log
grep -Fxq 'Rehearsal: 64 scenarios, 0 failed.' rehearsal.log
test "$(grep -c '^PASS ' rehearsal.log)" = 64
awk '
  /^Page 1 +AAPL / { a++ }
  /^Page 2 +MSFT / { b++ }
  /^End of history\.$/ && a == 2 && b == 2 { end++ }
  /^Subscription confirmed\.$/ { sequence = sequence "A" }
  /^Stream +AAPL .*15:02:00 UTC/ { sequence = sequence "B" }
  /^Stream +MSFT .*15:02:00 UTC/ { sequence = sequence "C" }
  /^Connection lost\. Possible gap in bar history\.$/ { sequence = sequence "G" }
  /^Stream +AAPL .*15:04:00 UTC/ { sequence = sequence "D" }
  /^Stream +[A-Z]+ / { bars++ }
  /^Stream complete\.$/ { sequence = sequence "E" }
  END { exit !(a == 2 && b == 2 && end == 1 && bars == 3 && sequence == "ABCGADE") }
' offline.log
mkdir invalid
cp -R alpaca-market-data-demo/fixtures invalid/fixtures
sed -i 's/"v":756,/"v":"756",/' invalid/fixtures/history-2.json
status=0
env -i alpaca_market_data_demo_datadir="$PWD/invalid" "$exe" --offline \
  >invalid.log 2>invalid.err || status=$?
test "$status" = 1
printf '%s\n' 'History failed: MalformedHistoryPage' | cmp - invalid.err
head -n 1 offline.log | cmp - invalid.log
env -i alpaca_market_data_demo_datadir="$PWD/alpaca-market-data-demo" "$exe" --offline | cmp - offline.log
sha256sum -c SHA256SUMS
echo 'PASS released Demo, two pages, missing minute, malformed page and 64 scenarios'
