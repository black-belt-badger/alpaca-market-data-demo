#!/usr/bin/env bash
# Supply a new directory to retain the archives, build, install and replay logs.
set -euo pipefail
shopt -s nullglob
demo=$(CDPATH= cd -P -- "$(dirname "$0")/.." && pwd -P)
object_repo=$demo
if [[ -n ${DEMO_TREE:-} ]]; then
  # Resolve the originating worktree even when the caller uses a symlink.
  object_repo=${DEMO_OBJECT_REPO:?Set DEMO_OBJECT_REPO to the Git checkout containing DEMO_TREE}
  object_repo=$(git -C "$object_repo" rev-parse --show-toplevel)
  object_repo=$(CDPATH= cd -P -- "$object_repo" && pwd -P)
fi

require_external_build_path() {
  case "$1/" in
    "${demo%/}/"*|"${object_repo%/}/"*)
      echo "Use a build directory outside the Demo checkout." >&2
      exit 2
      ;;
  esac
}

if (( $# > 1 )); then
  echo "Usage: bash ci/verify.sh [new-directory]" >&2
  exit 2
fi

# Cabal and GHC use TMPDIR even when the receipt directory is explicit.
TMPDIR=$(CDPATH= cd -P -- "${TMPDIR:-/tmp}" && pwd -P)
require_external_build_path "$TMPDIR"
export TMPDIR

if (( $# == 0 )); then
  work=$(mktemp -d -- "${TMPDIR%/}/tmp.XXXXXXXXXX")
  trap 'rm -rf -- "$work"' EXIT
else
  test -n "$1"
  parent=$(CDPATH= cd -P -- "$(dirname -- "$1")" && pwd -P)
  work="${parent%/}/$(basename -- "$1")"
  require_external_build_path "$work"
  mkdir -- "$work"
fi

libraries=$(cd "${LIBRARY_REPOS:-$demo/..}" && pwd -P)

unset APCA_API_KEY_ID APCA_API_SECRET_KEY ALPACA_MARKET_DATA_API_LIVE
packages=(alpaca-market-data-api alpaca-market-data-client alpaca-market-data-demo)
mkdir "$work/source"
while read -r name revision; do
  repo="$libraries/$name"
  test "$(git -C "$repo" rev-parse --verify "$revision^{commit}")" = "$revision"
  mkdir "$work/source/$name"
  git -C "$repo" archive "$revision" | tar -xf - -C "$work/source/$name"
  printf '%s %s\n' "$name" "$revision"
done < "$demo/ci/library-revisions" > "$work/revisions"

mkdir "$work/source/alpaca-market-data-demo"
if [[ -n ${DEMO_TREE:-} ]]; then
  # The worker provides a private-index checkout of a frozen candidate.
  test "$(git -C "$object_repo" cat-file -t "$DEMO_TREE")" = tree
  git -C "$object_repo" archive "$DEMO_TREE" | tar -xf - -C "$work/source/alpaca-market-data-demo"
  diff -r "$demo" "$work/source/alpaca-market-data-demo"
  printf 'alpaca-market-data-demo tree %s\n' "$DEMO_TREE" >> "$work/revisions"
else
  head=$(git -C "$demo" rev-parse HEAD)
  git -C "$demo" archive "$head" | tar -xf - -C "$work/source/alpaca-market-data-demo"
  printf 'alpaca-market-data-demo commit %s\n' "$head" >> "$work/revisions"
fi

for package in "${packages[@]}"; do
  (
    cd "$work/source/$package"
    cabal check
    if [[ ${VERIFY_HPACK:-0} == 1 ]]; then
      hpack - | cmp - "$package.cabal"
    fi
  )
done

cd "$work/source/alpaca-market-data-demo"
cabal sdist all --output-directory="$work"
source_demo=$PWD
source_fixtures="$source_demo/fixtures"
cd "$work"
stack --stack-yaml "$source_demo/stack-source-archive.yaml" --system-ghc --no-install-ghc \
  --lock-file=error-on-write exec -- ghc -v0 -Wall -Werror -threaded -package source-archive \
  -outputdir "$work/archive-tool-build" -o "$work/stage-source-archive" "$source_demo/ci/StageSourceArchive.hs"
if [[ ${VERIFY_STACK:-0} == 1 ]]; then
  mkdir "$work/stack-archives"
fi
for package in "${packages[@]}"; do
  archives=("$package"-[0-9]*.tar.gz)
  test "${#archives[@]}" -eq 1
  archive=${archives[0]}
  top=${archive%.tar.gz}
  source="$work/source/$package"
  stage="$work/staged-$package"
  sha256sum "$archive" | tee -a SHA256SUMS
  (cd "$source" && cabal sdist --ignore-project --list-only --null-sep -o -) |
    timeout 30 "$work/stage-source-archive" "$source" "$top" "$work/$archive" "$stage"
  mv -- "$stage/$top" "$work/$package"
  rmdir -- "$stage"
  if [[ ${VERIFY_STACK:-0} == 1 ]]; then
    cp -a -- "$work/$package" "$work/stack-archives/$package"
  fi
done
diff -r "$source_fixtures" alpaca-market-data-demo/fixtures
(
  cd alpaca-market-data-demo
  diff -u <(awk '{print $2}' ci/fixture-sha256sums) <(find fixtures -type f | LC_ALL=C sort)
  sha256sum --strict -c ci/fixture-sha256sums
)
runghc -Wall -Werror alpaca-market-data-demo/ci/CheckGuideLinks.hs alpaca-market-data-demo
echo "packages: ${packages[*]}" > cabal.project
cabal_flags=()
if [[ ${CABAL_OFFLINE:-0} == 1 ]]; then
  cabal_flags+=(--offline)
fi
if [[ -n ${CABAL_INDEX_STATE:-} ]]; then
  cabal_flags+=(--index-state="$CABAL_INDEX_STATE")
fi
cabal test all --enable-tests --ghc-options=-Werror --test-show-details=direct "${cabal_flags[@]}"
bash alpaca-market-data-demo/ci/check-dividend.sh "${cabal_flags[@]}"
cabal install exe:alpaca-market-data-demo --installdir="$work/bin" --install-method=copy "${cabal_flags[@]}"

exe="$work/bin/alpaca-market-data-demo"
mkdir "$work/empty"
cd "$work/empty"
env -i "$exe" --help | tee "$work/help.log"
env -i "$exe" > "$work/default.log"
env -i "$exe" --offline > "$work/offline.log"
cmp "$work/default.log" "$work/offline.log"
test "$(grep -Fxc 'Subscription confirmed.' "$work/offline.log")" -eq 2
grep -Fxq 'Connection lost. Possible gap in bar history.' "$work/offline.log"
grep -Fq '15:04:00 UTC' "$work/offline.log"
grep -Fxq 'Stream complete.' "$work/offline.log"
cat "$work/offline.log"

env -i "$exe" --rehearse > "$work/rehearsal.log"
(
  cd "$work"
  cabal exec "${cabal_flags[@]}" -- runghc -Wall -Werror \
    alpaca-market-data-demo/ci/ReconcilePeers.hs alpaca-market-data-demo/ci/rest-peer-variants.tsv \
    "$work" --installed-rest-only
)
grep -Fxq 'Rehearsal: 64 scenarios, 0 failed.' "$work/rehearsal.log"
env -i "$exe" --rehearse 'SSE GET' > "$work/sse.log"
grep -Fxq 'Rehearsal: 1 scenario, 0 failed.' "$work/sse.log"
status=0
env -i "$exe" --rehearse 'no-such-route' > /dev/null 2> "$work/selector.err" || status=$?
test "$status" -eq 1
grep -Fxq 'No matching rehearsal scenarios.' "$work/selector.err"

# Change only the first MSFT volume in a disposable copy of page two.
# Cabal's data directory override is confined to this invocation.
mkdir "$work/invalid"
cp -R "$work/alpaca-market-data-demo/fixtures" "$work/invalid/"
sed 's/"v":756,/"v":"756",/' "$work/alpaca-market-data-demo/fixtures/history-2.json" \
  > "$work/invalid/fixtures/history-2.json"
status=0
env -i alpaca_market_data_demo_datadir="$work/invalid" "$exe" --offline \
  > "$work/invalid.log" 2> "$work/invalid.err" || status=$?
echo "Invalid page two: exit $status (expected 1)"
test "$status" -eq 1
printf '%s\n' 'History failed: MalformedHistoryPage' | diff -u - "$work/invalid.err"
head -n 1 "$work/offline.log" | diff -u - "$work/invalid.log"
cat "$work/invalid.err"

if [[ ${VERIFY_STACK:-0} == 1 ]]; then
  bash "$demo/ci/loopback-only.sh" bash "$demo/ci/verify-stack.sh" "$work"
fi

# Check UTF-8 fixture handling and typed result assertions in each install.
# Every deliberate mutation should fail just its own scenario.
for locale in C C.utf8; do
  control="$work/invalid-matrix-$locale"
  mkdir "$control"
  cp -R "$work/alpaca-market-data-demo/fixtures" "$control/"
  (
    cd "$work"
    LC_ALL="$locale" cabal exec "${cabal_flags[@]}" -- runghc -Wall -Werror \
      alpaca-market-data-demo/ci/AlterRestFixtures.hs "$control/fixtures/rest.json"
  )
  for install in bin stack-bin; do
    candidate="$work/$install/alpaca-market-data-demo"
    if [[ $install == stack-bin && ${VERIFY_STACK:-0} != 1 ]]; then
      continue
    fi
    log="$work/invalid-matrix-$locale-$install"
    status=0
    env -i LC_ALL="$locale" alpaca_market_data_demo_datadir="$control" "$candidate" --rehearse \
      > "$log.log" 2> "$log.err" || status=$?
    test "$status" -eq 1
    test "$(grep -c '^PASS ' "$log.log")" -eq 61
    test "$(grep -c '^FAIL ' "$log.err")" -eq 3
    grep -Fq 'FAIL REST GET /v2/stocks/{symbol}/bars/latest (' "$log.err"
    grep -Fq 'FAIL REST GET /v1beta3/crypto/{loc}/latest/bars (' "$log.err"
    grep -Fq 'FAIL REST GET /v1beta3/crypto/{loc}/latest/quotes (' "$log.err"
    grep -Fxq 'Rehearsal: 64 scenarios, 3 failed.' "$log.log"
    echo "Changed typed REST results ($locale, $install): exit $status with three expected failures"
  done
done
(cd "$work" && sha256sum -c SHA256SUMS)
