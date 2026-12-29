# Reviewing the Market Data Demo

## Reconstruct the proposal

Read the owning issue, its linked branch and the dated PR handoff. Check
the caller, counterexample, scope and stopping point. Set `base` and `head`
to the full Demo SHAs in the handoff. In a fresh clone of this repository,
run the following in Bash.

```bash
set -euo pipefail
git fetch --no-tags origin "${base:?set base}" "${head:?set head}"
git diff --check "$base...$head"
git diff "$base...$head"
git log --format='%H %B' "$base..$head"
git checkout --detach "$head"
test "$(git rev-parse HEAD)" = "$head"
git hash-object .agents/workflow-v1.md
```

Check the commit messages and PR for unintended closing references. Compare
the agreement blob with `49e981ca58bfcef2270fd1962835c004e97336af` from
[Demo #3](https://github.com/black-belt-badger/alpaca-market-data-demo/issues/3).
Compare both library SHAs with [the workflow at this head](../.github/workflows/ci.yml).
Run [Rebuild from Git](../CONTRIBUTING.md#rebuild-from-git) and
[Inspect the installed caller](../CONTRIBUTING.md#inspect-the-installed-caller).

## Check the evidence

- Compare all three SHA-256 digests with the handoff. Inspect the archives
  and `receipt/dist-newstyle/cache/plan.json`. The API, Client and Demo
  must resolve to the unpacked packages. Check suite counts by package in
  `verify.log` since the Client and Demo suites are both called `spec`.
- Follow [Main](../app/Main.hs) and [the CLI tests](../test/Spec.hs).
  Check pagination across symbols, both bars in one frame, a disconnect,
  the gap warning and a second acknowledgement before the 15:04 bar.
  Confirm the installed commands agree with an empty environment and no
  data directory override.
- Diff `receipt/alpaca-market-data-demo/fixtures` against
  `receipt/invalid/fixtures`. Only the type of the first MSFT volume
  should differ. Require exit 1 and the exact history error. Point the
  same override back at `$work/receipt/alpaca-market-data-demo` and expect
  exit 0 with the original output.
- Compare the installed matrix from the Cabal and locked Stack archives.
  Inspect `rehearsal.log`, `invalid-matrix-*.log` and `peer-inventory-*.log`.
  Check the per-runtime HTTPS, WebSocket and SSE peer logs. Check
  [the coverage record](../REHEARSAL.md) against the release inventory.
  Bind both independent reports to the same Demo tree and all archive
  digests.
- Match each Actions link by workflow, event, SHA and attempt. Check both
  the branch push and PR jobs. While the Demo is private, hosted CI checks
  metadata and fixture packaging. The three-archive job is skipped because
  the repository token cannot fetch private siblings. Require the local
  evidence for the suites and installed caller.

## Hand off

Keep one dated PR handoff with base, head, diff, tools, inputs, commands,
hashes, counts, run links, failures, coverage limits, release availability
and next owner. Omit private paths and raw logs. Record any second library
pair separately. The bars replay covers one part of
[Demo #1](https://github.com/black-belt-badger/alpaca-market-data-demo/issues/1).
Keep the [separate release gates](../REHEARSAL.md) pending until their evidence
is available.

At draft review leave integration pending. After authorized integration,
use the [agreement](workflow-v1.md) to verify the landed tree, parents,
reachability and the `push` checks on the exact landed `main` SHA. Update
the same handoff and keep missing evidence visible on the owning issue.
