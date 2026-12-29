"""Check the relative inline links in the shipped verification guides."""

from pathlib import Path
import re
import sys


root = Path(sys.argv[1]).resolve(strict=True)
guides = (
    "README.md", "CONTRIBUTING.md", "REHEARSAL.md", "FIXTURE-PROVENANCE.md",
    "AGENTS.md", ".agents/workflow-v1.md", ".agents/reviewer-brief.md",
)
for guide in guides:
    source = root / guide
    for link in re.findall(r"\]\(([^ )]+)\)", source.read_text(encoding="utf-8")):
        if link.startswith(("https://", "http://")):
            continue
        path, _, fragment = link.partition("#")
        target = (source.parent / path).resolve() if path else source
        if not target.is_relative_to(root) or not target.exists():
            sys.exit(f"{guide}: missing packaged link target {link}")
        if fragment:
            headings = re.findall(r"^#+ (.+)$", target.read_text(encoding="utf-8"), re.M)
            anchors = {re.sub(r"[^\w -]", "", heading.lower()).replace(" ", "-") for heading in headings}
            if fragment not in anchors:
                sys.exit(f"{guide}: missing packaged link anchor {link}")
print("Packaged verification guide links passed")
