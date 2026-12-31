#!/usr/bin/env bash
# Call through ci/loopback-only.sh after preparing the locked Stack cache.
set -euo pipefail
test "$(ip -o link show | cut -d" " -f2)" = lo:
test -z "$(ip -4 route show default)"
test -z "$(ip -6 route show default)"
work=$(cd "$1" && pwd -P)
mkdir "$work/stack-archives"
for package in alpaca-market-data-api alpaca-market-data-client alpaca-market-data-demo; do
  mkdir "$work/stack-archives/$package"
  tar -xzf "$work/$package"-[0-9]*.tar.gz --strip-components=1 -C "$work/stack-archives/$package"
done
cd "$work/stack-archives/alpaca-market-data-demo"
stack_flags=(--system-ghc --no-install-ghc --lock-file error-on-write)
stack "${stack_flags[@]}" test --ghc-options=-Werror
stack "${stack_flags[@]}" build --copy-bins --local-bin-path "$work/stack-bin" alpaca-market-data-demo:exe:alpaca-market-data-demo
exe="$work/stack-bin/alpaca-market-data-demo"
(
  cd "$work/empty"
  env -i "$exe" > "$work/stack-default.log"
  env -i "$exe" --offline | cmp - "$work/offline.log"
  cmp "$work/stack-default.log" "$work/default.log"
  env -i "$exe" --rehearse | cmp - "$work/rehearsal.log"
)

# These separately linked public callers check real wire operations,
# including both GHC runtimes. Keep the upstream peer expectations pinned.
cd "$work/stack-archives/alpaca-market-data-client"
for peer in actions stream history; do
  runghc -Wall -Werror scripts/CheckRuntimes.hs "$peer" 2>&1 | tee "$work/peer-$peer.log"
done
cd "$work/stack-archives/alpaca-market-data-demo"
for locale in C C.utf8; do
  LC_ALL="$locale" stack "${stack_flags[@]}" exec -- runghc -package=aeson -Wall -Werror \
    ci/ReconcilePeers.hs ci/rest-peer-variants.tsv "$work" | tee "$work/peer-inventory-$locale.log"
done
