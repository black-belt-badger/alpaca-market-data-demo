#!/usr/bin/env bash
# Run from the repository root with the trusted comparison commit and fresh archives.
set -euo pipefail
if [[ $# != 3 ]]; then
    echo "Usage: $0 BASE_COMMIT CABAL_SDIST STACK_SDIST" >&2
    exit 2
fi
base=$1
locked=(stack --stack-yaml stack-python-guard.yaml --system-ghc --no-install-ghc --lock-file=error-on-write)
snapshot=$("${locked[@]}" path --snapshot-install-root)
guard="$snapshot/bin/python-guard"
if [[ ! -x "$guard" ]]; then
    "${locked[@]}" build --no-copy-bins python-guard
fi
mode=(check . "$base")
# This exact predecessor has no policy. Bind its first baseline to the reviewed index blob.
if [[ "$base" == f6ecd7559478c07ddfa5358cff90a82ab16be6c7 ]]; then
    git --no-replace-objects cat-file -e "$base^{commit}"
    [[ $(git --no-replace-objects rev-parse --verify :.python-guard.jsonl) == fc473e57b08713e909cfd845056ad16b3ae38aa0 ]] || {
        echo "Unexpected initial Python guard baseline" >&2
        exit 1
    }
    mode=(validate .)
elif cmp -s <(git --no-replace-objects show "$base:.python-guard.jsonl" |
    sed 's|"path":"alpaca-market-data-demo-0[.]1[.]0[.]0/|"path":"alpaca-market-data-demo-0.1.0.1/|g') \
    <(git --no-replace-objects show :.python-guard.jsonl) &&
    ! git --no-replace-objects diff --cached --quiet "$base" -- .python-guard.jsonl; then
    # The patch release changes only the root directory of archived entries.
    mode=(validate .)
fi
exec "$guard" "${mode[@]}" --archive cabal "$2" --archive stack "$3"
