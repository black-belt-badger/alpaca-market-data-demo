"""Require peer evidence for the frozen Demo inventory on both runtimes."""

import argparse
from collections import Counter
import json
from pathlib import Path
import re
import sys


def require(condition, message):
    if not condition:
        raise ValueError(message)


def require_records(actual, expected, label):
    seen = Counter(actual)
    wanted = Counter(expected)
    if seen != wanted:
        raise ValueError(f"{label} differs. Missing: {list((wanted - seen).elements())}; "
                         f"unexpected: {list((seen - wanted).elements())}")


def check_installed_rest(rehearsal, inventory):
    routes = [f"GET {row.split()[0]}" for row in inventory.splitlines() if row.strip()]
    require(len(routes) == len(set(routes)) == 49, "Basic REST route inventory differs")
    records = [row.removeprefix("PASS REST ") for row in rehearsal.splitlines() if row.startswith("PASS REST ")]
    require_records(records, routes, "Installed REST inventory")


CRYPTO_LOCATIONS = ("us-1", "eu-1", "us-2", "bs-1")
CRYPTO_RESULTS = {
    "CryptoBars": "Right [False]",
    "CryptoQuotes": "Right [False]",
    "CryptoTrades": "Right [False]",
    "CryptoLatestBars": "Right ()",
    "CryptoLatestOrderbooks": "Right ()",
    "CryptoLatestQuotes": "Right ()",
    "CryptoLatestTrades": "Right ()",
    "CryptoSnapshots": "Right ()",
}


def rest_expectations(rest):
    require(len(rest) == 49, "REST fixture inventory differs")
    # The pinned peer programs assert response fields and print these
    # projections. Stock history prints page counts, basic history prints
    # cursor presence, and event history prints cursor and row presence.
    expected = []
    event_page = ("[(True,False),(False,True)]", "[(False,False)]")
    for name, case in rest.items():
        paged = case["small"] is not None
        peer_small = paged and not name.startswith("Stock")
        if name.startswith("Stock"):
            operation = name
            filled, minimal = ("2", "1") if paged else ("()", "()")
        elif name.startswith(("EventContract", "ListEventContract")) or name == "CorporateActions":
            operation = f"Event/{name}"
            filled, minimal = event_page if paged else ("True", "False")
        else:
            operation = "Basic/optionBars" if name == "OptionBars" else f"Basic/{name}"
            filled, minimal = ("[True,False]", "[False]") if len(case["replies"]) == 2 else ("()", "()")
        expected.extend((
            ("default", operation, "filled", f"Right {filled}"),
            ("threaded", operation, "filled", f"Right {filled}"),
            ("threaded", operation, "minimal", f"Right {minimal}"),
        ))
        if peer_small:
            expected.append(("threaded", operation, "small", f"Right {minimal}"))
    expected.append(("threaded", "Event/CorporateActions", "ids", f"Right {event_page[0]}"))
    expected.extend(("threaded", f"Basic/{operation}", location, result)
                    for operation, result in CRYPTO_RESULTS.items()
                    for location in CRYPTO_LOCATIONS)
    variants = Path(__file__).with_name("rest-peer-variants.tsv").read_text(encoding="utf-8")
    for row in variants.splitlines():
        if not row or row.startswith("#"):
            continue
        runtime, operations, cases, result = row.split("\t")
        runtimes = ("default", "threaded") if runtime == "both" else (runtime,)
        expected.extend((mode, operation, case, result)
                        for mode in runtimes for operation in operations.split(",") for case in cases.split(","))
    return expected


def check_rest(history, expected):
    # Match every PASS row. A new case, wrong outcome or extra duplicate
    # is a receipt mismatch even when all of the baseline routes are present.
    records = [tuple(row.split(" ", 4)[1:]) for row in history.splitlines() if row.startswith("PASS ")]
    require_records(records, expected, "REST peer inventory")


def check_rest_controls(history, expected):
    lines = history.splitlines(keepends=True)
    count = 0
    for index, row in enumerate(lines):
        if not row.startswith("PASS "):
            continue
        tag, runtime, operation, case, result = row.rstrip("\r\n").split(" ", 4)
        label = f"{runtime} {operation} {case} ({result})"
        before, after = lines[:index], lines[index + 1:]
        wrong = "Right ()" if result.startswith("Left ") else "Left MalformedHistoryPage"
        replacement = f"{tag} {runtime} {operation} {case} {wrong}\n"
        for mutation, changed in (("deleted", before + after), ("wrong result", before + [replacement] + after)):
            try:
                check_rest("".join(changed), expected)
            except ValueError:
                continue
            raise ValueError(f"REST negative control passed: {mutation} for {label}")
        count += 1
    print(f"REST negative controls rejected: deletion and wrong result for each of {count} rows")


STOCK_CHANNELS = "trades,quotes,bars,dailyBars,updatedBars,statuses,lulds,imbalances"
CRYPTO_CHANNELS = "trades,quotes,bars,dailyBars,updatedBars,orderbooks"
STREAMS = {
    "/v2/iex": ("iex", STOCK_CHANNELS),
    "/v2/delayed_sip": ("delayed", STOCK_CHANNELS),
    "/v1beta1/overnight": ("overnight", STOCK_CHANNELS),
    "/v1beta3/crypto/us": ("us", CRYPTO_CHANNELS),
    "/v1beta3/crypto/us-1": ("us-1", CRYPTO_CHANNELS),
    "/v1beta3/crypto/eu-1": ("eu-1", CRYPTO_CHANNELS),
    "/v1beta1/indicative": ("options", "trades,quotes"),
    "/v1beta1/news": ("news", "news"),
    "/v1/event_contracts/kalshi": ("kalshi", "trades,quotes"),
    "test /v2/test": ("test", "trades,quotes,bars"),
}

# The pinned peer checks the full event and request transcripts before
# printing each case's connection count and final consumer result.
STREAM_CASES = (
    ("stock", 1, "Right ()", ("ack", "silent", "bar")),
    ("stock", 1, "Left StreamHandshakeFailed", ("untrusted",)),
    ("stock", 1, "listener exception", ("throw",)),
    ("crypto", 1, "Right ()", ("bar",)),
    ("test", 1, "Right ()", ("bar",)),
    # The pinned peer uses the same label for the drop and slow cases.
    ("options", 2, "Right ()", ("options-reconnect", "options-reconnect", "cancel")),
    ("options", 1, "Left (StreamRejected InvalidCredentials)", ("key",)),
    ("options", 1, "Left (StreamRejected InsufficientEntitlement)", ("entitlement",)),
    ("options", 1, "Left SubscriptionMismatch", ("snapshot",)),
    ("options", 1, "Left InvalidStreamFrame", ("text", "malformed", "oversized")),
    ("iex", 2, "Right ()", ("update", "cancel", "drop-boundary", "drop-frame", "drop-record")),
    ("iex", 3, "Right ()", ("drop-tls-eof", "drop-tls-header", "drop-tls-body", "drop-tls-reset",
                           "drop-tls-server-hello-eof")),
    ("iex", 2, "Left StreamHandshakeFailed", ("drop-tls-alert", "drop-tls-server-hello-alert")),
    ("iex", 1, "Left (StreamRejected InvalidCredentials)", ("key",)),
    ("iex", 1, "Left (StreamRejected ConnectionLimitExceeded)", ("connections",)),
    ("iex", 1, "Left (StreamRejected InsufficientEntitlement)", ("entitlement",)),
    ("iex", 1, "Left SubscriptionMismatch", ("snapshot",)),
    ("iex", 1, "Left InvalidStreamFrame", ("binary", "oversized")),
    ("iex", 1, "Right ()", ("auth-timeout", "ack-timeout")),
)


def check_stream(rehearsal, stream):
    records = re.findall(r"^PASS WebSocket ((?:test )?/\S+) (.+)$", rehearsal, re.M)
    require_records(records, [(path, channels) for path, (_, channels) in STREAMS.items()],
                    "WebSocket replay feed and channel inventory")
    expected = [f"threaded {feed} matrix, 1 connection(s), Right ()" for feed, _ in STREAMS.values()]
    expected.extend(f"threaded {feed} {case}, {count} connection(s), {result}"
                    for feed, count, result, cases in STREAM_CASES for case in cases)
    expected.extend(f"{runtime} {kind}validation, runtime and replay, no network entry"
                    for runtime in ("default", "threaded") for kind in ("", "typed "))
    require_records(re.findall(r"^PASS (.+)$", stream, re.M), expected, "WebSocket peer inventory")


ACTION_TYPES = (
    "capital_gains_distribution", "cash_dividend", "cash_merger", "forward_split",
    "name_change", "equity_partial_call", "redemption", "reorganization", "reverse_split",
    "rights_distribution", "spin_off", "stock_and_cash_merger", "stock_dividend",
    "stock_merger", "unit_split", "worthless_removal",
)
SSE_VARIANTS = "GET /v1beta1/events/corporate-actions " + ",".join(
    f"{kind}_corporateaction_event" for kind in ACTION_TYPES
)


def check_actions(rehearsal, actions):
    require_records(re.findall(r"^PASS SSE (.+)$", rehearsal, re.M),
                    [SSE_VARIANTS, "reconnect and inclusive checkpoint", "refusals and callback failure"],
                    "SSE replay inventory")
    # The pinned peer also checks validation, replay and redacted proxy
    # refusal before network entry on each executable runtime.
    one_connection = (
        "variants", "chunk-end", "chunk-space", "chunk-overflow", "chunk-extension",
        "chunk-trailer", "chunk-size-lf", "chunk-data-lf", "chunk-end-lf", "chunk-zero-lf",
        "chunk-blank-lf", "chunk-trailer-lf", "chunk-long", "saved", "us", "stop", "callback",
        "quiet", "cancel", "slow", "opening", "backoff", "gap-stop", "gap", "cut",
        "301", "400", "401", "403", "500", "proxy", "proxy-budget", "waiting", "untrusted",
        "bad-length", "wrong-type", "encoding", "unknown", "bad", "invalid-utf8", "oversized", "timeout",
    )
    two_connections = ("time", "ids", "since", "live", "quota")
    runtimes = ("default", "threaded")
    expected = [f"{case} {count} connection(s)"
                for count, cases in ((1, one_connection), (2, two_connections)) for case in cases]
    expected.extend(f"{runtime} validation and replay without network entry" for runtime in runtimes)
    expected.extend(f"{runtime} {case} {variable} redacted without network entry"
                    for runtime in runtimes for case in ("bad-proxy", "bad-proxy-budget")
                    for variable in ("HTTPS_PROXY", "https_proxy", "http_proxy"))
    records = [row.split(" ", 1)[1] for row in actions.splitlines() if row.startswith("PASS ")]
    require_records(records, expected, "SSE peer inventory")
    return len(records)


def check_actions_controls(rehearsal, actions):
    lines = actions.splitlines(keepends=True)
    count = 0
    for index, row in enumerate(lines):
        if not row.startswith("PASS "):
            continue
        before, after = lines[:index], lines[index + 1:]
        wrong = (row.replace("without network entry", "after network entry")
                 .replace("1 connection(s)", "0 connection(s)")
                 .replace("2 connection(s)", "0 connection(s)"))
        for mutation, changed in (("deleted", before + after), ("wrong result", before + [wrong] + after)):
            try:
                check_actions(rehearsal, "".join(changed))
            except ValueError:
                continue
            raise ValueError(f"SSE negative control passed: {mutation} for {row.strip()}")
        count += 1
    print(f"SSE negative controls rejected: deletion and wrong result for each of {count} rows")


def reject_control(label, check, source, before, after):
    require(source.count(before) == 1, f"negative control needs exactly one source row for {label}")
    try:
        check(source.replace(before, after))
    except ValueError:
        print(f"Negative control rejected: {label}")
    else:
        raise ValueError(f"negative control passed: {label}")


def main(work, installed_rest_only):
    fixtures = work / "alpaca-market-data-demo" / "fixtures"
    rehearsal = (work / "rehearsal.log").read_text(encoding="utf-8")
    inventory = (fixtures / "basic-rest.txt").read_text(encoding="utf-8")
    check_installed_rest(rehearsal, inventory)
    print("Installed REST inventory: 49 exact method and path results")
    require(rehearsal.count("PASS REST GET /v2/stocks/bars\n") == 1,
            "negative control needs exactly one multi-symbol stock bars row")
    reject_control("replaced single-symbol stock bars with duplicate multi-symbol stock bars",
                   lambda log: check_installed_rest(log, inventory), rehearsal,
                   "PASS REST GET /v2/stocks/{symbol}/bars\n", "PASS REST GET /v2/stocks/bars\n")
    if installed_rest_only:
        return

    rest = json.loads((fixtures / "rest.json").read_text(encoding="utf-8"))
    history = (work / "peer-history.log").read_text(encoding="utf-8")
    stream = (work / "peer-stream.log").read_text(encoding="utf-8")
    actions = (work / "peer-actions.log").read_text(encoding="utf-8")

    expected_rest = rest_expectations(rest)
    check_rest(history, expected_rest)
    print(f"REST peer inventory: 49 routes on each runtime and {len(expected_rest)} exact results")
    check_stream(rehearsal, stream)
    print("WebSocket peer inventory: nine production paths plus FAKEPACA, all replay channels and lifecycle results")
    actions_count = check_actions(rehearsal, actions)
    print(f"SSE peer inventory: all 16 replay discriminators and {actions_count} exact peer results")

    check_rest_controls(history, expected_rest)
    check_actions_controls(rehearsal, actions)
    reject_control("omitted indicative quotes", lambda log: check_stream(log, stream), rehearsal,
                   "PASS WebSocket /v1beta1/indicative trades,quotes\n",
                   "PASS WebSocket /v1beta1/indicative trades\n")
    reject_control("missing WebSocket cancellation", lambda log: check_stream(rehearsal, log), stream,
                   "PASS threaded iex cancel, 2 connection(s), Right ()\n", "")
    reject_control("missing installed SSE variants result", lambda log: check_actions(log, actions), rehearsal,
                   f"PASS SSE {SSE_VARIANTS}\n", "")
    reject_control("missing installed SSE discriminator", lambda log: check_actions(log, actions), rehearsal,
                   f"PASS SSE {SSE_VARIANTS}\n", f"PASS SSE {SSE_VARIANTS.rsplit(',', 1)[0]}\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path)
    parser.add_argument("--installed-rest-only", action="store_true")
    args = parser.parse_args()
    try:
        main(args.work, args.installed_rest_only)
    except ValueError as problem:
        sys.exit(str(problem))
