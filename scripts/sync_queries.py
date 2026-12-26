#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.14"
# dependencies = []
# ///
"""Sync queries/*/matchup.scm from upstream vim-matchup and reapply local perf fixes."""

from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

DEFAULT_REPO = "https://github.com/andymass/vim-matchup.git"


def run(cmd: list[str], *, cwd: Path | None = None, capture: bool = False) -> str:
    res = subprocess.run(
        cmd,
        cwd=cwd,
        check=True,
        text=True,
        capture_output=capture,
    )
    return res.stdout.strip() if capture else ""


def main() -> None:
    repo_url = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_REPO
    root = Path(__file__).resolve().parent.parent
    queries_dir = root / "queries"
    patch_file = root / "scripts" / "query-fixes.patch"

    with tempfile.TemporaryDirectory(prefix="matchup-sync-") as tmp:
        clone_dir = Path(tmp) / "vim-matchup"
        clone_cmd = ["git", "clone", "--depth", "1", "--sparse"]
        # --filter=blob:none works for remote URLs; skip for local paths.
        if "://" in repo_url or repo_url.startswith("git@"):
            clone_cmd.append("--filter=blob:none")
        clone_cmd.extend([repo_url, str(clone_dir)])
        run(clone_cmd)
        run(["git", "-C", str(clone_dir), "sparse-checkout", "set", "after/queries"])

        rev = run(["git", "-C", str(clone_dir), "rev-parse", "HEAD"], capture=True)

        run(["rm", "-rf", str(queries_dir)])
        run(["cp", "-a", str(clone_dir / "after" / "queries"), str(queries_dir)])
        (queries_dir / ".upstream-rev").write_text(f"{rev}\n", encoding="utf-8")

    if patch_file.is_file():
        print(f"Applying {patch_file.relative_to(root)}...")
        run(["git", "apply", str(patch_file)], cwd=root)

    print(f"Synced queries/*/matchup.scm from {repo_url} @ {rev}")
    print("Running test suite...")
    run(["make", "test"], cwd=root)


if __name__ == "__main__":
    main()
