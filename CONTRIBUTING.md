# Contributing to alpaca-market-data-demo

See [Human decisions and agent reviews](AGENTS.md#human-decisions-and-agent-reviews)
for approval and delegation. Read the [working agreement](.agents/workflow-v1.md) and
[reviewer brief](.agents/reviewer-brief.md). The bars example runs from the installed executable without an account
or a source tree. Check both a successful replay and a bad second page.

## Haskell conventions

Use two spaces, explicit module export lists and explicit top-level type
signatures. Keep types on record fields. Document entry points, constructors,
fields and non-obvious instances in their defining modules. Explain decisions
such as which callback advances a checkpoint or stops a stream.

Use the public API for pure contracts and the Client for transport. Keep
terminal formatting and exit codes here. Validate fixture input and command
arguments. Check typed failures before rendering them. Never print credentials
or page tokens. Show units, UTC timestamps, limits and feed assumptions in
examples. Distinguish synthetic replay from provider access.

Run the locked Stack test with `-Wmissing-signatures -Werror` and forced Hpack.
Check the installed commands below. This package exposes an executable only.
The API and Client repositories check their library exports and Haddock.

## Rebuild from Git

Use Bash on Linux with Git, GNU tar, coreutils, diffutils, sed, grep,
GHC 9.10.3, cabal-install 3.16.1.0 and Hpack 0.39.6. Start at the Demo
repository root on the commit under review. The [CI pins](.github/workflows/ci.yml)
select the two libraries. All three packages can have the same version
across different commits, so record the revisions and archive hashes.

The full rehearsal needs Git repositories with the revisions listed in
[the archive pins](ci/library-revisions), a populated Cabal cache and Stack
3.11.1 with the dependencies in `stack.yaml.lock`. Use a Stack root
prepared for the same GHC executable. Python 3, OpenSSL, a C compiler,
`ip` and Linux user/network namespaces are required for the local peer checks.
The verifier requires a new output directory and a temporary directory
(`TMPDIR`, defaulting to `/tmp`) outside the checkout.

With the Demo checkout on the commit under review and its two sibling Git
repositories available locally, run the full disconnected check.

```bash
set -euo pipefail
export CABAL_OFFLINE=1 VERIFY_HPACK=1 VERIFY_STACK=1
# Set STACK_ROOT to the prepared cache and put the matching GHC on PATH.
# Optionally set LIBRARY_REPOS to the directory containing the sibling repositories.
work=$(mktemp -d "$HOME/market-data-review.XXXXXXXX")
bash ci/loopback-only.sh bash ci/verify.sh "$work/receipt" 2>&1 | tee "$work/verify.log"
(cd "$work/receipt" && sha256sum -c SHA256SUMS)
```

The verifier exports each pinned library from its Git object and the Demo
from its checked-out commit. It packages and tests all three outside the
checkout, installs the Demo with Cabal, compares packaged fixtures and
checks the installed commands from an empty directory. It verifies a bad
second history page and changed typed REST observations, including the
remaining scenario results after the affected scenarios fail. With `VERIFY_STACK=1`,
it tests fresh extractions of the same archives with the locked Stack plan,
compares the installed output and reconciles the separate public runtime
consumers against the route and transport inventory. The wrapper verifies
that only loopback is configured before the checks run. A missing cache
or unavailable namespace fails the full command.

To verify a delivery preview, use a private Git index to stage the
candidate and export its tree into an empty directory, then run that
export's script with `DEMO_TREE` set to the tree ID and
`DEMO_OBJECT_REPO` set to the originating Git checkout. Keep the output
and temporary directories outside both the export and the originating
checkout. The script compares the export with the tree before packaging.
Use the same library pins,
toolchain, Cabal index state and archive digests in each review. Hosted CI
can populate the Cabal dependencies on public repositories. Its private
archive job alone does not satisfy this rehearsal.

## Inspect the installed caller

Use the same shell and the retained directory. The positive runs have an
empty environment, so Cabal must find the installed data files itself.

```bash
(
  cd "$work/receipt/empty"
  env -i ../bin/alpaca-market-data-demo --help
  env -i ../bin/alpaca-market-data-demo > ../default.again
  env -i ../bin/alpaca-market-data-demo --offline > ../offline.again
  cmp ../default.again ../offline.again
  cmp ../offline.again ../offline.log
  env -i ../bin/alpaca-market-data-demo --rehearse | cmp - ../rehearsal.log
  cat ../offline.log
)
```

The [four synthetic recordings](fixtures) are the inputs to
[`replayBars` and `replayStream`](app/Main.hs). Each JSONL line represents
one WebSocket frame. Expect exit 0 and the following sequence on 2 January
2025, in UTC.

1. The first page contains two AAPL bars at 15:00 and 15:01. Its token
   leads to two MSFT bars at the same times. Page two ends history.
2. The IEX subscription is confirmed before a single frame delivers AAPL
   and MSFT at 15:02. The first session ends with a possible gap.
3. After reconnecting, the subscription is confirmed again. AAPL resumes
   at 15:04. There is no backfill for 15:03. The third bar ends the replay.

For the negative control the verifier copies the archived fixtures into
`receipt/invalid/fixtures`. In `history-2.json` it changes only the first
MSFT volume from `"v":756` to `"v":"756"`. The JSON remains valid.
Repeat the failing invocation with Cabal's data directory override.

```bash
(
  cd "$work/receipt/empty"
  status=0
  env -i alpaca_market_data_demo_datadir="$work/receipt/invalid" \
    ../bin/alpaca-market-data-demo --offline > ../bad.out 2> ../bad.err || status=$?
  test "$status" -eq 1
  printf '%s\n' 'History failed: MalformedHistoryPage' | diff -u - ../bad.err
  head -n 1 ../offline.log | diff -u - ../bad.out
  env -i alpaca_market_data_demo_datadir="$work/receipt/alpaca-market-data-demo" \
    ../bin/alpaca-market-data-demo --offline | cmp - ../offline.log
)
```

Only the banner should reach stdout. A missing file, a partial history or
a stream starting after the error fails this check. Keep receipts local.

## Quick checks

From `$work/receipt/alpaca-market-data-demo`, use `cabal run exe:alpaca-market-data-demo -- --offline`
and `cabal test all --enable-tests` for quick checks. Stack users can run
`stack run alpaca-market-data-demo -- --offline` with Stack 3.11.1 and the
locked LTS 24.67 snapshot. Make edits in your Git checkout. After changing
`package.yaml`, run `hpack --force` there and review the generated Cabal
diff. Commit intended changes before repeating the Git export.

### Python guard

CI checks the Git index and freshly built Cabal and Stack distributions
against the empty policy in `.python-guard.jsonl`. The Demo ships no
Python files. The optional Stack verifier calls the Client’s Haskell
runtime launcher for actions, stream and history. That launcher still
runs the Client’s independent Python peers. The Client owns those files
and their baseline.

From a clean checkout with the pinned API and Client siblings present, set
`BASE` to the full comparison commit and `OUT` to a fresh absolute output
directory.

```sh
cabal sdist --ignore-project --output-directory "$OUT/cabal"
stack --system-ghc --no-install-ghc --lock-file=error-on-write sdist . --tar-dir "$OUT/stack"
archive=alpaca-market-data-demo-0.1.0.1.tar.gz
bash ci/check-python.sh "$BASE" "$OUT/cabal/$archive" "$OUT/stack/$archive"
```

## Replay the released consumer

Use Linux with a prepared Cabal cache and the compiler above. Stage three
trusted source archives in one directory. Keep the published
[Demo 0.1.0.1](https://hackage.haskell.org/package/alpaca-market-data-demo-0.1.0.1)
tarball unchanged. The script checks its SHA-256 against the release hash.
Supply API and Client source distributions named
`alpaca-market-data-{api,client}-0.1.0.1.tar.gz`. Record their Git revisions
and check their hashes independently before running. The check is for this
version pair and its existing dependency bounds.

Run once with the released libraries and once with the candidate libraries.
Each output directory must be new and outside the checkout.

```bash
bash ci/loopback-only.sh bash ci/check-release.sh "$released" "$work/released"
bash ci/loopback-only.sh bash ci/check-release.sh "$candidate" "$work/candidate"
for log in default.log offline.log rehearsal.log invalid.log invalid.err; do
  cmp "$work/released/$log" "$work/candidate/$log"
done
```

Each install must finish two pages, report the gap before 15:04 UTC without
inventing a 15:03 bar, and pass all 64 synthetic scenarios. Changing one
volume to text must fail the whole history with `MalformedHistoryPage`.
The original data must restore the output. Check each receipt's
`SHA256SUMS` and `dist-newstyle/cache/plan.json` for the expected inputs.

The [dividend consumer](ci/DividendCheckpoint.hs) also runs in the standard
three-archive check. It uses separate processes and public imports. A single
writer stores a synthetic rate and emission ID together, syncs the file,
renames it on the same filesystem and syncs the directory. The first run
fails the callback for the revision. The next reloads the committed rate
and ID, skips the overlap and applies the revision. A third receives no
fresh events. A separate truncated-record control must fail before replay.
This exercises process restarts with a local filesystem. It covers neither
power loss nor coordination with external effects or concurrent writers.
