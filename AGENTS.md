# Working on the Alpaca Market Data Demo

Read the [v1 working agreement](.agents/workflow-v1.md) and the
[reviewer brief](.agents/reviewer-brief.md). The [contributor guide](CONTRIBUTING.md)
explains how to rebuild the Demo against its pinned libraries and check the
installed caller. Follow its [Haskell conventions](CONTRIBUTING.md#haskell-conventions).

## Human decisions and agent reviews

Marek Dudek is the sole human maintainer and holds all approval authority.
Record his decision, scope and stopping point on the owning issue. Agents may
investigate, implement and verify within that scope. Ask Marek when the scope,
risk or decision owner changes. Starting or resuming parked work, running
hosted checks, merging and publishing each require his authorization. When
he requests a draft PR, stop at the draft even if CI and reviews pass.

Independent agent verdicts give Marek technical evidence for his decision.
Record the base, head, reviewer and role, commands, findings and remaining
gaps in the PR. For claims about the installed Demo, also identify the API
and Client revisions, the archives tested and the observed behavior. Bind
independent reports to the same candidate and pins. Recheck affected evidence
when any of those inputs change.

There are currently no delegated approvals. To delegate, Marek records a
dated decision on the owning issue naming the person, role, projects, allowed
decisions, limits and decisions he reserves. Link that decision here. Record
later changes or withdrawals both here and on the issue.
