# Packaged recordings

All recordings are synthetic and covered by the [Demo MIT notice](LICENSE).
The original bars fixtures first appeared in Demo commit
`473edfdd43232fe180c565b029913b126526723b`. The expanded rehearsal first
shipped in `b7c1fd2c8d544612d88685c567bafc2c160ad72f`. It adapts the MIT-licensed
Client cases at revision `9fd1d7b38747555aa6e9473b6844a3c2f92da6f9`.
The links below point to the corresponding case generators and [MIT notice][client-license]
in the [Client source package][client]. [The build pins](ci/library-revisions)
identify the libraries used to replay the recordings.

| File | Origin and adaptation |
| --- | --- |
| [history-1.json](fixtures/history-1.json) | Demo original. First synthetic AAPL history page and continuation token. |
| [history-2.json](fixtures/history-2.json) | Demo original. Second synthetic page with MSFT bars and terminal cursor. |
| [session-1.jsonl](fixtures/session-1.jsonl) | Demo original. First synthetic IEX session with two symbols in one bar frame. |
| [session-2.jsonl](fixtures/session-2.jsonl) | Demo original. Synthetic reconnection and first bar after the gap. |
| [basic-rest.txt](fixtures/basic-rest.txt) | Demo inventory transcribing method, route and query keys from the GH-41 Basic coverage matrix. |
| [rest.json](fixtures/rest.json) | Named operations from [stock][stocks], [Basic][basic] and [event][events] Client `cases`. Stores the route targets and synthetic reply objects as one recording per operation, with Demo-authored omission and count-boundary controls. |
| [actions.sse](fixtures/actions.sse) | Client [SSE peer][sse] `variants` case, recorded as an event stream with all 16 variants, multiline data and mixed line endings. |
| [actions-before.sse](fixtures/actions-before.sse) | Client [SSE peer][sse] reconnect case. Records the first two synthetic events and cuts the next event mid-record. |
| [actions-resume.sse](fixtures/actions-resume.sse) | Client [SSE peer][sse] reconnect case. Records duplicate boundary IDs and the subsequent update and deletion for the same action. |
| [actions-malformed.sse](fixtures/actions-malformed.sse) | Negative replay combining the Client [SSE peer][sse] event envelope with a deliberately incomplete known payload. |
| [actions-unknown.sse](fixtures/actions-unknown.sse) | Negative replay using the Client [SSE peer][sse] event envelope with an invented unsupported event type. |
| [ws-iex.jsonl](fixtures/ws-iex.jsonl) | Client [WebSocket peer][ws] `matrix("iex")`. Stores the handshake, acknowledgement, synthetic stock events and unknown payload as JSON frames. Reused for Basic delayed SIP and overnight. |
| [ws-us.jsonl](fixtures/ws-us.jsonl) | Client [WebSocket peer][ws] `matrix("us")`. Stores JSON frames including the initial order book and deletion delta. Reused at the additional Basic crypto locations. |
| [ws-test.jsonl](fixtures/ws-test.jsonl) | Client [WebSocket peer][ws] `matrix("test")`. Stores the FAKEPACA handshake, stock events and automatic trade side effects as frames. |
| [ws-options.hex](fixtures/ws-options.hex) | Client [WebSocket peer][ws] `extended_matrix("options")`. Stores the MessagePack bytes as one hexadecimal frame per line, preserving the binary and text timestamp variants. |
| [ws-news.jsonl](fixtures/ws-news.jsonl) | Client [WebSocket peer][ws] `extended_matrix("news")`. Records the two revisions of the same article as JSON frames. |
| [ws-kalshi.jsonl](fixtures/ws-kalshi.jsonl) | Client [WebSocket peer][ws] `extended_matrix("kalshi")`. Records quote and trade payloads and a case-mismatched symbol as JSON frames. |

[The checksum ledger](ci/fixture-sha256sums) identifies the exact shipped
bytes. The clean package verifier checks the full path set and every digest
before building and running the installed executable.

[client]: https://hackage.haskell.org/package/alpaca-market-data-client-0.1.0.0
[client-license]: https://hackage.haskell.org/package/alpaca-market-data-client-0.1.0.0/src/LICENSE
[stocks]: https://hackage.haskell.org/package/alpaca-market-data-client-0.1.0.0/src/scripts/stock_cases.py
[basic]: https://hackage.haskell.org/package/alpaca-market-data-client-0.1.0.0/src/scripts/basic_cases.py
[events]: https://hackage.haskell.org/package/alpaca-market-data-client-0.1.0.0/src/scripts/event_cases.py
[sse]: https://hackage.haskell.org/package/alpaca-market-data-client-0.1.0.0/src/scripts/check-actions-runtime.py
[ws]: https://hackage.haskell.org/package/alpaca-market-data-client-0.1.0.0/src/scripts/check-stream-runtime.py

## Dividend checkpoint

[DividendCheckpoint.hs](ci/DividendCheckpoint.hs) constructs two synthetic
cash-dividend emissions for the fictional KITE example. The two event IDs,
action ID, dates, identifier and rates are local test inputs. Neither the
event sequence nor the checkpoint contains provider data.
