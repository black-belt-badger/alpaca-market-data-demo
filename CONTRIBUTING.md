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
The peer supervisor also requires Linux pidfds.
The verifier requires a new output directory and a temporary directory
(`TMPDIR`, defaulting to `/tmp`) outside the checkout.

With the Demo checkout on the commit under review and its two sibling Git
repositories available locally, prepare the source archive checker and the
Client's pinned supervisor dependency before entering the disconnected check.
Use the same Stack cache and GHC when preparing and replaying.

```bash
set -euo pipefail
export CABAL_OFFLINE=1 VERIFY_HPACK=1 VERIFY_STACK=1
# Set STACK_ROOT to the prepared cache and put the matching GHC on PATH.
# Optionally set LIBRARY_REPOS to the directory containing the sibling repositories.
work=$(mktemp -d "$HOME/market-data-review.XXXXXXXX")
stack --stack-yaml stack-source-archive.yaml --system-ghc --no-install-ghc \
  --lock-file=error-on-write build --no-copy-bins source-archive
bash ci/prepare-runtime-tools.sh
bash ci/loopback-only.sh bash ci/verify.sh "$work/receipt" 2>&1 | tee "$work/verify.log"
(cd "$work/receipt" && sha256sum -c SHA256SUMS)
```

The verifier exports each pinned library from its Git object and the Demo
from its checked-out commit. It checks all three Cabal archives against
Cabal's source lists and the corresponding exported files. Cabal and Stack
build from separate copies of the verified sources outside the checkout.
The verifier installs the Demo with Cabal, compares packaged fixtures and
checks the installed commands from an empty directory. It verifies a bad
second history page and changed typed REST observations, including the
remaining scenario results after the affected scenarios fail. With `VERIFY_STACK=1`,
it tests the verified sources with the locked Stack plan,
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

## Basic release check on 1 January 2027

Keep Hackage 0.1.0.1 as the recommended release. The documentation and
verification changes are useful, but the checks below found no runtime fix
or new compiler support that calls for an immediate patch. Include the
updated guides in the next release. Recheck bounds and run the suites on
each target before expanding the support claim.

These are the three Git revisions tested together. They still use version
0.1.0.1. Their source archives differ from Hackage and the library revisions
differ from the [standard Demo CI pins](ci/library-revisions).

| Package | Tested revision | Cabal source archive SHA-256 |
| --- | --- | --- |
| [API](https://github.com/black-belt-badger/alpaca-market-data-api/commit/412e951d531d4a1aaf27da200e648c088130d615) | `412e951d531d4a1aaf27da200e648c088130d615` | `7d610b2359598c07140cad88da254dbed8314f2244b2170444f608a6d85d8663` |
| [Client](https://github.com/black-belt-badger/alpaca-market-data-client/commit/037ccf78b1f84e7c4219436a84980d7a96885f5b) | `037ccf78b1f84e7c4219436a84980d7a96885f5b` | `fe7f4fe4aae3f47a7fade9a227200ce13331b8fee40c3560fe7cd44fb28d55bc` |
| [Demo](https://github.com/black-belt-badger/alpaca-market-data-demo/commit/bc1278a0482059ee03d7e6963e5505aba30ddfd6) | `bc1278a0482059ee03d7e6963e5505aba30ddfd6` | `1ea2dda55d1b1d31226e2ddaf92669bc30454cefc838308618bb21a463867fd0` |

### Compiler results

The targets match [Ollama](https://github.com/black-belt-badger/ollama-api/blob/4ec372b216814fc8031da664f42c991627bbb2e2/ollama-api.cabal)
and [SEC EDGAR](https://github.com/black-belt-badger/sec-edgar-api/blob/aa022d6cff73a2250be80a6c1919c3dc5517331f/sec-edgar-api.cabal).
GHC 9.12.5 is the compiler in [LTS 25.3](https://www.stackage.org/lts-25.3).
The check used that compiler with Cabal, without the LTS package set.

| GHC | Bundled base | API | Client | Demo |
| --- | --- | --- | --- | --- |
| 9.2.8 | 4.16.4.0 | Bound | Bound | Bound |
| 9.4.8 | 4.17.2.1 | Bound | Bound | Bound |
| 9.6.7 | 4.18.3.0 | Bound | Bound | Bound |
| 9.8.4 | 4.19.2.0 | Bound | Bound | Bound |
| 9.10.3 | 4.20.2.0 | 276 passed | 124 passed | 7 passed |
| 9.12.4 | 4.21.2.0 | Bound | Bound | Bound |
| 9.12.5 | 4.21.3.0 | Bound | Bound | Bound |

“Bound” means Cabal rejected the package’s own `base >= 4.20 && < 4.21`
requirement before compilation. Changing that constraint alone may expose
other incompatibilities.

For each unpacked archive, give Cabal 3.16.1.0 a separate project with
only that local package. Use a prepared cache and a fresh build directory
per compiler and package. With `bin` pointing to the compiler’s bin
directory, run the following from the directory containing the project.
The local constraint selects a cached TLS dependency without changing
package bounds.

```bash
"$bin/ghc" --numeric-version
"$bin/ghc-pkg" field base version --simple-output
cabal build --offline --dry-run --project-file="$project" --builddir="$build" \
  -w "$bin/ghc" --with-hc-pkg="$bin/ghc-pkg" --constraint='tls == 2.7.3' "$package"
```

The passing counts come from a separate GHC 9.10.3 build of all three
unpacked archives in one project with the same TLS constraint.
Run `cabal test all --offline --enable-tests --ghc-options=-Werror`.
Check that the plan points to the local sources for all three packages.

From that project, install with
`cabal install --offline --constraint='tls == 2.7.3' exe:alpaca-market-data-demo --installdir="$out" --install-method=copy`
using a new absolute directory. Run the installed executable from an
empty directory with an empty environment. The default and `--offline`
transcripts matched and `--rehearse` passed all 64 synthetic scenarios.
The cache was prepared in advance. This checks a fresh executable install
from local sources. It does not test downloading from Hackage.

For Haddock, unpack the same three archives as sibling directories named
after the packages without version suffixes. From the Demo directory,
run the following with the locked Stack cache.

```bash
stack --system-ghc --no-install-ghc --lock-file=error-on-write \
  haddock alpaca-market-data-api alpaca-market-data-client --no-haddock-deps
```

Both libraries produced Haddock and Hoogle output. The 26 exposed modules
reported full Haddock coverage. Dependency links can remain unresolved.
Cabal could not build dependency documentation from the offline cache.

### Provider evidence

This check was offline. The [dated Basic observations](https://github.com/black-belt-badger/alpaca-market-data-api/blob/412e951d531d4a1aaf27da200e648c088130d615/docs/BASIC-ACCESS.md#baseline-availability-checks)
record sampled HTTP 200 responses on 49 REST paths and a corporate
actions SSE handshake on 27 December 2026. On 29 December the 0.1.0.0
Demo returned four historical bars over two pages for each of BTC/USD
and Basic IEX. Those samples establish neither current permissions nor
delivery on restricted feeds.
