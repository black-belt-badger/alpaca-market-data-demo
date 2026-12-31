# GH-42.12 offline coverage record

The [rehearsal verifier](ci/verify.sh) checks the installed executable.
The [API coverage guide](https://hackage.haskell.org/package/alpaca-market-data-api-0.1.0.1) describes the free Market Data contracts. [The library revisions](ci/library-revisions) are fixed
for this rehearsal. Run the [full verification](CONTRIBUTING.md#rebuild-from-git)
to obtain receipts for a particular Demo tree.

| Baseline | Replay evidence | Isolated peer evidence |
| --- | --- | --- |
| 18 stock REST routes | Full and minimal targets, single and multi-symbol envelopes, typed auctions, bars, quotes, trades, snapshots and code maps. Includes IEX, older SIP and BOATS, delayed SIP, overnight, currencies, adjustments and rename mapping disabled. | Every route on both runtimes. Also exercises AsOf date, quota feedback, pacing, cancellation and connection retirement. |
| 8 crypto REST routes | Full and minimal requests, escaped raw pairs, fractional sizes, ordered book and snapshots. | Every route on both runtimes. Location variants US, US-1, EU-1, US-2 and BS-1 are exercised by the Client peers. |
| 8 option REST routes | Conditions, exchanges, older history, indicative quotes and trades, snapshots and chains with expiry, strike and root filters. Includes sparse results, Greeks and implied volatility. | Every route on both runtimes. Additional timeframe and symbol-cap tests. |
| News and 2 screener REST routes | News with both content flags, image data and empty filters. Both mover market paths and both most-active rankings. | Every route on both runtimes. Additional news flag combinations and filter omissions. |
| 11 event contract REST routes | Case-sensitive and escaped symbols, exact decimal strings, both quote outcomes, optional contracts, lifecycle/type variants, series and category filters. | Every route on both runtimes. Additional limit, timestamp and filter variants. |
| Corporate actions REST | 16 typed groups, an unknown group, processing dates, region, quality and filters. | Includes the separate ID selector and `data_quality=complete` with previously processed records missing dates or CUSIPs. |
| Corporate actions SSE | All 16 discriminators, insert/update/delete, byte-split UTF-8 and multiline data, time bounds, ID override, reconnect, overlap, checkpoint after successful processing, invalid payloads and stopping. | Body framing, inclusive replay requests, all 16 variants, live selection with synthetic data, truncation, timeout, malformed data, TLS trust, and cancellation. |
| 9 production WebSocket paths | All 47 explicit feed and channel pairs declared by the pinned API. Includes stock trade corrections and cancellation/error side effects, crypto book reset and deletion, binary option timestamp variants, news revisions and case-sensitive Kalshi outcomes. | Typed public consumer checks each path, exact subscription commands, payload dispatch, fragmentation, ping/pong and close. Also exercises delta subscriptions, rejected changes, reconnect, cancellation and deadline failures. |
| FAKEPACA test path | Trades, quotes and bars on `/v2/test`, with synthetic trade side effects. | Same test path in the typed matrix and the legacy minute-bar consumer. |

[The route and query-key inventory](fixtures/basic-rest.txt) is checked against the
[REST recordings](fixtures/rest.json) and the exercised request targets, with the mutually exclusive corporate
action ID selector verified by the HTTPS peer.
The rehearsal checks malformed bodies, final status and quota errors on
every route. For paginated routes it follows a continuation from an empty
page, checks the exact preserved filters and rejects missing and repeated
pages. The installed replay checks omitted counts, both inclusive count bounds
and adjacent invalid values for every REST route with a `limit` or `top`
parameter. It asserts the typed minimal and lower-bound results, including
terminal empty pages where expected. REST reconciliation checks the exact
multiset of results from the pinned peers. It combines populated requests
on both runtimes, threaded omission and lower-bound requests, and all 32
alternate crypto location results with [the REST peer variants](ci/rest-peer-variants.tsv).
Those variants include News flag combinations, the 100-symbol option bars
request, shared quota feedback, and typed transport and response failures.
The verifier deletes and changes the result of each REST receipt row in turn
and requires each mutation to fail. It also checks each WebSocket peer
case's reported result and connection count, plus the runtime and replay checks.
Per-route stock count
boundaries come from installed replay. The
upstream peer suites also assert final HTTP responses after informational
headers, transport and decoded-size boundaries, pacing, trust and teardown.
The non-threaded public stream consumers verify replay and typed runtime
refusal before entering network code.

## Evidence still required

- The matrix establishes route presence, representative field values and
  recorded parameter variants. It does not enumerate every combination
  of parameters, every symbol-count, time-window or filter boundary on every route, or every public
  API export, constructor and record selector. Stock feed, adjustment,
  metadata tape and mapping combinations are examples of unexhausted
  variations. Coverage is against the frozen inventory. A fresh comparison
  with the official reference remains a release check.
- Synthetic channel success establishes the local contract. Per-feed
  Basic entitlement, actual indicative wire timestamps and SSE replay
  retention and framing still require a separately authorized bounded Basic
  run. Rare-event silence remains inconclusive.
- The release review also requires the oldest-supported dependency plan,
  public documentation and redistribution/history review. Hosted sibling
  integration, candidate staging, hosted artifact checks and publication
  are separate maintainer gates.

[Fixture provenance](FIXTURE-PROVENANCE.md) identifies the sources,
adaptations and license for every packaged recording.
