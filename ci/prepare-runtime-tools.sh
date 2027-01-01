#!/usr/bin/env bash
# Populate the locked tool cache before entering the offline namespace.
set -euo pipefail
umask 077

demo=$(CDPATH= cd -P -- "$(dirname "$0")/.." && pwd -P)
client="${LIBRARY_REPOS:-$demo/..}/alpaca-market-data-client"
revision=$(awk '$1 == "alpaca-market-data-client" {print $2}' "$demo/ci/library-revisions")
test "$(git -C "$client" rev-parse --verify "$revision^{commit}")" = "$revision"

config=stack-runtime-tools.yaml
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
for file in "$config" "$config.lock"; do
  git -C "$client" show "$revision:$file" > "$scratch/$file"
done
printf 'Preparing the actions supervisor from Client %s\n' "$revision"
cd "$scratch"
stack --stack-yaml "$config" --system-ghc --no-install-ghc \
  --lock-file error-on-write build --no-copy-bins interactive-process
