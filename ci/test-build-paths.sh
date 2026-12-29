#!/usr/bin/env bash
# Exercise delivery preview without the library repositories or toolchain.
set -euo pipefail
ci=$(CDPATH= cd -P -- "$(dirname "$0")" && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

origin="$scratch/originating checkout"
preview="$scratch/frozen export"
git init -q "$origin"
mkdir -p "$origin/ci" "$preview/ci" "$scratch/bin"
cp "$ci/verify.sh" "$origin/ci/"
git -C "$origin" add ci/verify.sh
tree=$(git -C "$origin" write-tree)
git -C "$origin" archive "$tree" | tar -xf - -C "$preview"
ln -s "$origin" "$scratch/origin"
ln -s "$origin/ci" "$scratch/origin-subdir"
ln -s "$preview" "$scratch/preview"

# Fail on any attempt to create output, even if a trap would remove it.
cat > "$scratch/bin/mkdir" <<'SH'
#!/usr/bin/env sh
echo "Unexpected build directory creation" >&2
exit 77
SH
chmod +x "$scratch/bin/mkdir"
ln -s mkdir "$scratch/bin/mktemp"

snapshot() {
  tar -cf - -C "$scratch" "originating checkout" "frozen export" | sha256sum
}
before=$(snapshot)

reject() {
  local label=$1 tmp=$2 status=0
  shift 2
  PATH="$scratch/bin:$PATH" TMPDIR="$tmp" DEMO_TREE="$tree" \
    DEMO_OBJECT_REPO="$scratch/origin-subdir" \
    bash "$preview/ci/verify.sh" "$@" > "$scratch/out" 2> "$scratch/err" || status=$?
  if [[ $status != 2 ]] || [[ $(< "$scratch/err") != 'Use a build directory outside the Demo checkout.' ]]; then
    printf 'FAIL %s (exit %s)\n' "$label" "$status" >&2
    cat "$scratch/err" >&2
    return 1
  fi
  test ! -s "$scratch/out"
  test "$(snapshot)" = "$before"
  printf 'PASS %s refused before directory creation\n' "$label"
}

reject 'explicit path via originating checkout symlink' "$scratch" "$scratch/origin/receipt"
reject 'TMPDIR via originating checkout symlink' "$scratch/origin"
reject 'explicit path below originating checkout' "$scratch" "$scratch/origin-subdir/receipt"
reject 'TMPDIR below originating checkout' "$scratch/origin-subdir"
reject 'explicit path via frozen export symlink' "$scratch" "$scratch/preview/receipt"
reject 'TMPDIR via frozen export symlink' "$scratch/preview"
reject 'external receipt with TMPDIR via originating checkout symlink' "$scratch/origin" "$scratch/receipt"
reject 'external receipt with TMPDIR via frozen export symlink' "$scratch/preview" "$scratch/receipt"
